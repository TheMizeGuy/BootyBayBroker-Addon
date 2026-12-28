-- The Market browser's frames: built, laid out, painted and registered with the window. The model
-- in UI/Market.lua reads the prices and binds the rows.

local _, BBB = ...

local UI = BBB.UI

local label = BBB.LocaleLabel

-- Taken off BBB so no other addon reaches the model through it.
local market = BBB._marketShared
BBB._marketShared = nil
if type(market) ~= "table" or type(UI) ~= "table" then return end

local SECTION_ID = "market"

-- The categories pane's narrowest and widest width, and the nav rows under which it gives way to
-- the toolbar's Category field.
UI.MARKET_PANE_MIN = 140
UI.MARKET_PANE_MAX = 240
UI.MARKET_PANE_MIN_ROWS = 7
-- The item column's floor in the wide sets, until the measured name replaces it.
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
-- The same where the realm's delivery holds the market value by day.
TEXT.pickHistory = function()
    return label("MARKET_PICK_HISTORY", "Select an item to see its price history.")
end
TEXT.gone = function() return label("MARKET_GONE", "No price for this item right now.") end
-- Beside an item's name: its prices are the cheapest variant's, and the one asked for has none.
TEXT.anyVariant = function() return label("MARKET_ANY_VARIANT", "any variant") end
TEXT.variantNoPrice = function(words)
    return BBB.FormatLabel("MARKET_VARIANT_NO_PRICE", "%s: no price", words)
end
TEXT.chooseVariant = function() return label("MARKET_RETAIL_VARIANTS", "Choose a variant") end
TEXT.noExact = function() return label("MARKET_ITEM_NO_PRICE", "no price") end
TEXT.thisVariant = function() return label("TOOLTIP_VARIANT_UNPRICED_LABEL", "this variant") end
TEXT.colBuyout = function() return label("MARKET_COL_BUYOUT", "Min buyout") end
TEXT.colMarket = function() return label("MARKET_COL_MARKET", "Market value") end
TEXT.colAuctions = function() return label("MARKET_COL_AUCTIONS", "Auctions") end
-- The hints exist only where FirstOpen.lua loaded, which sets `BBB.FIRST_OPEN`.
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
TEXT.byDay = function() return label("MARKET_LABEL_BY_DAY", "Market value by day") end
TEXT.byDayNone = function() return label("MARKET_BY_DAY_NONE", "No price that day") end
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
TEXT.shopThis = function() return label("CRAFT_BOM_SHOP", "Shop this") end
TEXT.showShopping = function() return label("MARKET_SHOW_SHOPPING", "Show in Shopping") end
TEXT.showAuctioning = function() return label("MARKET_SHOW_AUCTIONING", "Show in Auctioning") end
TEXT.showFarms = function() return label("MARKET_SHOW_FARMS", "Show in Farm routes") end
TEXT.notListed = function()
    if type(BBB.RetailVariantName) == "function" then return label("CRAFT_STATUS_NOT_LISTED", "Not listed") end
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

TEXT.sourceDelivered = function() return label("MARKET_SOURCE_DELIVERED", "Delivered") end
TEXT.sourcePackaged = function()
    return label("MARKET_SOURCE_PACKAGED", "BootyBayBroker Data")
end
TEXT.sourceScan = function() return label("MARKET_SOURCE_SCAN", "Your scan") end

function TEXT.sourcePeer(name)
    return BBB.FormatLabel("MARKET_SOURCE_PEER", "%s's scan", name)
end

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

-- Shown when the picked category holds no priced item and no search is in force.
function TEXT.categoryEmpty(word)
    return BBB.FormatLabel("MARKET_NO_MATCH_CATEGORY_EMPTY",
        "No item in %s has a price at this auction house.", word)
end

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

-- Nil where the client has no name for the quality; the filter then leaves it out.
function TEXT.quality(q)
    return TEXT.client("ITEM_QUALITY" .. q .. "_DESC")
end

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

function F.visible(view)
    local container = view.container
    if type(container) ~= "table" then return false end
    local probe = container.IsVisible
    if type(probe) ~= "function" then probe = container.IsShown end
    if type(probe) ~= "function" then return false end
    local ok, shown = pcall(probe, container)
    return ok and shown and true or false
end

-- Answers the count in the bags, then the count in bags and bank together.
function F.itemCounts(id)
    local ns = _G.C_Item
    local count = (type(ns) == "table" and ns.GetItemCount) or _G.GetItemCount
    if type(count) ~= "function" then return 0, 0 end
    local okBags, bags = pcall(count, id)
    local okAll, all = pcall(count, id, true)
    bags, all = BBB.PlainValue(bags), BBB.PlainValue(all)
    bags = (okBags and type(bags) == "number" and bags == bags and bags > 0) and math.floor(bags)
        or 0
    all = (okAll and type(all) == "number" and all == all and all > bags) and math.floor(all)
        or bags
    return bags, all
end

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

-- Counts each move of the open sources or the typeface. A mount that saw an older number measures
-- its columns again.
F.gen = 0

-- The ages in seconds at which each kind of source's phrase is widest: a finite source says one
-- unit, a continuous one two.
F.SPANS = {
    finite = { 59 * 60, 23 * 3600 },
    continuous = { 23 * 3600 + 59 * 60, 13 * 86400 + 23 * 3600 },
    peer = { 59 * 60, 2 * 3600 },
}
-- Stands in for a guildmate whose name is unknown: the longest name the peer lane keeps, in the
-- widest letter.
F.PEER_NAME_WIDEST = string.rep("W", 48)

-- The age phrases the open sources can show: `texts` for the Updated column, `chips` for the band,
-- `rowChips` for the delivered rows alone. `least` holds what the rows say now, and only while
-- every open source is finite: the Updated column may narrow to that before Market value drops.
F.UPD = { texts = {}, chips = {}, rowChips = {}, least = {}, sample = {} }
F.UPD.lists = { F.UPD.texts, F.UPD.chips, F.UPD.rowChips, F.UPD.least }

function F.holds(entry)
    return type(entry) == "table" and (tonumber(entry.rows) or 0) > 0
end

function F.push(into, text)
    if type(text) == "string" and text ~= "" then into[#into + 1] = text end
end

-- `bare` asks for the form the rows draw.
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
    -- While a model is building, released or closed, the phrases of the last one stand, so the
    -- widths do not jump. Before the first model they are planned from the sources that could lead.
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

function F.widestOf(texts, measure)
    local best, widest = nil, 0
    for _, text in ipairs(texts) do
        local width = measure(text) or 0
        if width > widest then best, widest = text, width end
    end
    return best
end

function F.widestPhrase(measure)
    return F.widestOf(F.UPD.texts, measure)
end

-- The width a list gives this one column, without the list's gutters and scrollbar.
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
-- Never dropped, because it is each row's only source and age. A room too narrow for it takes the
-- compact rows, whose sublines carry the age.
F.UPDATED = { key = "updated", titleKey = "MARKET_COL_UPDATED", titleFallback = "Updated",
    cell = "text", lead = true, sample = F.widestPhrase, color = "text.low", required = true }
F.UPDATED_LEAST = { key = "updated", titleKey = "MARKET_COL_UPDATED", titleFallback = "Updated",
    cell = "text", sample = function(measure) return F.widestOf(F.UPD.least, measure) end,
    required = true }
F.PRICE = { key = "price", titleKey = "MARKET_COL_PRICE", titleFallback = "Price",
    cell = "money", hint = TEXT.colPriceHint, required = true }
-- For rows that all lead with a min buyout from one source, so the title can name the figure.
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

-- A name of about eighteen letters: the item column's floor in every set.
F.NAME_SAMPLE = "Mageweave Bandages"
F.NAME_PROBE = { key = "item", titleId = "ITEM", cell = "item", sample = F.NAME_SAMPLE }
-- The item column at the full measured name, for F.holdNames.
F.ITEM_NAMED = { key = "item", titleId = "ITEM", cell = "item", flex = true,
    minWidth = UI.MARKET_ITEM_FLOOR }

function F.refreshFloors()
    if F.floorKnown then return end
    F.floorKnown = true
    local width = F.columnWidth(F.NAME_PROBE)
    if width ~= nil and width > 0 and width ~= F.ITEM_COMPACT.minWidth then
        -- Capped, so a wider typeface never costs the wide sets a column or the pane its room.
        F.ITEM.minWidth = math.min(width, UI.MARKET_ITEM_FLOOR)
        F.ITEM_COMPACT.minWidth, F.ITEM_NAMED.minWidth = width, width
        F.gen = F.gen + 1
    end
end

-- `updated`: ages differ between rows. `fits`: the Updated column has room beside the item, its
-- buyout and its auctions. `one`: a single phrase dates every row, so the toolbar's stamp says it
-- once.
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

-- The set without the columns no open source can fill. `values`: a source carries a market value;
-- `counts`: a source carries an auction count. Cached, because F.applyColumns compares the tables
-- by identity.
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

function F.columnsOf(view)
    return F.filledColumns(view.set, view.fillMarket ~= false, view.fillAuctions ~= false)
end

function F.hasColumn(view, key)
    for _, column in ipairs(F.columnsOf(view)) do
        if column.key == key then return true end
    end
    return false
end

function F.sortable(view, key)
    if not F.hasColumn(view, key) then return false end
    local hidden = UI.ListColumnHidden
    return not (type(hidden) == "function" and view.list ~= nil and hidden(view.list, key))
end

-- Whether an open source can fill the Market value column, and the Auctions column. Before a model
-- opens, only a delivery is expected to carry either.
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

-- The item column as the pane plans with it: always at the declared floor, never the measured one.
F.ITEM_PANE = { key = "item", titleId = "ITEM", cell = "item", flex = true,
    minWidth = UI.MARKET_ITEM_FLOOR }

-- Each wide set whole, and without Market value, which is the first column to drop.
F.PLAN_SETS = {
    wide = F.COLUMN_SETS.wide,
    updated = F.COLUMN_SETS.updated,
    wideShort = { F.ITEM, F.BUYOUT, F.AUCTIONS },
    updatedShort = { F.ITEM, F.BUYOUT, F.AUCTIONS, F.UPDATED },
    paneWide = { F.ITEM_PANE, F.BUYOUT, F.AUCTIONS },
    paneUpdated = { F.ITEM_PANE, F.BUYOUT, F.AUCTIONS, F.UPDATED },
}

-- The list is handed the whole set and drops Market value itself.
F.PLAN_LIST = { wide = "wide", wideShort = "wide", updated = "updated",
    updatedShort = "updated" }

-- Whether the list draws its coins compact at `width`, by the list's own rule.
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

function F.held(view)
    local held = view.needs
    if held == nil or held.gen ~= F.gen then
        held = { gen = F.gen, tight = {}, spaced = {}, ladder = {}, named = {} }
        view.needs = held
    end
    return held
end

-- The width the plan set `name` needs with spaced or compact (`tight`) coins; false where nothing
-- can be measured.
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

function F.fits(view, name, width)
    local need = F.need(view, name, F.tightAt(view, name, width))
    return need == false or need <= width
end

function F.updatedFits(view, width)
    if type(width) ~= "number" then return true end
    return F.fits(view, "updatedShort", width)
end

F.SOURCES = { "delivered", "continuous", "scan", "peer" }
F.FINITE = { "delivered", "scan", "peer" }

-- Updated is shown when rows lead from more than one source, or from a continuous one, whose ages
-- differ per item.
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

-- The same rule before a model stands, from the sources that could lead. With no answer yet it
-- plans for Updated: if that is wrong, the pane can only widen.
function F.plansUpdated()
    local ahead = market.sourcesAhead
    if type(ahead) ~= "function" then return true end
    local finite, continuous, sweep, peer = ahead()
    if finite == nil then return true end
    if continuous then return true end
    return (finite and 1 or 0) + (sweep and 1 or 0) + (peer and 1 or 0) > 1
end

-- Whether one finite source prices every row by its min buyout, so one phrase dates them all.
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

-- For a sort key the set has no column for, the nearest column it has.
F.SORT_ACROSS = {
    compact = { buyout = "price", market = "price", updated = "auctions" },
    compactOne = { buyout = "price", market = "price", updated = "auctions" },
    wide = { price = "buyout", updated = "auctions" },
    updated = { price = "buyout" },
}

-- ── Building a mount ────────────────────────────────────────────────────────

-- The working state, for the first build and for the filters' item checks over an open model. The
-- model fills `progress`.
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
    -- A frame over the words, because a font string takes no mouse.
    local stamp = UI.Frame(root, {})
    if stamp then
        F.call(stamp, "SetAllPoints", meta)
        F.call(stamp, "EnableMouse", true)
        F.call(stamp, "SetScript", "OnEnter", function(self) F.stampEnter(view, self) end)
        F.call(stamp, "SetScript", "OnLeave", F.stampLeave)
    end
    root.stamp = stamp
    local search = UI.SearchBox(root, {
        width = UI.SECTION_SEARCH_WIDTH or 220, height = F.control(),
        onChange = function(query) F.onQuery(view, query) end,
        onEnter = function() F.onEnter(view) end,
        -- A shift-clicked item: the box shows its name, and the link finds it by id.
        onLink = function(_, link, name) F.onLink(view, link, name) end,
        takesDrops = F.picksTyped(),
    })
    root.search = search
    view.search = search
    if F.picksTyped() and type(UI.TakeLinksInView) == "function" then
        UI.TakeLinksInView(search, function() return F.takesLinks(view) end)
    end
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
    local band = UI.Panel(root, { material = "band" })
    root.band = band
    view.band = band
    if band == nil then return end
    -- The floor shown while nothing is picked (F.bandTone), one level under the band so the band's
    -- words stand over it.
    local floor = UI.Frame(band, { material = "track" })
    if floor ~= nil then
        floor._decoration = true
        -- One unit short, so the light under its lower edge stays inside the band.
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
    band.item = UI.ItemCell(band, { interactive = true, placeholder = TEXT.itemFallback,
        size = "large", font = "head" })
    band.meta = UI.Label(band, { font = "small", color = "text.mid" })
    F.call(band.meta, "SetWordWrap", false)
    band.idle = UI.Label(band, { font = "body", color = "text.mid", wrap = true, maxLines = 2 })
    band.primary = UI.Button(band, { kind = "secondary", fit = true, height = F.control(),
        onClick = function() F.onPrimary(view) end })
    band.auctioning = UI.Button(band, { kind = "secondary", fit = true, height = F.control(),
        onClick = function() F.showInAuctioning(view, view.selectedId or view.goneId) end })
    if band.auctioning then band.auctioning:SetWords(TEXT.showAuctioning) end
    band.presses = { band.primary, band.auctioning }
    -- `still`: the model's age tick repaints the band, so no chip runs a clock of its own.
    local figures = UI.FieldRows(band, { labelMin = 96, foldSource = true, still = true })
    band.figures = figures
    if figures then
        figures:AddRow("buyout", { labelResolver = TEXT.colBuyout, kind = "money", chip = true })
        figures:AddRow("market", { labelResolver = TEXT.colMarket, kind = "money", chip = true,
            figure = "market" })
        if type(BBB.RetailVariantName) == "function" then
            figures:AddRow("usual", { labelResolver = TEXT.usualPrice, kind = "money", chip = true, figure = "row" })
            figures:ShowRow("usual", false)
        end
        figures:AddRow("lastSeen", { labelResolver = TEXT.lastSeen, kind = "money", chip = true,
            figure = "row" })
    end
    local counts = UI.FieldRows(band, { labelMin = 80, foldSource = true, still = true })
    band.counts = counts
    if counts then
        -- Controls, so the stacked band can align every value to the money column's edge
        -- (F.countControls).
        band.auctionCount = UI.Value(counts, { width = 44, justify = "LEFT" })
        counts:AddRow("auctions", { labelResolver = TEXT.colAuctions, kind = "control",
            control = band.auctionCount, controlWidth = 44, chip = true, figure = "row" })
        -- Shown only while their figure draws (F.setTrendRow).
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
    -- The share of the market value stands under the two figures it compares where the sales and
    -- change rows fill the counts' side; else it is the counts' last row.
    local shareGrid = F.shareInFigures() and figures or counts
    if shareGrid then
        band.percentValue = UI.Label(shareGrid, { font = "body", color = "text.hi" })
        F.call(band.percentValue, "SetWordWrap", false)
        shareGrid:AddRow("percent", { labelResolver = TEXT.percent, kind = "control",
            control = band.percentValue, labelSpan = shareGrid == figures and 0 or nil })
    end
    view.quote = {}
end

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
        onContext = function(id) F.onContext(view, id) end,
    })
    if list == nil then return nil end
    root.list = list
    container.list = list
    view.list = list
    -- Only the player's own header click stores an order. An order the layout chooses goes through
    -- the list's own `SortBy` (F.applySort) and stores nothing.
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
            -- Repaint, because the toolbar says how many names are still loading only under the
            -- name order.
            F.paint(view)
        end
        return answer
    end
    F.buildBand(view, root)
    F.buildViews(view, root)
    if BBB.FIRST_OPEN == true and F.view == nil and type(BBB.AddEventListener) == "function" then
        BBB:AddEventListener("AUCTION_HOUSE_SHOW", "OnHouseUnderWindow", 95)
        BBB:AddEventListener("AUCTION_HOUSE_CLOSED", "OnHouseUnderWindow", 95)
    end
    F.view = view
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
    -- The set is planned again before the first paint. Start from the wide set rather than build an
    -- Updated column that may be dropped at once.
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
        working = F.workingModel(), reading = F.workingModel(), sort = sort,
        whole = F.picksTyped(),
    })
    F.call(list, "SetSubline", view.set == "compact")
    F.watch(view)
    if type(UI.OnThemeChange) == "function" then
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

-- The wanted order, or the nearest the mount's columns can show. Falling back to the shipped key
-- also takes the shipped direction, since the stored one was meant for another column.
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

-- For a market priced only by the player's own scan: no row carries an auction count, so the
-- shipped order would sort nothing.
F.FALLBACK_SORT = { key = "buyout", dir = "desc" }

-- Whether any row has a value in the column `key` orders by. Names and ages stand on every row.
function F.columnHolds(key, rows, perSource)
    if key == "buyout" then return rows > (tonumber(perSource.marketOnly) or 0) end
    if key == "market" then return (tonumber(perSource.withMarket) or rows) > 0 end
    if key == "auctions" then return (tonumber(perSource.withAuctions) or rows) > 0 end
    return true
end

-- The player's click this session wins even over an empty column; a stored or shipped order gives
-- way when its column holds no value.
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

-- Uses the list's own `SortBy`, so an order the mount chose is not stored.
function F.applySort(view)
    local list = view.list
    local key, dir = F.effectiveSort(view)
    if F.call(list, "SortKey") ~= key or F.call(list, "SortDirection") ~= dir then
        pcall(view.sortBy or list.SortBy, list, key, dir)
    end
end

-- The client carries an ancestor's show and hide down to the container, so hooking the container is
-- enough.
function F.watch(view)
    local container = view.container
    if type(container.HookScript) == "function" then
        pcall(container.HookScript, container, "OnShow", function() F.onShown(view) end)
        pcall(container.HookScript, container, "OnHide", function() F.releaseHidden(view) end)
    end
end

function F.frameNow()
    local clock = _G.GetTime
    if type(clock) ~= "function" then return nil end
    local ok, now = pcall(clock)
    if ok and type(now) == "number" then return now end
    return nil
end

-- The window's arrival and the show itself land in one frame; refresh once.
function F.onShown(view)
    if not F.visible(view) then return end
    F.refreshFilterSet(view)
    local now = F.frameNow()
    if now ~= nil and view.shownAt == now and not view.dirty then return end
    view.shownAt = now
    F.refresh(view)
end

-- A hidden region keeps its text, so the band's figures are cleared here.
function F.releaseHidden(view)
    if F.visible(view) then return end
    view.dirty = true
    view.shownAt, view.said = nil, nil
    if view.root.token then view.root.token:Close() end
    F.closeMenu(view)
    F.closeFilterMenu(view)
    F.clearBand(view)
    if type(market.dealsLift) == "function" then market.dealsLift(false) end
    -- The first build's count is dropped while off screen; the refresh on show writes it again.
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
        -- Only a resize by the player may bring in the market value by day (F.paintByDay).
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

function F.wear(frame, name)
    local ok, surface = pcall(UI.Material.surface, frame, name)
    if ok and type(surface) == "table" then frame.surface = surface end
end

-- Falls back to the window's default content size when the client gives none.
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

function F.kindFor(view, width)
    if type(width) == "number" and not F.fits(view, "wideShort", width) then return "narrow" end
    return "wide"
end

-- Skips every call that would change nothing.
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

-- `mid` is the text's vertical middle. Skips calls that would change nothing.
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
    if view.mode == "starred" and view.starList ~= nil then return view.sp, view.starList end
    return view.p, view.list
end

-- The list's own values where it has them: density, subline and the pixel grid all move the pitch.
function F.listPitch(view)
    local _, list = F.activeList(view)
    local header = tonumber(list and list._headerHeight) or 22
    local pitch = tonumber(list and list._rowHeight)
    if pitch == nil or pitch <= 0 then
        pitch = F.rowHeight() + (view.set == "compact" and (UI.LIST_SUBLINE_HEIGHT or 14) or 0)
    end
    return header, pitch
end

-- Hands the same provider back with new columns, so the search, category and selection stay. During
-- a rebuild the set stays as it is, because the counts still describe the model being replaced.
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
    local set = F.columnSet(view.kind, wants, F.updatedFits(view, width), one)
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
    -- Stacked grids show their ages in one column, so a width that stacks or unstacks them needs a
    -- repaint.
    if view.agesOver ~= nil and view.bandState == "priced"
        and F.gridsStacked(view, width) ~= view.agesOver then
        pcall(F.paintBand, view)
    end
    F.tellSublineRoom(view, width)
    F.applyColumns(view, width)
    local md, sm = F.space("md", 8), F.space("sm", 4)
    local ctrl = F.control()
    local open = not view.noSource
    view.pass = (view.pass or 0) + 1
    -- The pane is decided first, on the room without the market value by day (F.decideByDay).
    local wasByDay = view.byDayFits
    view.byDayFits = false
    local set = open and view.fset or nil
    local legacy = set ~= nil and set.house == "legacy"
    -- Deals and stars span every category and the item page stands alone: none takes the
    -- categories or the filters. The chip row costs a row only where the field's is absent.
    local plain = (view.mode or "all") == "all" and view.page == nil
    local chipRow = open and view.chips ~= nil
    local paneW = (open and plain) and F.paneWidth(view, kind, width) or nil
    local inPane, paneNeed = false, nil
    if paneW ~= nil then
        local paneTop = F.titleHeight(view) + md + (chipRow and (sm + ctrl) or 0)
        local listH = F.paneRoom(view, kind, width, height, paneTop)
        local least = UI.MARKET_PANE_MIN_ROWS * F.navRow()
        if listH < least then paneW = nil end
        -- The legacy house's filters stand over the categories only while the column still holds
        -- the categories' least rows.
        inPane = paneW ~= nil and legacy and listH - F.blockHeight(view) - md >= least
        if paneW ~= nil then paneNeed = inPane and (least + F.blockHeight(view) + md) or least end
    end
    view.paneW = paneW
    local field = open and plain and paneW == nil
    F.shown(view.category, field)
    -- The legacy house's filters stand in the pane, else behind the toolbar's button. The modern
    -- house's always stand behind its button.
    local button = plain and set ~= nil and not inPane
    view.filterPlace = set ~= nil and (inPane and "pane" or "button") or nil
    F.shown(view.filterButton, button)
    if not button then F.closeFilterMenu(view) end
    local buttonW = button and F.filterButtonWidth(view) or 0
    F.shown(view.title, true)
    local titleH = F.titleHeight(view)
    local mid = -titleH / 2
    local reserve = math.min(math.ceil(F.textWidth(view.title)), UI.SECTION_TITLE_MIN or 120)
    -- The modern button stands right of the search, as the client's own does; the legacy one beside
    -- the Category field.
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
        return true
    end
    F.call(view.itemPage, "Close")
    F.decideByDay(view, kind, width, height, top, paneNeed, wasByDay)
    F.placeTable(view, kind, width, height, top, paneW)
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

-- The pane's width, or nil for no pane. Too little room first drops Market value, then narrows the
-- pane down to `paneFloor`, then removes it.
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

-- The room the pane must leave the table: no Market value, the declared item floor and compact
-- coins, whatever the table draws, so the pane always enters at the same window width.
function F.paneShort(view)
    return F.need(view, view.updatedWanted and "paneUpdated" or "paneWide", true)
end

-- Tells the model how wide a compact row's subline is, so it can fit the figure's word and age to
-- it.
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

-- The search box yields, down to `least`, where the stamp beside it carries the rows' only age.
-- `room` holds the stamp, the gap and the box.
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

-- As wide as the widest caption of any category, so a pick never resizes the field.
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

-- Writes "Class: Sub" where it fits, else the subclass alone. The dropdown's own `Select` and
-- `SetItems` write the pair again, so this runs after them.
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

-- A hidden label for measuring words.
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

-- `untrusted` words go through the sanitizing setter.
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

function F.shownRows(view)
    local p = F.activeList(view)
    if p == nil or type(p.count) ~= "function" then return 0 end
    local ok, n = pcall(p.count, p)
    return ok and tonumber(n) or 0
end

function F.noMatchShown(view)
    local _, list = F.activeList(view)
    if type(list) ~= "table" or type(list.HostState) ~= "function" then return false end
    local ok, _, model = pcall(list.HostState, list)
    return ok and model ~= nil and model == view.noMatch
end

-- The table keeps its whole room however few rows it holds, so a search or a pick never moves the
-- band or the pane under the pointer.
function F.placeTable(view, kind, width, height, top, paneW)
    local md = F.space("md", 8)
    local listH, bandH, gap, bandShown = F.tableRoom(view, kind, width, height, top, true)
    listH = math.max(F.rowHeight() + 22, listH)
    local x = paneW ~= nil and (paneW + md) or 0
    F.placeList(view.list, view.root, x, -top, width - x, listH)
    -- Deals and Starred stand in the table's own room, the Market's table out of sight under them.
    -- Where the chips stand the page may have put the table away: it stands again here.
    if view.chips ~= nil then
        local _, on = F.activeList(view)
        if on ~= nil and on ~= view.list then
            F.placeList(on, view.root, x, -top, width - x, listH)
        end
        F.shown(view.dealList, on ~= nil and on == view.dealList)
        F.shown(view.starList, on ~= nil and on == view.starList)
        F.shown(view.list, on == nil or on == view.list)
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

-- Holds the coins compact where spaced ones would cut an item name that compact ones leave whole.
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

function F.bandForm(view, tight)
    if view.bandTight == tight then return end
    view.bandTight = tight
    for _, id in ipairs(F.FIGURE_IDS) do
        local row = F.call(view.band.figures, "Row", id)
        if type(row) == "table" then F.call(row.value, "SetTight", tight) end
    end
end

-- Answers the table's height, the band's, the gap, whether the band shows, the rows held and the
-- whole rows beside an open band. Kept for one layout pass. Only `commit` may change the band's
-- head; without it the call just computes.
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
        -- Where the large icon would cost the table a whole row, the band takes the one-row head.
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
            -- Measuring the open band above already holds the height the first pick needs. The rows
            -- take what the folded sentence leaves.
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

-- With the band folded, answers the height left once it opens, so the first pick neither removes
-- the pane nor brings it in.
function F.paneRoom(view, kind, width, height, top)
    local listH, _, _, bandShown, _, whole = F.tableRoom(view, kind, width, height, top)
    if bandShown and whole ~= nil and F.bandFolded(view) then
        local header, pitch = F.listPitch(view)
        return header + math.max(1, whole) * pitch
    end
    return listH
end

-- The market value by day stands only while the table keeps F.BY_DAY_LEAST_ROWS rows and the pane
-- its least height (`paneNeed`). It stays while the pointer is over it.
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

-- Where FirstOpen.lua loaded, the band is folded to one sentence until the first pick. After that
-- it keeps its height, so no later pick moves the list.
function F.bandFolded(view)
    return BBB.FIRST_OPEN == true and view.bandState == "idle" and not view.bandOpened
end

function F.foldedBand(view, width)
    local md = F.space("md", 8)
    local idle = view.band and view.band.idle
    if idle ~= nil then F.call(idle, "SetWidth", math.max(1, width - 2 * md)) end
    return md + math.max(F.ONE_ROW, math.ceil(F.textHeight(idle, F.ONE_ROW))) + md
end

-- The opening band may have covered the row just picked.
function F.revealSelected(view)
    local _, list = F.activeList(view)
    F.call(list, "RevealId", view.selectedId)
end

-- Held at the tallest height seen at this width, so picking another item never moves the list.
-- Leaves in `view.geo` what F.layoutBand reads back.
function F.bandHeight(view, kind, width)
    local md, sm = F.space("md", 8), F.space("sm", 4)
    local ctrl = F.control()
    local geo = view.geo
    local title = F.titleRow(view)
    local rows, stacked = F.pressPlan(view, width)
    geo.pressRows, geo.pressStacked = rows, stacked
    local pressH = rows > 0 and (rows * ctrl + (rows - 1) * sm) or 0
    local over = F.gridsStacked(view, width)
    local pad = over and sm or md
    geo.pad, geo.stacked = pad, over
    geo.gridTop = pad + title + sm + (rows > 0 and (pressH + sm) or 0)
    F.placeGrids(view, width)
    local priced = view.band ~= nil and view.bandState ~= "idle" and view.bandState ~= "gone"
    local figFold, cntFold = F.foldsPossible(view)
    local grids = F.gridsHeight(view, over, figFold, cntFold, false, priced)
    if view.bandWidth ~= width or view.bandKind ~= kind or view.bandOver ~= over then
        view.bandWidth, view.bandKind, view.bandOver, view.bandHeld = width, kind, over, 0
    end
    -- Held without the head row and the market value by day, which are decided apart.
    view.bandHeld = math.max(view.bandHeld or 0, geo.gridTop - title + grids + pad)
    local byDay = F.byDayRoom(view) and (md + (F.byDayHeight(view, width))) or 0
    return view.bandHeld + byDay + title
end

-- `over`: the grids stand one over the other. `priced`: the band shows a priced item, so what the
-- grids really lay out may raise the height.
function F.gridsHeight(view, over, figFold, cntFold, most, priced)
    local floor = F.gridsFloor(over, figFold, cntFold, most)
    local band = view.band
    if not priced or band == nil then return floor end
    local figures = tonumber(F.call(band.figures, "ContentHeight")) or 0
    local counts = tonumber(F.call(band.counts, "ContentHeight")) or 0
    local laid = over and (figures + F.space("sm", 4) + counts) or math.max(figures, counts)
    return math.max(floor, laid)
end

-- The tallest the grids can be for the open sources (`most`: for any source). A last-seen buyout
-- and the share of the market value never show together. A folded source (`figFold`, `cntFold`)
-- adds a line: at most two in the figures and one in the counts.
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

-- Each answer is 1 or 0: whether a last-seen buyout, an auction count, the player's own count, the
-- share of the market value, the sales and the price change can show. `most` assumes a last-seen
-- buyout before a model opens.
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

-- Reserve the third row before a pick on any market with a last-seen buyout.
function F.figureRows()
    if market.state() ~= "open" then return 2 end
    local _, _, _, perSource = market.counts()
    return (type(perSource) == "table" and (F.holds(perSource.continuous) or perSource.withLastSeen)) and 3 or 2
end

-- Typical sales and change figures, to measure the rows before a pick.
F.TREND_SAMPLES = { "99.9 (99.9-99.9)", "+99.9%" }

-- Which trend rows can draw (0 none, 1 the change, 2 the sales, 3 both), and the player's span.
-- Asked on every layout, so it builds no string.
function F.trendState()
    local _, _, _, _, sold, change = F.gridFill(false)
    local rows = sold * 2 + change
    if rows == 0 or type(BBB.ProfileTable) ~= "function" then return rows, nil end
    local ok, section = pcall(BBB.ProfileTable, BBB, "tooltip")
    return rows, ok and type(section) == "table" and section.change or nil
end

-- Measured from the widest words the band can carry, never from the picked item, so a pick moves
-- nothing.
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
    m.primary = math.max(press(TEXT.add()), press(TEXT.showShopping()), press(TEXT.shopThis()),
        type(BBB.RetailVariantName) == "function" and press(TEXT.chooseVariant()) or 0)
    m.auctioning = press(TEXT.showAuctioning())
    local inset = tonumber(F.call(view.band and view.band.item, "NameInset")) or F.ONE_ROW
    m.name = math.ceil(inset + F.measure(view, F.NAME_SAMPLE, "head") + 2)
    m.short = math.ceil(inset + F.measure(view, F.NAME_SAMPLE:sub(1, 9), "head") + 2)
    local chip = F.widestWidth(view, F.UPD.chips, "small")
    local rowChip = F.widestWidth(view, F.UPD.rowChips, "small")
    local figLabel = labels(96, TEXT.colBuyout(), TEXT.colMarket(), TEXT.lastSeen(),
        type(BBB.RetailVariantName) == "function" and TEXT.usualPrice() or "")
    local cntLabel
    if F.shareInFigures() then
        -- The share's label may run on across the money column, so it widens the label column only
        -- by what is left over.
        m.percentSpan = math.ceil(F.measure(view, TEXT.percentOf(F.PERCENT_CAP - 1), "body"))
        figLabel = math.max(figLabel, labels(0, TEXT.percent())
            - (md + F.moneyWidth(true) - m.percentSpan - sm))
        cntLabel = labels(80, TEXT.colAuctions(), TEXT.have(), soldWord, changeWord)
    else
        cntLabel = labels(80, TEXT.colAuctions(), TEXT.have(), TEXT.percent(), soldWord,
            changeWord)
    end
    -- Measured in compact coins: spaced ones take their extra units from the gap between the grids.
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
    -- Each label column at its widest label, shown or not, so a pick moves no value.
    local band = view.band
    F.call(band and band.figures, "SetLabelMin", figLabel)
    F.call(band and band.counts, "SetLabelMin", cntLabel)
    return m
end

function F.gridsStacked(view, width)
    return F.measures(view).sideBySide > width - 2 * F.space("md", 8)
end

-- Answers the rows the buttons take under the item row (0 when they fit beside the item's name),
-- and whether they stand one over the other.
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

-- Setting another icon size changes the name's inset, so the measures are dropped.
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

function F.gridFloor(rows)
    return rows * F.rowHeight() + (rows - 1) * F.space("xs", 2)
end

-- The width a grid needs: its label column and its widest row.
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

-- What stands before each row's source, for F.gridNeed. The zeros are filled in at each layout.
F.FIG_TAKEN = { buyout = 0, market = 0, usual = 0, lastSeen = 0, percent = 0 }
F.CNT_TAKEN = { auctions = F.AUCTION_COUNT_WIDTH, sold = 0, change = 0, have = 0, percent = 0 }
F.FIGURE_IDS = { "buyout", "market", "usual", "lastSeen" }
-- Each grid's figures in display order, with the basis that dates each (F.shareAges).
F.AGE_RUNS = {
    { grid = "figures", ids = F.FIGURE_IDS,
        basis = { buyout = false, market = "market", usual = "row", lastSeen = "row" } },
    { grid = "counts", ids = { "auctions", "sold", "change" },
        basis = { auctions = "row", sold = "row", change = "row" } },
}

function F.moneyWidth(tight)
    local ok, money = pcall(UI.MoneyColumnWidth, tight == true)
    return ok and tonumber(money) or UI.MONEY_COLUMN_FLOOR or 96
end

-- The line a source folds onto under its figure.
function F.subRow()
    local t = UI.Theme
    if type(t) == "table" and type(t.row) == "function" then
        local ok, value = pcall(t.row, "compact")
        if ok and type(value) == "number" then return value end
    end
    return 16
end

-- Answers the figures' label width, the counts' label width, the counts' control width, and the
-- shared label width. The grids share one label column only where the counts' wider labels would
-- leave their values too narrow; otherwise the last answer is nil.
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

-- Whether the figures' sources can fold onto a line of their own, and whether the counts' can. Told
-- from the widest phrase the open sources can show, so the held height has that room before any
-- pick.
function F.foldsPossible(view)
    local U = F.UPD
    if #U.chips == 0 then return false, false end
    local md, sm = F.space("md", 8), F.space("sm", 4)
    local geo = view.geo
    local figW, cntW = geo.figW, geo.cntW
    local figLabel, cntLabel, controlW = geo.figLabel, geo.cntLabel, geo.controlW
    local money = F.moneyWidth()
    local figs = F.widestWidth(view, U.chips, "small") > figW - (figLabel + md) - money - sm - 0.5
    -- Without an auction count, the sales or change figure comes first and its source follows it.
    local _, _, _, perSource = market.counts()
    if type(perSource) == "table" and (tonumber(perSource.trendAlone) or 0) > 0 then
        controlW = math.max(controlW, F.measures(view).trendW)
    end
    local cnts = F.widestWidth(view, U.rowChips, "small")
        > cntW - (cntLabel + md) - controlW - sm - 0.5
    return figs, cnts
end

-- Leaves the widths it laid out with in `view.geo` for F.foldsPossible.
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
        figTaken.buyout, figTaken.market, figTaken.usual, figTaken.lastSeen = money, money, money, money
        F.CNT_TAKEN.sold = F.trendWidth(band.soldValue)
        F.CNT_TAKEN.change = F.trendWidth(band.changeValue)
        local fNeed = F.gridNeed(band.figures, figTaken)
        local cNeed = F.gridNeed(band.counts, F.CNT_TAKEN)
        -- The spaced coins take their extra units from the gap, down to `md`.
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

-- Side by side, the counts read from their label's side at their own widths. Stacked, they end on
-- the money column's edge, `width` wide.
function F.countControls(view, stacked, width)
    local band = view.band
    local money = width or F.moneyWidth()
    F.setControl(band.counts, "auctions", band.auctionCount,
        stacked and money or F.AUCTION_COUNT_WIDTH, stacked)
    -- Their source follows the value, so each control is as wide as its words.
    for id, region in pairs({ sold = band.soldValue, change = band.changeValue }) do
        local w = F.trendWidth(region)
        F.setControl(band.counts, id, region, stacked and math.max(money, w) or w, stacked)
    end
    F.setControl(band.counts, "percent", band.percentValue, stacked and money or nil, stacked)
    F.setControl(band.counts, "have", band.haveValue,
        stacked and math.max(money, math.ceil(F.textWidth(band.haveValue))) or nil, stacked)
end

-- On a client that draws the sales and change rows, those fill the counts' side.
function F.shareInFigures()
    return F.answers("TooltipTrendOffered") == true
end

-- Ends the share on the figures' money column. Lays the grid out again only where that moved it.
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
    -- The grid reads `controlWidth` at each layout.
    row.controlWidth = width
    local justify = right and "RIGHT" or "LEFT"
    if region._mkJustify ~= justify then
        region._mkJustify = justify
        F.call(region, "SetJustifyH", justify)
    end
end

-- At least one unit, so the control row keeps a width.
function F.trendWidth(region)
    return math.max(1, math.ceil(F.textWidth(region)))
end

function F.setCount(region, text)
    if region == nil then return end
    if text == nil then
        F.call(region, "Clear")
    else
        F.call(region, "SetResolver", function() return text end)
    end
end

-- A card under a picked item, a sunk floor while nothing is picked, so the held room does not look
-- like an empty panel.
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
    -- The item cell is as wide as its name; the meta after it is cut where the buttons start.
    local cellW, whose = F.shareRow(view, band.item, title, itemRight - itemX, view.metaWhose)
    F.place(band.item, band, itemX, itemMid + title / 2, cellW, title)
    F.call(band.item, "SetCellWidth", cellW)
    local metaX = itemX + cellW + md
    local metaW = math.max(1, itemRight - metaX)
    F.sayMeta(view, whose, metaW)
    F.line(band.meta, band, metaX, itemMid, metaW)
    local gridTop = geo.gridTop or (md + title + sm)
    local refused = view.refused == true
    F.shown(band.figures, not idle and not gone and not refused)
    F.shown(band.counts, not idle and not gone and not refused)
    if idle then
        -- The request for a pick stands in the middle of the bare band; the "gone" sentence stands
        -- where the figures would.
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

function F.placeRefusal(view, gridTop, inner)
    local band = view.band
    local shown = view.refused == true
    F.shown(band.refusalMark, shown)
    F.shown(band.refusal, shown)
    if not shown or not band.refusal then return end
    local md, xs = F.space("md", 8), F.space("xs", 2)
    -- The mark centres its glyph in its box, so the first line of words is lowered to its middle.
    local textX = md + F.REFUSAL_MARK + xs
    F.place(band.refusalMark, band, md, -gridTop, F.REFUSAL_MARK, nil)
    F.place(band.refusal, band, textX, -gridTop - xs, math.max(1, md + inner - textX), nil)
end

-- A hidden region keeps its text, so the figures are cleared, not only hidden.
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

-- In Deals and Starred, two rows of one Retail item keep separate selections.
function F.itemId(id)
    if type(id) == "string" and type(BBB.RetailVariantItemId) == "function" then
        return BBB.RetailVariantItemId(id)
    end
    return id
end

-- The version of item `id` the panel shows, as its prices and its line name it: the
-- one a deal's or a star's row stands on, or the one the link the player gave the Market names.
-- nil: the item.
function F.versionFor(view, id)
    if type(id) == "string" then return id, nil, id end
    if view.mode ~= "all" and view.mode ~= nil then
        local p = F.activeList(view)
        local row = p ~= nil and F.dealRow(p, id) or nil
        if row == nil or row.variant == nil then return nil end
        return row.variant, row.suffix
    end
    if view.browseKey and F.itemId(view.browseKey) == id then return view.browseKey, nil, view.browseKey end
    if view.linkId ~= id then return nil end
    local variant = F.variantOf(view.linked or view.raw)
    if type(variant) == "string" then
        if F.itemId(variant) == id then return variant, nil, variant end
        return nil
    end
    if variant == nil then return nil end
    return variant, F.ask("ItemSuffixOfBonus", variant)
end

-- The version a link names, or nil.
function F.variantOf(link)
    local read = BBB.RetailVariantKey or (type(BBB.Containers) == "table" and BBB.Containers.PriceVariantOf)
    if type(read) ~= "function" then return nil end
    local ok, variant = pcall(read, link)
    variant = ok and BBB.PlainValue(variant) or nil
    if type(variant) == "string" and F.itemId(variant) then return variant end
    return type(variant) == "number" and variant or nil
end

-- Whose an item's figures are, where it comes in versions and none leads them: any variant's, and
-- that the version asked for has no price, in the forms to say it by, the longest first; nil for any
-- other item.
function F.versionMeta(id, variant, own)
    if own or not market.anyVariant(id) then return nil end
    local any = TEXT.anyVariant()
    if variant == nil then return { any } end
    if type(variant) == "string" then return { TEXT.variantNoPrice(TEXT.thisVariant()) } end
    local suffix = F.ask("ItemSuffixOfBonus", variant)
    local words = suffix ~= nil and F.ask("ItemSuffixName", suffix) or nil
    local none = TEXT.variantNoPrice(words or TEXT.thisVariant())
    return { TEXT.join(none, any), none, any }
end

-- `room` shared between the item's name in `cell` and the words that say whose its figures are
-- (`forms`, F.versionMeta's; nil for none), which are never cut: the name gives way to them, but the
-- longest form stands only beside a whole name and the next beside a short one. Answers the cell's
-- width, the words and which form they are.
function F.shareRow(view, cell, least, room, forms)
    local named, short = F.nameWidth(cell, least), F.measures(view).short
    local width, at = room, nil
    for k, form in ipairs(forms or {}) do
        at = k
        width = room - F.space("md", 8) - math.ceil(F.measure(view, form, "small", true)) - 1
        if width >= math.min(named, k > 1 and short or named) then break end
    end
    return math.max(48, math.min(named, width)), at and forms[at], at
end

-- The words beside the item: whose its figures are, then the rest where that cuts nothing.
function F.sayMeta(view, whose, width)
    local text, rest = whose or view.metaRest, whose ~= nil and view.metaRest or nil
    if rest ~= nil then
        local both = TEXT.join(whose, rest)
        if F.measure(view, both, "small", true) <= width then text = both end
    end
    F.call(view.band.meta, text ~= nil and "SetUntrusted" or "Clear", text)
end

-- The item in `cell`, or its version by its own name: the game's, else the link's.
function F.bindName(cell, id, variant, link)
    if type(variant) == "string" then
        return F.bindItem(cell, { itemId = id, retailKey = variant,
            link = F.variantOf(link) == variant and link or nil })
    end
    local suffix = variant ~= nil and F.ask("ItemSuffixOfBonus", variant) or nil
    if variant ~= nil and suffix == nil and type(cell) == "table" and type(cell.BindItem) == "function" then
        local _, name, whole = F.linkParts(link)
        if name ~= nil and name ~= "" then
            cell:BindItem(id, name, F.qualityOf(id), whole)
            return
        end
    end
    F.bindItem(cell, { itemId = id, suffix = suffix })
end

-- What an item cell takes to draw its whole name, a version's words included.
function F.nameWidth(cell, least)
    local inset = tonumber(F.call(cell, "NameInset")) or least
    local tail = cell._boundTail ~= nil and tonumber(cell._tailNatural) or 0
    return math.ceil(inset + F.textWidth(cell.text) + tail + 2)
end

-- Where the player's lists still want the item, or its version `suffix` (BBB:ShoppingListsHolding), or nil;
-- how many lists there are is kept for F.targetList.
function F.listsHolding(id, suffix, retailKey)
    local held, count = F.askShopping("ShoppingListsHolding", F.itemId(id), suffix, retailKey)
    F.listCount = count
    return held
end

function F.ask(name, ...)
    local fn = BBB[name]
    if type(fn) ~= "function" then return nil end
    local ok, value = pcall(fn, BBB, ...)
    if not ok then return nil end
    return value
end


-- Quoted again on every repaint, so a figure that an update removed leaves the band.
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
        view.metaWhose, view.metaRest = nil, nil
        F.call(band.meta, "Clear")
        F.call(band.idle, "SetResolver", view.said or view.byDayHeld and TEXT.pickHistory or TEXT.pick)
        F.shown(band.primary, false)
        F.shown(band.auctioning, false)
        view.bandState = "idle"
        return
    end
    view.bandOpened = true
    local selected = id
    local variant, suffix, retailKey = F.versionFor(view, id)
    id = F.itemId(id)
    local q = market.detailQuote(id, view.quote, variant)
    local priced = q ~= nil and (q.buyout ~= nil or q.market ~= nil or market.pastListing(q))
    -- A version's own price leads: what the item alone has (its two weeks, its sales, what of
    -- any version is carried) stays out.
    local own = priced and variant ~= nil and q.variantExact == true
    local refusal = view.refusal
    view.refused = refusal ~= nil and refusal.id == selected
    if view.refused then
        F.call(F.ensureRefusal(band), "SetUntrusted", refusal.text)
    else
        F.call(band.refusal, "Clear")
    end
    if view.refused then
        -- The refusal's sentence stands where the figures would, or the words that there are none.
        F.clearBand(view)
        view.bandState = "priced"
    elseif not priced then
        F.clearBand(view)
        view.bandState = "gone"
        local words = TEXT.gone
        if retailKey then words = TEXT.noExact
        elseif type(BBB.RetailRequiresVariant) == "function" and BBB.RetailRequiresVariant(id) then
            words = TEXT.chooseVariant
        end
        F.call(band.idle, "SetResolver", words)
    else
        view.bandState = "priced"
        F.call(figures, "SetMoney", "buyout", q.buyout)
        F.call(figures, "SetQuote", "buyout", q.buyout ~= nil and q or nil)
        F.call(figures, "SetMoney", "market", q.market)
        F.call(figures, "SetQuote", "market", q.market ~= nil and q or nil, "market")
        if figures.usual then
            local usual = retailKey and q.usualBuyout or nil
            F.call(figures, "SetMoney", "usual", usual)
            F.call(figures, "SetQuote", "usual", usual and F.ageQuote(q, "usual") or nil, "row")
            F.call(figures, "ShowRow", "usual", usual ~= nil)
            F.call(figures, "ShowRow", "market", retailKey == nil and not market.pastListing(q))
            F.call(figures, "ShowRow", "buyout", not market.pastListing(q))
        end
        F.call(figures, "SetMoney", "lastSeen", q.lastSeen)
        F.call(figures, "SetQuote", "lastSeen", q.lastSeen ~= nil and q or nil, "row")
        F.call(figures, "ShowRow", "lastSeen", q.lastSeen ~= nil)
        F.call(band.auctionCount, "BindCount", q.auctions)
        F.call(counts, "SetQuote", "auctions", q.auctions ~= nil and q or nil, "row")
        F.call(counts, "ShowRow", "auctions", q.auctions ~= nil)
        F.paintTrend(view, q)
        local bags, all = F.itemCounts(id)
        local have = nil
        if own then
            have = nil
        elseif all > bags then
            have = TEXT.bagsAndBank(bags, all - bags)
        elseif bags > 0 then
            have = TEXT.bags(bags)
        end
        F.setCount(band.haveValue, have)
        F.call(counts, "ShowRow", "have", have ~= nil)
        local percent = nil
        if q.buyout ~= nil and q.market ~= nil and q.market > 0 then
            -- The client's `%d` casts through a 32-bit long, so a huge listing over a tiny market
            -- value would print a wrapped figure. Past the cap no share is shown.
            local ratio = math.floor(q.buyout * 100 / q.market + 0.5)
            if ratio < F.PERCENT_CAP then percent = TEXT.percentOf(ratio) end
        end
        F.setCount(band.percentValue, percent)
        F.call(F.shareInFigures() and figures or counts, "ShowRow", "percent", percent ~= nil)
        F.shareAges(view, q)
        F.paintByDay(view, not own and id or nil)
    end
    F.bindName(band.item, id, retailKey or own and variant or nil, view.linked or view.raw)
    F.paintMetaParts(view, id, priced and q or nil, suffix, F.versionMeta(id, variant, own), retailKey)
    -- The presses: the item onto the player's list, then to it (and there after a
    -- refusal Shopping is where the remedy lies); and to Auctioning while the player
    -- carries some. A deal is added by Shop these alone.
    local held = F.listsHolding(id, suffix, retailKey)
    local onward = held ~= nil or (view.refused and F.SHOPPING_REMEDY[refusal.code] == true)
    view.shopsHere = not view.refused and view.mode ~= "deals" and F.shopsHere()
    F.call(band.primary, "SetWords", F.needsVariant(view, selected) and TEXT.chooseVariant
        or view.shopsHere and TEXT.shopThis or onward and TEXT.showShopping or TEXT.add)
    if onward and type(UI.SectionPress) == "function" then
        UI.SectionPress(band.primary, "shopping")
    else
        F.call(band.primary, "SetReason", nil)
    end
    F.shown(band.primary, onward or view.mode ~= "deals")
    local carried = F.carried(id, retailKey) and F.canGo("auctioning")
    F.shown(band.auctioning, carried)
end

-- ── The market value by day ─────────────────────────────────────────────────
--
-- Where the line widget loaded (Retail and WoW Forever), a row at the band's foot: the
-- label, the selected item's line over its fourteen days and, under its ends, the date and
-- the amount of the first and the last day that has one. The
-- band holds the row's room only while the realm's delivery holds a line, so without one
-- it is the band it was; with one, an item that has none leaves the room bare.

-- BY_DAY_PLOT: the line's height. BY_DAY_LEAST: the least width beside its label, under which the
-- label stands above it. BY_DAY_LEAST_ROWS: the table rows that must remain. BY_DAY_TICK: seconds
-- between pointer reads.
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
    F.hoverByDay(line, view)
    F.showByDay(view, false)
end

-- `line` names the day under the pointer from `owner`'s `byDayPoints` and `byDayEnd`.
function F.hoverByDay(line, owner)
    line._mkView = owner
    F.call(line, "EnableMouse", true)
    F.call(line, "SetScript", "OnEnter", F.byDayEnter)
    F.call(line, "SetScript", "OnLeave", F.byDayLeave)
    -- The client need not send OnLeave to a frame that hides under the pointer.
    if not F.call(line, "HookScript", "OnHide", F.byDayLeave) then
        F.call(line, "SetScript", "OnHide", F.byDayLeave)
    end
end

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

function F.askByDay(view)
    local band = view.band
    if band == nil or type(UI.PriceLine) ~= "function" or type(market.byDayHeld) ~= "function" then
        return false
    end
    local ok, held = pcall(market.byDayHeld)
    return ok and held == true
end

-- Before the row is built, room is held only while F.decideByDay asks (`byDayAsk`).
function F.byDayRoom(view)
    local band = view.band
    return view.byDayHeld == true and view.byDayFits == true and band ~= nil
        and (band.byDay ~= nil or view.byDayAsk == true)
end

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

-- Answers the row's height, whether its label stands above the line, the label's width and the
-- height of a line of text. Measured from the words, so an item without a line holds the same room.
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

function F.snap(frame, units)
    local t = UI.Theme
    if type(t) == "table" and type(t.snap) == "function" then
        local ok, value = pcall(t.snap, frame, units)
        if ok and type(value) == "number" then return value end
    end
    return units
end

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
    F.sayEnds(view, view, band.byDayFirst, band.byDayLast, band, plotX,
        -(plotTop + F.BY_DAY_PLOT + xs), plotW, lineH)
end

-- The words under a line's two ends, over `width` at `x`, `y` of `parent`: `owner`'s first and last
-- day with an amount, each its date and that amount. Where both have no room the dates go, never
-- an amount.
function F.sayEnds(view, owner, first, last, parent, x, y, width, height)
    local points, endDay = owner.byDayPoints, owner.byDayEnd
    if type(points) ~= "table" or type(endDay) ~= "number" then return end
    local from, to = nil, nil
    for day = 1, 14 do
        if points[day] ~= nil then from, to = from or day, day end
    end
    if from == nil then return end
    local a, b = F.money(points[from]) or "", F.money(points[to]) or ""
    local dated = TEXT.join(F.dayDate(endDay - 14 + from) or "", a)
    local datedLast = TEXT.join(F.dayDate(endDay - 14 + to) or "", b)
    local gap = F.space("md", 8)
    local lastW = F.measure(view, datedLast, "small")
    if F.measure(view, dated, "small") + lastW + gap <= width then
        a, b = dated, datedLast
    else
        lastW = F.measure(view, b, "small")
    end
    lastW = math.min(width, math.ceil(lastW) + 1)
    F.setWords(first, a)
    F.setWords(last, b)
    F.place(first, parent, x, y, math.max(1, width - lastW), height)
    F.place(last, parent, x + width - lastW, y, lastW, height)
end

-- A label's own text, coins and all, written again only when it moved; nil empties it.
function F.setWords(region, text)
    if type(region) ~= "table" or region._mkWords == text then return end
    region._mkWords = text
    if text == nil then return F.call(region, "Clear") end
    region._mkWordsFn = region._mkWordsFn or function() return region._mkWords end
    F.call(region, "SetResolver", region._mkWordsFn)
end

-- The row is built only by the player's own pick or resize, and only once the layout has decided
-- for it (`decided`); never when the window opens or a delivery lands.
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
    -- Its ends are said by the layout every pick and paint ends in (F.placeByDay).
    view.byDayEnd, view.byDayShown = endDay, true
    -- Makes a hover over the line write its tooltip again from the new figures.
    line._mkDay = nil
end

-- Each day of the line is a UTC day, so its date is read in UTC.
function F.dayDate(day)
    return UI.ShortDate(day * F.DAY, "!")
end

-- The game's own word for that day of the week; day 0 was a Thursday.
F.WEEKDAYS = { "WEEKDAY_SUNDAY", "WEEKDAY_MONDAY", "WEEKDAY_TUESDAY", "WEEKDAY_WEDNESDAY",
    "WEEKDAY_THURSDAY", "WEEKDAY_FRIDAY", "WEEKDAY_SATURDAY" }
function F.dayName(day)
    local word = rawget(_G, F.WEEKDAYS[(day + 4) % 7 + 1])
    local date = F.dayDate(day)
    return type(word) == "string" and word ~= "" and TEXT.join(word, date) or date
end

function F.clearByDay(view)
    local band = view.band
    local line = band and band.byDay
    if line == nil then return end
    F.call(line, "Clear")
    view.byDayShown, view.byDayEnd = false, nil
    F.setWords(band.byDayFirst, nil)
    F.setWords(band.byDayLast, nil)
    F.showByDay(view, false)
    F.byDayLeave(line)
end

-- OnUpdate runs only while the pointer is over the line.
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

-- The client may answer a secret value; that counts as no answer.
function F.plainNumber(object, method)
    local fn = type(object) == "table" and object[method] or nil
    if type(fn) ~= "function" then return nil end
    local ok, value = pcall(fn, object)
    if not ok then return nil end
    value = BBB.PlainValue(value)
    if type(value) ~= "number" or value ~= value then return nil end
    return value
end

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

-- The day, its weekday first, then its market value or that it had none.
function F.byDayTip(view, frame, day)
    local tip = _G.GameTooltip
    local points = type(view) == "table" and view.byDayPoints or nil
    local endDay = type(view) == "table" and view.byDayEnd or nil
    if type(tip) ~= "table" or type(tip.SetOwner) ~= "function" or type(tip.Show) ~= "function"
        or type(points) ~= "table" or type(endDay) ~= "number" then
        return
    end
    pcall(tip.SetOwner, tip, frame, "ANCHOR_RIGHT")
    F.tipLine(tip, F.dayName(endDay - 14 + day), "title")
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

-- The sales and change figures, display only: the tooltip's own words (BBB:SalesTrendRows) over the
-- cells the quote carries, nil for a figure that does not draw, the estimate's range beside it only under
-- the tooltip's own Range switch.
function F.trendWords(q)
    local sold, change
    if type(BBB.SalesTrendRows) == "function" then
        local tooltip = F.ask("ProfileTable", "tooltip")
        local plain = not (type(tooltip) == "table" and tooltip.soldRange == true)
        local ok, _, soldText, _, changeText = pcall(BBB.SalesTrendRows, BBB, q.soldPerDay,
            q.soldPerDayLow, q.soldPerDayHigh, q.trend1d, q.trend3d, q.trend7d, nil, plain)
        if ok then sold, change = soldText, changeText end
    end
    return sold, change
end

-- Their rows, each only where its figure draws.
function F.paintTrend(view, q)
    local band = view.band
    local sold, change = F.trendWords(q)
    F.setTrendRow(band, "sold", band.soldValue, sold, q)
    F.setTrendRow(band, "change", band.changeValue, change, q)
    -- The label names the player's span, which the Settings page may have changed.
    if change ~= nil then
        local row = F.call(band.counts, "Row", "change")
        if type(row) == "table" then F.call(row.label, "Refresh") end
    end
end

-- A row already empty is left alone, to save laying the grid out again.
function F.setTrendRow(band, id, region, text, q)
    if region == nil then return end
    band.trendShown = band.trendShown or {}
    if text == nil and not band.trendShown[id] then return end
    band.trendShown[id] = text ~= nil
    F.setCount(region, text)
    F.call(band.counts, "SetQuote", id, text ~= nil and q or nil, "row")
    F.call(band.counts, "ShowRow", id, text ~= nil)
end

-- A local scan updates the listing and auction count, never the delivered usual price.
function F.ageQuote(q, id)
    if id == "usual" and q and q.fromScan then
        return { rowAsOf = q.usualAsOf, rowSource = "delivered" }
    end
    return q
end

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

-- Consecutive figures of one source and one age show that age once, on the first. Stacked grids
-- count as one column.
function F.shareAges(view, q)
    local band = view.band
    local over = F.gridsStacked(view, view.layoutWidth or (F.size(view)))
    view.agesOver = over
    local last = nil
    for _, run in ipairs(F.AGE_RUNS) do
        local grid = band[run.grid]
        if not over then last = nil end
        last = F.shareRun(grid, run, q, last)
    end
end

-- One grid's part of that: `last` is what dated the figure above it. Answers what dates its last one.
function F.shareRun(grid, run, q, last)
    for _, id in ipairs(run.ids) do
        local row = F.call(grid, "Row", id)
        if type(row) == "table" and row.shown and row.chip ~= nil then
            local basis = run.basis[id]
            local text = F.call(row.chip, "Text")
            local key = type(text) == "string" and text ~= ""
                and (F.figureDate(F.ageQuote(q, id), basis) .. "\0" .. text) or nil
            if key ~= nil and key == last then
                F.call(grid, "SetQuote", id, nil)
            else
                last = key
            end
        end
    end
    return last
end

-- The item page's column of figures, which says an age once the same way.
F.PAGE_RUN = { ids = { "buyout", "market", "usual", "lastSeen", "auctions", "sold", "change" },
    basis = { buyout = false, market = "market", usual = "row", lastSeen = "row", auctions = "row", sold = "row",
        change = "row" } }

function F.qualityOf(id)
    if type(market.qualityOf) ~= "function" then return nil end
    local ok, quality = pcall(market.qualityOf, id)
    if ok and type(quality) == "number" then return quality end
    return nil
end

-- From this percentage up, no share of the market value is shown.
F.PERCENT_CAP = 100000

-- Refusals the player can mend in Shopping. An unreadable store is left out: only a /reload mends
-- that.
F.SHOPPING_REMEDY = { list_full = true, lines_full = true, lists_full = true }

-- The meta beside the item: whose its figures are (`versions`, F.versionMeta), then the rest: not in
-- the newest scan, and the player's lists (or, before an add, the list it would fill; Deals has none). A
-- refused add has its own line. The layout says what has room (F.sayMeta).
F.PARTS = {}

function F.paintMetaParts(view, id, q, suffix, versions, retailKey)
    local parts = F.PARTS
    for k = #parts, 1, -1 do parts[k] = nil end
    if q ~= nil and q.notListed and q.buyout == nil then
        parts[#parts + 1] = TEXT.notListed()
    end
    local held = F.listsHolding(id, suffix, retailKey)
    if held ~= nil then
        parts[#parts + 1] = held.count > 1 and TEXT.onLists(held.count) or TEXT.onList(held.name)
    elseif q ~= nil and not view.refused and view.mode ~= "deals" then
        local target = F.targetList()
        if target ~= nil then parts[#parts + 1] = TEXT.addsTo(target) end
    end
    local rest = parts[1]
    for k = 2, #parts do rest = TEXT.join(rest, parts[k]) end
    view.metaWhose, view.metaRest = q ~= nil and versions or nil, rest
end

-- ── Presses ─────────────────────────────────────────────────────────────────

-- After an add the same button opens Shopping. Presses this soon are ignored, so the second half of
-- a double click does not leave the Market.
F.ADD_SETTLE_SECONDS = 0.5

function F.onPrimary(view)
    local id = view.selectedId or view.goneId
    if id == nil then return end
    if F.needsVariant(view, id) then return F.openPage(view, id) end
    if view.shopsHere and F.shopsHere() then return F.shopThis(view, id) end
    local held = F.listsHolding(id, select(2, F.versionFor(view, id)))
    local refusal = view.refusal
    local remedy = refusal ~= nil and refusal.id == id and F.SHOPPING_REMEDY[refusal.code]
    if held ~= nil or remedy then
        local now, added = F.frameNow(), view.addedAt
        if now ~= nil and added ~= nil and now - added >= 0
            and now - added < F.ADD_SETTLE_SECONDS then
            return
        end
        F.showInShopping(held)
        return
    end
    F.addToList(view, id)
end

-- Shopping, open on the item's own line on the list that holds it, or with no line named on the
-- list's first still to buy, of `lines` first, `said` over it (Shopping.lua's ShoppingShowList). A
-- Shopping the player hid is neither opened nor has a line picked in it.
function F.showInShopping(held)
    if not F.canGo("shopping") then return end
    if held ~= nil and held.listId ~= nil and held.key == nil then
        F.ask("ShoppingShowList", held.listId, held.lines, held.said, held.short)
    elseif held ~= nil and held.listId ~= nil then
        F.ask("ShoppingPickList", "local:" .. tostring(held.listId))
        F.ask("ShoppingSelect", held.key)
    end
    UI.ShowSection("shopping")
end

-- The item onto the list an add fills, never the deals list, whose lines are Shop these'; a list
-- that will not take it says why on the band, until another pick.
function F.needsVariant(view, id)
    return type(BBB.RetailRequiresVariant) == "function" and F.versionFor(view, id) == nil
        and BBB.RetailRequiresVariant(id) == true
end

function F.addToList(view, id)
    if F.needsVariant(view, id) then return F.openPage(view, id) end
    view.addedAt = F.frameNow()
    local _, suffix, retailKey = F.versionFor(view, id)
    local _, code, sentence = F.askShopping("ShoppingAddItem", F.itemId(id), 1, nil, nil, suffix,
        { notDeals = true, retailKey = retailKey })
    F.refused(view, id, code, sentence)
end

-- Whether the press goes the whole way (Retail and WoW Forever): at an open auction house, with a Shopping the
-- player has not hidden.
function F.shopsHere()
    return BBB.FIRST_OPEN == true and type(BBB.ShoppingShopItem) == "function" and F.answers("IsAuctionHouseOpen")
        and F.canGo("shopping")
end

-- Shop this: the item's line, a new one or the one a list holds, picked on Shopping, which reads it as it comes
-- into view.
function F.shopThis(view, id)
    view.addedAt = F.frameNow()
    local _, suffix, retailKey = F.versionFor(view, id)
    local key, code, sentence = F.askShopping("ShoppingShopItem", F.itemId(id), suffix, retailKey)
    if key ~= nil then
        view.refusal = nil
        return UI.ShowSection("shopping")
    end
    F.refused(view, id, code, sentence)
end

function F.askShopping(name, ...)
    if type(BBB[name]) ~= "function" then return nil end
    local ok, key, code, sentence = pcall(BBB[name], BBB, ...)
    if ok then return key, code, sentence end
    return nil
end

-- What Shopping said of an item it did not take, on the band until another pick. A green named by no version is
-- shown there by its versions instead, for the player to pick one.
function F.refused(view, id, code, sentence)
    view.refusal = nil
    if code == "needs_version" and type(BBB.RetailVariantName) == "function" and view.mode == "all" then
        if market.versionIds(id, {}) > 0 then return F.openPage(view, id) end
    end
    if code == "needs_version" and F.canGo("shopping") and F.ask("ShoppingShowVersions", id) == true then
        return UI.ShowSection("shopping")
    end
    if type(sentence) == "string" and sentence ~= "" then
        view.refusal = { id = id, text = sentence, code = code }
    end
    F.paint(view)
end

-- The house opened or closed: the press says what it does now.
function BBB:OnHouseUnderWindow()
    if F.view ~= nil then F.paint(F.view) end
end

-- Nil while the player keeps fewer than two lists.
function F.targetList()
    if (F.listCount or 0) < 2 then return nil end
    local name = F.ask("ShoppingTargetListName", true)
    if type(name) ~= "string" or name == "" then return nil end
    return name
end

function F.canGo(id)
    return type(UI.Section) == "function" and UI.Section(id) ~= nil
        and not (type(UI.SectionHidden) == "function" and UI.SectionHidden(id))
end

function F.carried(id, key)
    if F.itemCounts(id) == 0 then return false end
    if key == nil then return true end
    local page = UI.MarketItemPage
    return id ~= 82800 and page ~= nil and page.carriedVersions(id)[key] ~= nil
end

function F.showInAuctioning(view, id)
    if not F.canGo("auctioning") then return end
    local _, _, retailKey = F.versionFor(view, id)
    if retailKey then
        if F.ask("AuctioningShowItem", F.itemId(id), retailKey) == true then UI.ShowSection("auctioning") end
        return
    end
    UI.ShowSection("auctioning")
    F.ask("AuctioningShowItem", id)
end

-- ── The toolbar's controls ──────────────────────────────────────────────────

-- The first item link's id, its name without texture or atlas escapes (a crafted reagent's quality
-- mark), and the link itself.
function F.linkParts(text)
    if type(text) ~= "string" then return nil end
    local link, id, name = text:match("(|Hitem:(%d+)[^|]*|h%[(.-)%]|h)")
    if link == nil then return nil end
    name = name:gsub("|A.-|a", ""):gsub("|T.-|t", "")
    return tonumber(id), name:match("^%s*(.-)%s*$") or "", link
end

-- Replaces every link by its bracketed words and drops the colour and texture escapes.
function F.plainWords(text)
    text = text:gsub("|H.-|h%[(.-)%]|h", "%1"):gsub("|H.-|h(.-)|h", "%1")
    text = text:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|cn[^:|]*:", ""):gsub("|r", "")
    text = text:gsub("|A.-|a", ""):gsub("|T.-|t", "")
    return text:match("^%s*(.-)%s*$") or ""
end

function F.onQuery(view, query, link)
    view.browseKey = nil
    query = type(query) == "string" and query or ""
    local raw = F.call(view.search, "GetContents")
    raw = type(raw) == "string" and raw or ""
    -- A given link holds while the box still shows its name. It filters alone, so the picked
    -- category is dropped.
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
    if changed or link ~= nil then view.unpicked = true end
    -- New words, so the pick owed for the old ones is dropped.
    if query ~= view.query or raw ~= view.raw or link ~= nil then
        view.enterOwed = nil
        if view.page ~= nil then F.closePage(view, true) end
    end
    view.query, view.raw = query, raw
    local id = F.linkParts(view.linked or raw)
    local wanted = id or false
    if wanted ~= view.linkId and view.p ~= nil then
        view.linkId = wanted
        view.selectedAt = nil
        market.setLinkFilter(view.p, id)
    end
    F.call(view.list, "SetFilter", query)
    F.call(view.starList, "SetFilter", query)
    if view.dp ~= nil then
        F.call(view.dealList, "SetFilter", query)
        if changed and query ~= "" then F.filterPicks(view) end
    end
    F.pickTyped(view)
    F.paint(view)
end

-- Retail and WoW Forever: a whole name typed picks its item, Enter takes the top row, and the box
-- takes a link or a dragged item with no click on it first.
function F.picksTyped()
    return BBB.FIRST_OPEN == true
end

-- The item the words name whole is picked where no row was since they changed; once its row leaves
-- with the words, so does that pick. A row the player picked is never touched.
function F.pickTyped(view)
    if not F.picksTyped() or view.p == nil or view.mode ~= "all" then return end
    local whole, typed = view.p.wholeId, view.typedPick
    if whole and view.unpicked then
        if whole ~= view.selectedId then
            view.typedPick, view.selectedAt = whole, 1
            F.call(view.list, "SetSelection", { whole })
        end
        view.unpicked = false
    elseif typed ~= nil and view.p:indexOfId(typed) == nil then
        view.typedPick = nil
        if view.selectedId == typed then F.call(view.list, "SetSelection", {}) end
    end
end

-- Whether a link shift-clicked anywhere is the box's: never while deals stand picked, which it
-- would let go.
function F.takesLinks(view)
    if not F.visible(view) then return false end
    local picked = view.mode == "deals" and F.call(view.dealList, "Selection") or nil
    return type(picked) ~= "table" or #picked == 0
end

-- An item shift-clicked into the box: its row picked where Deals or Starred on show has one of the
-- very version linked, else that item alone in Browse, picked.
function F.onLink(view, link, name)
    if type(link) ~= "string" then return end
    F.onQuery(view, type(name) == "string" and name or "", link)
    if F.picksTyped() and view.mode ~= "all" then
        local p, list = F.activeList(view)
        local id = F.linkParts(link)
        local variant = F.variantOf(link)
        if type(variant) == "string" then id = variant end
        local row = id ~= nil and p ~= nil and p:indexOfId(id) ~= nil and F.dealRow(p, id) or nil
        if row ~= nil and row.variant == variant then
            F.call(list, "SetSelection", { id })
            F.call(list, "RevealId", id)
            return
        end
        F.setMode(view, "all")
    end
    F.onEnter(view)
end

-- Enter: the only match is picked; on Retail and WoW Forever the top row of a search, but under
-- Deals, whose picks are several, and where a row was picked since the words changed. With no row yet
-- the pick is owed while the prices or the names are still read.
function F.onEnter(view)
    local p, list = F.activeList(view)
    if p == nil then return end
    local n = p:count()
    local state = market.state()
    if n == 0 and p == view.p and (state == "building" or state == "open") then
        view.enterOwed = "top"
        return F.settleEnter(view)
    end
    local top = F.picksTyped() and view.mode ~= "deals" and view.unpicked == true
        and view.query ~= ""
    if n ~= 1 and not (top and n > 1) then return end
    local id = p:idFor(1)
    if id ~= nil then
        view.selectedAt = 1
        F.call(list, "SetSelection", { id })
        if n > 1 then F.call(list, "ScrollTo", 1) end
    end
end

-- The selection's place is kept and checked by its id, so a held key does not search the whole view
-- each time.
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
    elseif nextAt > last then
        local rows = math.max(1, tonumber(F.call(list, "VisibleRows")) or 1)
        F.call(list, "ScrollTo", math.max(1, nextAt - rows + 1))
    end
end

-- The selected row's place among the rows on screen, 0 for the first; nil when it is not on screen.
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

-- Keeps the selected row at its place on screen, else shows the top.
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
    if (view.mode or "all") ~= "all" then return end
    local selection = F.call(announced or view.list, "Selection")
    local id = type(selection) == "table" and selection[1] or nil
    if id ~= view.selectedId then view.addedAt, view.browseKey = nil, nil end
    if view.menuFor ~= nil and view.menuFor ~= id then F.closeMenu(view) end
    view.selectedId = id
    if id ~= nil then view.goneId, view.goneFresh, view.unpicked = nil, false, false end
    if id ~= view.typedPick then view.typedPick = nil end
    if view.refusal ~= nil and view.refusal.id ~= id then view.refusal = nil end
    if view.selectedAt ~= nil and (id == nil or market.idAt(view.p, view.selectedAt) ~= id) then
        view.selectedAt = nil
    end
    local folded = F.bandFolded(view)
    -- Only a pick or a resize may build the market value by day (F.paintByDay).
    view.byDayMayBuild = true
    local ok, err = pcall(F.paintBand, view)
    F.paintPresses(view)
    F.relayout(view)
    view.byDayMayBuild = false
    if not ok then error(err, 0) end
    if folded and not F.bandFolded(view) then F.revealSelected(view) end
    F.armRetraction(view)
end

function F.showAll(view)
    F.leaveLevels(view)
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
    F.call(view.starList, "SetFilter", "")
    F.fillCategories(view)
    F.paint(view)
end

-- ── The categories ──────────────────────────────────────────────────────────
--
-- The client's own auction house tree (UI/MarketCategories.lua). Without one, `observed` is true
-- and the nodes are the classes the Market's rows hold, keyed "c<class>" and "c<class>.<subclass>".
-- `gen` moves with every row set the model swaps in, `version` with every node added, shown or
-- hidden.
F.TREE = { roots = nil, byKey = {}, size = 0, observed = false, gen = 0, version = 0 }
F.MAX_CLASS, F.MAX_SUBCLASS = 20, 31

-- The client's tree is read once, before any price. Categories for which the client lists no
-- subclasses gain the ones the Market holds when a model first opens; after that the tree is fixed.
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

-- A class gains its subclasses once it holds a row. A subclass with the class's own name is the
-- class itself.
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

-- Hides the nodes that hold no row, except those on the path to a mount's pick.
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

-- Nil while the model is not open, so no count is drawn rather than 0.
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

-- The pane's tree list has already applied the client's rule for a press on an open node. A held
-- link cannot combine with a category, so a pick drops it; plain words stay.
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

-- The field reports a node on the open path as itself, so the client's step back to its parent is
-- taken here.
function F.pick(view, key)
    local node = nil
    if key ~= nil and key ~= "all" then node = F.nodeAt(key) end
    if node ~= nil and F.onPath(node, view.node) then node = node.parent end
    F.choose(view, node ~= nil and node.key or nil)
end

function F.onPath(node, picked)
    while picked ~= nil do
        if picked == node then return true end
        picked = picked.parent
    end
    return false
end

-- The visible nodes: the top level, and the children of each node on the picked path. The pane's
-- tree list follows the same rule.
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

-- `keepOpen` leaves the list open after a pick that opens a node or steps back from one.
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

-- Compared with `view.countSum` to tell when the drawn counts are out of date (F.recount).
function F.countSum()
    if market.state() ~= "open" then return nil end
    local sum = 0
    for _, node in ipairs(F.treeRoots()) do
        if node.hidden ~= true then sum = sum + (F.countOf(node) or 0) end
    end
    return sum
end

function F.nodeWord(node)
    if node == nil then return nil end
    if node.parent ~= nil and type(node.parent.name) == "string" then
        return TEXT.categorySub(node.parent.name, node.name)
    end
    return node.name
end

-- While the model is not open, no count is drawn and the observed tree keeps the nodes it last
-- showed.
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
    -- The same sum as F.countSum, from counts already read.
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

-- Built the first time a layout gives it room.
function F.ensurePane(view)
    if view.pane ~= nil then return view.pane or nil end
    -- Sunk like the table beside it. Without materials the kit's flat ground and edge stand.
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

-- The legacy house's filters stand over the categories, as in the client's Browse pane.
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

-- Measured over every node, not only the visible ones, so a pick never changes the width.
-- `view.paneFloor` keeps the All row, the way back, uncut.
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

-- The largest total this mount has seen, the count a build is reading included, so a rebuild or a
-- smaller delivery never narrows the pane.
function F.paneTotal(view)
    local _, reading = market.progress()
    local total = math.max(tonumber(view.paneTotal) or 0, F.countOf(nil) or 0,
        tonumber(reading) or 0)
    view.paneTotal = total
    return total
end

-- ── The filters ─────────────────────────────────────────────────────────────
--
-- The client's own auction house filters (UI.MarketFilterSet). A level of 0 is no bound; `rarity`
-- is the least quality, -1 for All (legacy house); `qualities` is a bit mask over qualities 0 to 8
-- (modern house). A quality the client's menu does not offer keeps its bit, so its rows still pass,
-- as at the client's house.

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

-- Nil means no filter control is drawn.
function F.filterSet()
    local resolve = UI.MarketFilterSet
    if type(resolve) ~= "function" then return nil end
    local ok, set = pcall(resolve)
    if not ok or type(set) ~= "table" then return nil end
    if set.house ~= "legacy" and set.house ~= "modern" then return nil end
    return set
end

-- Read again at each show and each open of the menu, because the client's filter table may exist
-- only once its auction house has loaded.
function F.refreshFilterSet(view)
    local set = F.filterSet()
    if set == nil then return end
    if view.fset == nil or view.fset.house ~= set.house then view.blockNeed = nil end
    view.fset = set
end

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

function F.pushFilters(view)
    local p = view.p
    if p ~= nil and type(p.setFilters) == "function" then pcall(p.setFilters, p, view.f) end
    view.selectedAt = nil
    F.syncBlock(view)
    F.paintFilterDot(view)
end

-- The open menu is laid out again because its Clear row comes and goes.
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

-- Before the filters go: a level typed in the pane counts as the keyboard leaves its box, which a press does
-- not bring about.
function F.leaveLevels(view)
    local range = view.block and view.block.range
    F.call(range and range.min, "ClearFocus")
    F.call(range and range.max, "ClearFocus")
end

function F.clearFilters(view)
    F.leaveLevels(view)
    if not F.filtersOn(view) then return end
    F.defaultFilters(view.f)
    F.applyFilters(view)
end

-- What leaves the view empty: nil, "reading", "search", "filters", or the id of the one filter that
-- does.
function F.blame(view)
    local read = market.filterBlame
    if type(read) ~= "function" or view.p == nil then return nil end
    local ok, blame = pcall(read, view.p)
    if ok and type(blame) == "string" then return blame end
    return nil
end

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

-- How many rows still wait for a fact the filters need.
function F.pending(view)
    local read = market.filterReading
    if type(read) ~= "function" then return 0 end
    local ok, n = pcall(read, view and view.p or nil)
    n = ok and tonumber(n) or 0
    if n == nil or n ~= n or n <= 0 then return 0 end
    return math.floor(n)
end

-- ── The toolbar's Filter press and its menu ─────────────────────────────────

-- The dot shows that a filter is set, and a press on it clears them all, as the red X on the
-- client's Filter button does.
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

-- The entries stand in the client's own order.
function F.filterEntries(view)
    local set, f = view.fset, view.f
    local out = {}
    local modern = set.house == "modern"
    out[#out + 1] = { kind = "title", text = modern and TEXT.levelRangeModern or TEXT.levelRange }
    -- The modern client menu corrects an inverted range as it closes; the legacy boxes keep it as
    -- typed.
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
        -- Without quality colours, as the client's own Rarity radio.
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

-- The client's groups in its order. The qualities stand before `groups[rarity.index]`, else last.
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

function F.groupTitle(group)
    if type(group.title) ~= "function" then return nil end
    local ok, title = pcall(group.title)
    if ok and type(title) == "string" and title ~= "" then return title end
    return nil
end

-- ── The legacy house's filters over the pane ────────────────────────────────
--
-- In the order of the client's Browse pane.

-- The width of the client's own Rarity field.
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
    -- The list is filled at its first open; until then `emptyText` names the pick.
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
    block.reset = UI.Button(block, { kind = "secondary", fit = true, height = F.control(),
        onClick = function() F.showAll(view) end })
    if block.reset then block.reset:SetWords(TEXT.reset) end
    F.syncBlock(view)
    return block
end

-- Two captions over their controls, then the check row and the Reset row.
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

-- Reset can be pressed only while something is set, as in the client's Browse pane.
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

-- Plain words without quality colours, as the client's own radio draws them.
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

function F.rarityWord(view)
    local q = view.f.rarity
    if q == -1 then return TEXT.filterAll() end
    return TEXT.quality(q) or TEXT.filterAll()
end

-- ── The row menu ────────────────────────────────────────────────────────────

function F.onContext(view, id)
    if id == nil or market.state() ~= "open" then return end
    local entries = F.menuEntries(view, id)
    if #entries == 0 then return end
    local menu = F.ensureMenu(view)
    if menu == nil then return end
    view.menuFor = id
    F.call(menu, "Open", entries, nil)
end

-- `false` records that the kit has no menu.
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
-- carries some; Show in Farm routes where a farm gives it (WoW Forever, BBB:FarmsLeadTo). A
-- caption naming a list is a string, which the menu writes through the sanitized setter; the
-- others are resolvers.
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
        view.menuFarms = { onPress = function() F.menuPress(view, "farms") end, text = TEXT.showFarms }
    end
    for k = #entries, 1, -1 do entries[k] = nil end
    local held = F.listsHolding(id, select(2, F.versionFor(view, id)))
    local target, fills = F.targetList(), F.ask("ShoppingTargetListName", true)
    local onTarget = held ~= nil and fills ~= nil and held.names[fills] == true
    if not onTarget and view.mode ~= "deals" then
        view.menuAdd.text = F.needsVariant(view, id) and TEXT.chooseVariant
            or target ~= nil and TEXT.menuAddTo(target) or TEXT.add
        entries[#entries + 1] = view.menuAdd
    end
    if held ~= nil and F.canGo("shopping") then entries[#entries + 1] = view.menuShop end
    if F.carried(F.itemId(id), select(3, F.versionFor(view, id))) and F.canGo("auctioning") then
        entries[#entries + 1] = view.menuGo
    end
    if type(BBB.FarmsLeadTo) == "function" and BBB:FarmsLeadTo(id) then
        entries[#entries + 1] = view.menuFarms
    end
    local variant = F.versionFor(view, id)
    if view.chips ~= nil and F.starOffered(F.itemId(id), variant) then
        view.menuStar = view.menuStar or { onPress = function() F.menuPress(view, "star") end }
        view.menuStar.text = F.isStarred(id, variant) and TEXT.unstar or TEXT.star
        entries[#entries + 1] = view.menuStar
        view.menuAlert = view.menuAlert or { onPress = function() F.menuPress(view, "alert") end,
            text = TEXT.setAlert }
        entries[#entries + 1] = view.menuAlert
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
        local variant = F.versionFor(view, id)
        local ok, why = F.setStar(id, not F.isStarred(id, variant), variant)
        view.refusal = not ok and type(why) == "string" and { id = id, text = why, code = "star" } or nil
        F.onAlerts(view)
    elseif what == "alert" then
        F.openPage(view, id)
        F.call(view.itemPage, "FocusAlert")
    elseif what == "shopping" then
        F.showInShopping(F.listsHolding(id, select(2, F.versionFor(view, id))))
    elseif what == "farms" then
        BBB:FarmsShowItem(id)
    else
        F.showInAuctioning(view, id)
    end
end

-- ── States ──────────────────────────────────────────────────────────────────

-- `filters`: the client's filters are what leaves nothing, so the words name them and the button
-- clears only them. Else the words are about the search, and the button clears everything.
function F.noMatchModel(view, filters)
    local model = {
        titleResolver = TEXT.noMatchTitle,
        becauseResolver = function()
            local pending = F.namesMatching(view)
            if pending > 0 then return TEXT.noMatchLoading(pending) end
            if filters then return TEXT.noMatchFilters(view.categoryWord, F.blameWord(view)) end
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

function F.noMatchFor(view, blame)
    if blame == nil then blame = F.blame(view) end
    if blame ~= nil and blame ~= "search" and blame ~= "reading" then return view.noMatchFilters end
    return view.noMatch
end

-- Names still loading matter only under a text search or the name order.
function F.namesWaiting(view)
    local byName = F.call(view.list, "SortKey") == "item"
    if view.query == "" and not byName then return 0 end
    local pending = market.namesPending()
    return type(pending) == "number" and pending or 0
end

-- Only a text search can hide a row whose name is still loading; the name order only moves it.
function F.namesMatching(view)
    if view.query == "" then return 0 end
    return F.namesWaiting(view)
end

F.OFF = { titleResolver = TEXT.offTitle, becauseResolver = TEXT.off }
F.NO_POOL = { titleResolver = TEXT.noPoolTitle, becauseResolver = TEXT.noPool }
F.IDENTITY = { titleResolver = TEXT.closedTitle, becauseResolver = TEXT.identity }
-- A Classic player signed out of the desktop app: neither it nor a scan of theirs brings a price.
F.SHUT = { titleResolver = TEXT.closedTitle }

-- Prices the desktop app writes can still arrive in this session while a live slot is free;
-- otherwise they need a /reload. A Classic realm the app does not know yet first needs a /reload or
-- logout.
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

-- The same states where FirstOpen.lua loaded: a Reload button stands beside them, so the words name
-- the button instead of the command.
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

-- The client reloads only on a hardware event, so `RequestSync` runs straight from the click.
-- PLAYER_REGEN_DISABLED fires before `InCombatLockdown` answers true, so the event sets `fighting`
-- itself.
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

-- Over the table, and over the list that stands in its place (Deals or Starred).
function F.repaintPresses(view)
    local _, shown = F.activeList(view)
    for _, list in ipairs({ view.list, shown ~= view.list and shown or nil }) do
        local ok, variant, held = pcall(list.HostState, list)
        if ok and held ~= nil and (held == view.appPress or held == view.appScanPress) then
            F.appPressModel(view, held == view.appScanPress)
            F.call(list, "SetState", variant, held)
        end
    end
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

-- No source is open; this says why and what would open one.
function F.closedModel(view)
    -- Why nothing prices the realm (CraftQueue.lua): `identity` where no reading names it, so that no
    -- source of any kind can open.
    local cause = F.ask("CraftNoFiguresCause")
    if cause == "identity" then return "empty", F.IDENTITY end
    local sweep = F.answers("HasSweepLane")
    local scanModel = view.scanModel
    if not F.answers("CanReceivePriceDelivery") then
        if sweep then return "empty", scanModel end
        return "unsupported", F.NO_POOL
    end
    if not F.answers("IsStandalone") then
        if cause == "shut" then return "empty", F.SHUT end
        -- On WoW Forever an app that is not signed in delivers nothing.
        if cause == "scan" and sweep and not F.answers("MarketCollectionConsented") then return "empty", scanModel end
        if BBB.FIRST_OPEN == true then return "empty", F.appPressModel(view, sweep) end
        return "empty", sweep and F.APP_SCAN or F.APP
    end
    if sweep then return "empty", scanModel end
    -- No scan can run here, so only a delivery could price this realm.
    return "empty", F.APP
end

-- The first build's working state belongs to the model.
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
        local rows = market.counts(view.p)
        if rows > 0 and F.filtering(view) then
            local blame = F.blame(view)
            -- Rows still being read may yet be shown, so the model's working state stands.
            if blame == "reading" then return end
            variant, model = "empty", F.noMatchFor(view, blame)
        end
    end
    local ok, heldVariant, heldModel = pcall(view.list.HostState, view.list)
    if ok and heldVariant == variant and heldModel == model and not F.saidAnew(view, model) then
        return
    end
    -- Over an open model, only the model sets and clears the working state.
    if ok and heldVariant == "working" and state == "open" then return end
    F.call(view.list, "SetState", variant, model)
end

function F.filtering(view)
    return view.query ~= "" or view.linkId ~= false or view.nodeKey ~= false
        or F.filtersOn(view)
end

-- Whether an unchanged state is set again all the same: a no-match one's words follow the search and
-- the category, the Reload press follows the fight.
function F.saidAnew(view, model)
    return model ~= nil and (model == view.noMatch or model == view.noMatchFilters
        or model == view.appPress or model == view.appScanPress)
end

-- ── The toolbar's stamp ─────────────────────────────────────────────────────

-- The stamp's texts, longest first, for a row too short for the whole. An age is added only where
-- all rows share it and show none themselves; it is never given up. During a rebuild the count
-- stands alone.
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
        if view.dp.phase == "open" and view.dp:count() > 0 then
            forms[1] = TEXT.dealsCount(view.dp:count(), view.dp.stale)
            if view.dp.stale > 0 then forms[2] = TEXT.dealsCount(view.dp:count()) end
        end
        return forms
    end
    if view.mode == "starred" and view.sp ~= nil then
        if #view.sp.rows > 0 then forms[1] = TEXT.meta(#view.sp.rows, view.sp:count()) end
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
    -- F.searchWidth makes room for the form before the last: the count with the age.
    view.metaAged = phrase ~= nil
    local both = phrase and TEXT.join(count, phrase) or count
    local pending = F.namesWaiting(view)
    if pending > 0 then forms[#forms + 1] = TEXT.join(both, TEXT.names(pending)) end
    forms[#forms + 1] = both
    if phrase then forms[#forms + 1] = phrase end
    return forms
end

-- Draws the longest form that fits `room` and answers its width.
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

-- During a rebuild only the heading shows, because the counts describe the model being replaced.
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

function F.stampLeave(owner)
    local tip = _G.GameTooltip
    if type(tip) ~= "table" or type(tip.Hide) ~= "function" then return end
    if type(tip.GetOwner) == "function" then
        local ok, current = pcall(tip.GetOwner, tip)
        -- An owner the client keeps secret is not ours, so the tooltip stays.
        if ok and current ~= nil then
            current = BBB.PlainValue(current)
            if current == nil or current ~= owner then return end
        end
    end
    if type(tip.FadeOut) == "function" and pcall(tip.FadeOut, tip) then return end
    pcall(tip.Hide, tip)
end

function F.tipLine(tip, text, role, indent, figure)
    if type(text) ~= "string" or text == "" then return end
    if type(UI.TooltipLine) == "function" then
        UI.TooltipLine(tip, role, text, figure, indent)
        return
    end
    pcall(tip.AddLine, tip, indent and ("  " .. text) or text)
end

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
            -- No clock dates these rows, so the age is the delivery's own ("delivered 3 h ago"). It
            -- names its source and heads the line.
            local fetched = F.agePhrase(stamp, false)
            F.tipSource(tip, fetched and UI.OpenOnCapital(fetched) or TEXT.sourceDelivered(),
                deliveredRows, nil)
        else
            -- The prices of BootyBayBroker Data read as a continuous delivery, so they are named
            -- here.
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
        -- Another player's name from an addon message, so it goes through `BBB.SafeEcho`.
        local from = type(stamp.peerFrom) == "string" and BBB.SafeEcho(stamp.peerFrom, 48) or ""
        if from ~= "" then F.tipSource(tip, TEXT.sourcePeer(from), peer.rows, F.sourceAge(peer)) end
    end
    if view.root.token then view.root.token:Tip(tip) end
    if (unpriced or 0) > 0 then F.tipLine(tip, TEXT.unpriced(unpriced), "note") end
    local pending = F.pending(view)
    if pending > 0 then F.tipLine(tip, TEXT.filterPending(pending), "note") end
end

-- The newest row's age, or the newest and the oldest where they differ.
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

-- Worded as a delivery so the phrase names no source; the line above already does. `bare` drops the
-- verb.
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

-- Everything but the rows, which the model binds.
function F.paint(view)
    if not F.visible(view) then
        view.dirty = true
        return false
    end
    view.dirty = false
    local state = market.state()
    -- A released model reads "idle" until its rebuild starts; the open layout stays meanwhile.
    view.noSource = state == "closed" or state == "off" or state == "error"
    if view.categoriesOwed then
        view.categoriesOwed = false
        F.fillCategories(view)
    end
    F.applyColumns(view, (F.size(view)))
    F.paintState(view)
    if view.mode == "deals" then F.paintDealState(view) end
    if view.mode == "starred" then F.paintStarred(view) end
    F.paintMeta(view)
    F.paintReset(view)
    view.byDayHeld = F.askByDay(view)
    F.paintBand(view)
    F.paintPresses(view)
    local token = view.root.token
    if token then
        if state == "open" and view.mode == "all" and not view.page and market.counts(view.p) > 0 then
            token:Open()
        else
            token:Close()
        end
    end
    if view.page ~= nil then F.call(view.itemPage, "Refresh") end
    pcall(F.layout, view)
    F.armRetraction(view)
    return true
end

function F.refresh(view)
    if not F.visible(view) then
        view.dirty = true
        return false
    end
    pcall(market.validate)
    F.call(view.list, "Refresh")
    F.starsMoved(view)
    F.agesAnew(view)
    return F.paint(view)
end

-- The rows of Deals and Starred say their ages themselves.
function F.agesAnew(view)
    local p, list = F.activeList(view)
    if p == nil or list == view.list then return end
    p.cache:InvalidateAll()
    F.call(list, "Refresh")
end

-- Repaints when the earliest open price window ends. Armed even with no rows, because an open
-- market still claims an open source.
function F.armRetraction(view)
    local drawn = market.state() == "open"
    if drawn and type(UI.ArmPriceRetraction) == "function" then
        pcall(UI.ArmPriceRetraction, view.root, view.retract, true)
    elseif type(UI.StandDownPriceRetraction) == "function" then
        pcall(UI.StandDownPriceRetraction, view.root)
    end
end

-- The item that vanished may be back after the next swap: pick it again, else let it go.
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

-- After these the category counts and the vanished item are read again.
F.RESET_REASONS = { swap = true, closed = true, released = true, error = true }

F.onModel = function(reason, provider, id)
    -- Tells a released model, which also reads "idle", from one never built.
    if reason == "swap" then F.swapped = true end
    if F.RESET_REASONS[reason] then F.TREE.gen = F.TREE.gen + 1 end
    for _, view in ipairs(views) do
        if reason == "gone" then
            if provider == view.p and (view.mode or "all") == "all" then
                if view.menuFor == id then F.closeMenu(view) end
                view.goneId, view.goneFresh, view.selectedId = id, true, nil
                view.selectedAt, view.refusal = nil, nil
                if F.visible(view) then F.paint(view) else view.dirty = true end
            end
        elseif reason == "names" then
            F.onNames(view)
        elseif reason == "facts" then
            -- Only the state, the stamp and the layout, because a full paint may still be running.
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
            -- A first build after the closed state brings the open layout back.
            if view.noSource and market.state() == "building" then
                if F.visible(view) then F.paint(view) else view.dirty = true end
            elseif F.visible(view) and F.call(view.list, "StateVariant") == "working" then
                local state = view.list.stateView
                if type(state) == "table" then
                    F.call(state.because, "Refresh")
                    if market.state() == "open" then F.call(state.title, "Refresh") end
                end
            end
        else
            if reason == "refresh" then
                -- An empty build has already swapped by now, so nothing is being re-read.
                local done, total = market.progress()
                if type(done) == "number" and type(total) == "number" and done < total then
                    view.rebuilding = true
                end
            elseif F.RESET_REASONS[reason] then
                view.rebuilding, view.categoriesOwed, view.selectedAt = false, true, nil
                if reason == "swap" then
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
            if reason ~= "tick" then F.starsMoved(view) end
            if F.visible(view) then F.paint(view) else view.dirty = true end
            if reason == "tick" and F.visible(view) then F.agesAnew(view) end
            if reason == "swap" then
                F.settleEnter(view)
                if F.visible(view) then F.pickTyped(view) end
            end
        end
    end
end

-- At most once a beat, because a count that changes every frame cannot be read; at once for the
-- last name.
function F.onNames(view)
    -- The search is matched again after this call but within the same frame, so the owed Enter
    -- waits for the next one.
    if view.enterOwed then
        view.enterFn = view.enterFn or function() F.settleEnter(view) end
        if not BBB.ClientAfter(0, view.enterFn) then F.settleEnter(view) end
    end
    if view.unpicked and F.visible(view) then F.pickTyped(view) end
    -- Starred stands in the order of its names once the last of them is known.
    if view.mode == "starred" and view.sp ~= nil and view.sp.old and F.visible(view)
        and (tonumber((market.namesPending())) or 0) <= 0 then
        F.paintStarred(view)
    end
    F.recount(view)
    if not F.visible(view) or view.metaFn == nil then return end
    -- Under the client's filters, a fact just read can change the count.
    if view.query == "" and F.call(view.list, "SortKey") ~= "item" and not F.filtersOn(view) then
        return
    end
    local pending = market.namesPending()
    if type(pending) == "number" and pending <= 0 then
        F.paintNames(view)
        return
    end
    -- The shown rows changed, so draw now; that happens at most once a beat.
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

-- A new name can change what leaves the view empty, from the search to a filter.
function F.paintNames(view)
    F.paintMeta(view)
    if F.filtersOn(view) then F.paintState(view) end
    pcall(F.layout, view)
end

-- A name that lands can give an item its class, which changes a category's count without a swap.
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
-- the model fills; Starred, where the alerts are offered, every item the player starred, listed
-- now or not, with the price he set. It shares the Category field's row where that stands, else takes a row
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
TEXT.colPercentHint = function()
    return label("MARKET_COL_PROFIT_PERCENT_HINT", "The profit as a percentage of the min buyout.")
end
TEXT.colProfitHint = function()
    return label("MARKET_COL_PROFIT_HINT", "What one brings, less its min buyout.")
end
TEXT.flip = function() return label("MARKET_DEAL_FLIP", "Flip") end
TEXT.vendor = function() return label("MARKET_DEAL_VENDOR", "Vendor") end
TEXT.disenchant = function() return label("MARKET_DEAL_DISENCHANT", "Disenchant") end
TEXT.flipHint = function()
    return label("MARKET_DEAL_FLIP_HINT", "Market value after the house's cut, less the min buyout.")
end
TEXT.vendorHint = function()
    return label("MARKET_DEAL_VENDOR_HINT", "What a merchant pays, less the min buyout.")
end
TEXT.disenchantHint = function()
    return label("MARKET_DEAL_DISENCHANT_HINT",
        "What its materials bring on average after the house's cut, less the min buyout.")
end
TEXT.materials = function() return label("MARKET_DEAL_MATERIALS", "Materials") end
-- What a flip is judged against, by its name: the delivered market value, or the level of the player's own
-- scan, which no other page shows.
TEXT.marketValue = function() return label("SHOP_MARKET_VALUE", "Market value") end
TEXT.usualPrice = function() return label("MARKET_DEAL_USUAL", "Usual price") end
TEXT.worth = function(row) return (row.marketFromScan or row.retailKey) and TEXT.usualPrice or TEXT.marketValue end
TEXT.flipScanHint = function()
    return label("MARKET_DEAL_FLIP_SCAN_HINT", "Usual price after the house's cut, less the min buyout.")
end
-- Each kind of deal's word, and what the word means on the row's hover.
TEXT.dealKinds = {
    flip = { TEXT.flip, TEXT.flipHint }, vendor = { TEXT.vendor, TEXT.vendorHint },
    disenchant = { TEXT.disenchant, TEXT.disenchantHint },
}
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
TEXT.unprovenHouse = function()
    return label("HOUSE_DEAL_UNPROVEN_HINT", "Sell one to a merchant to confirm its vendor price.")
end
-- What a full stack of a cheap good brings, on the row's second line.
function TEXT.byTheStack(money, count)
    return BBB.FormatLabel("MARKET_DEAL_STACK", "up to %s for %d", money, count)
end
-- The empty list's press.
function TEXT.showLess(count)
    if count == 1 then return label("MARKET_DEALS_SHOW_LESS_ONE", "Show 1 that pays less") end
    return BBB.FormatLabel("MARKET_DEALS_SHOW_LESS", "Show %s that pay less", TEXT.count(count))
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
    return label("MARKET_DEALS_STALE", "Deals need listings from the last hour.")
end
TEXT.dealsStaleHouse = function()
    return label("MARKET_DEALS_STALE_HOUSE", "Scan the auction house.")
end
TEXT.scanFaction = function()
    return label("MARKET_DEALS_STALE_FACTION", "Scan your faction's auction house.")
end
-- The scan lane's own sentence while the account's whole-market scan is spent, with the minutes left.
function F.scanMinutes(wait) return math.max(1, math.ceil(wait / 60)) end
TEXT.scanWait = function()
    return BBB.FormatLabel("SCANMSG_REPLICATE_WAIT", "One whole-market scan every 15 min: the next in %d min.",
        F.scanMinutes(tonumber(F.ask("ReplicateThrottleWait")) or 0))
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
-- What a press of Shop these took off the deals list, and the same for a line with less room.
TEXT.shopOld = function(n)
    if n == 1 then
        return label("MARKET_SHOP_OLD_ONE", "Took off 1 old deal that no longer pays.")
    end
    return BBB.FormatLabel("MARKET_SHOP_OLD", "Took off %d old deals that no longer pay.", n)
end
TEXT.shopOldShort = function(n) return BBB.FormatLabel("MARKET_SHOP_OLD_SHORT", "Old deals taken off: %d.", n) end
-- The lists' own words for what a press wrote where Shopping is hidden.
TEXT.onYourList = function(name) return BBB.FormatLabel("CRAFT_FAVOR_ON_LIST", "On your list '%s'.", name) end
TEXT.starredEmptyTitle = function()
    return label("MARKET_STARRED_EMPTY_TITLE", "No starred items")
end
TEXT.starredEmpty = function()
    return label("MARKET_STARRED_EMPTY", "Star an item from its row menu or its page.")
end
TEXT.star = function() return label("MARKET_STAR", "Star") end
TEXT.unstar = function() return label("MARKET_UNSTAR", "Unstar") end
TEXT.setAlert = function() return label("MARKET_SET_ALERT", "Set alert") end
TEXT.colAlertHint = function() return label("MARKET_COL_ALERT_HINT", "The price you asked to hear of.") end
TEXT.alertBelow = function() return label("MARKET_ITEM_ALERT_BELOW", "Alert below") end
TEXT.alertAbove = function() return label("MARKET_ITEM_ALERT_ABOVE", "Alert above") end
TEXT.reached = function(n)
    if n == 1 then return label("MARKET_BADGE_ALERTS_ONE", "1 price alert reached") end
    return BBB.FormatLabel("MARKET_BADGE_ALERTS", "%d price alerts reached", n)
end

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

-- The deals list's columns: every row says what one earns, its min buyout and the return on it, and
-- its kind, its min buyout's source and age and what a stack brings on the subline under the item.
F.DEAL_COLUMNS = {
    { key = "item", titleId = "ITEM", cell = "item", flex = true, minWidth = 104,
        sortable = false },
    { key = "profit", titleKey = "MARKET_COL_PROFIT", titleFallback = "Profit", cell = "money",
        required = true, hint = TEXT.colProfitHint },
    { key = "buyout", titleKey = "MARKET_COL_BUYOUT", titleFallback = "Min buyout",
        cell = "money", required = true },
    { key = "percent", titleKey = "MARKET_COL_PROFIT_PERCENT", titleFallback = "Profit %",
        cell = "num", sample = "9999%", required = true, hint = TEXT.colPercentHint },
}
-- The most a row's return is written as; the order goes by the figure itself.
F.RETURN_MOST = 99999
F.DEAL_FIELDS = { "name" }

function F.chipsOffered()
    return type(market.dealsOffered) == "function" and market.dealsOffered() == true
end

-- The Starred chip and the star entries need all of PriceAlerts.lua's calls.
function F.alertsOn()
    return type(BBB.IsStarred) == "function" and type(BBB.SetStarred) == "function"
        and type(BBB.AlertRows) == "function" and type(BBB.AlertItemKey) == "function"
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
    if UI.MarketToken then root.token = UI.MarketToken(root, market.tokenStamp) end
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
    -- Chained, because the dock and Auctioning hear the same notice.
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

-- Built the first time each is needed.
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

-- Built the first time Deals is chosen.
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
    view.dp = F.dealProvider()
    F.call(deals, "SetSubline", true)
    pcall(deals.SetProvider, deals, view.dp)
    F.shown(deals, false)
    if type(market.standIn) == "function" then market.standIn(deals) end
    if type(view.query) == "string" and view.query ~= "" then
        F.call(deals, "SetFilter", view.query)
    end
    return deals
end

-- The name a row of Deals or Starred draws, which its search reads: its version's, else the item's
-- from the client's own cache.
function F.rowName(id, suffix, retailKey)
    if retailKey then return (BBB.RetailVariantName(retailKey)) end
    local named = (suffix or 0) > 0 and F.ask("ItemVersionName", id, suffix) or nil
    if type(named) == "string" and named ~= "" then return named end
    local ns = _G.C_Item
    local read = type(ns) == "table" and ns.GetItemNameByID or nil
    if type(read) == "function" then
        local ok, name = pcall(read, id)
        name = ok and BBB.PlainValue(name) or nil
        if type(name) == "string" and name ~= "" then return name end
    end
    return ""
end

function F.dealProvider()
    local p = { columns = F.DEAL_COLUMNS, cache = UI.RowCache(F.DEAL_COLUMNS), rows = {},
        index = {}, sortKey = "profit", sortDir = "desc", filter = "", phase = "idle",
        stale = 0, old = false, defaultSort = { key = "profit", dir = "desc" },
        firstSort = { profit = "desc", percent = "desc" }, hoverHeadKeys = { item = true } }
    -- Its search reads the name alone (F.DEAL_FIELDS).
    local function field(i)
        local row = p.rows[i]
        return row and F.rowName(row.itemId, row.suffix, row.retailKey)
    end
    function p:count() return #self.index end
    function p:idFor(i)
        local row = self.rows[self.index[i]]
        return row and (row.retailKey or row.itemId) or nil
    end
    function p:indexOfId(id)
        for k = 1, #self.index do
            local row = self.rows[self.index[k]]
            if row ~= nil and (row.retailKey or row.itemId) == id then return k end
        end
        return nil
    end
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

-- Reused for every phrase, in the shape `PriceAgeText` reads.
F.DEAL_AGE = {}

-- One of the row's figures in the player's words: its min buyout, which dates the row, "market"
-- its market value, "row" the delivered row its auction count was read in. `bare` drops the verb.
function F.dealPhrase(row, figure, bare)
    local q = F.DEAL_AGE
    q.source, q.asOf, q.fromScan = row.ownSource, row.ownAsOf, row.ownFromScan == true
    q.fetchedAt, q.marketSource, q.marketAsOf = row.fetchedAt, row.marketSource, row.marketAsOf
    q.rowSource, q.rowAsOf, q.rowFromScan = row.rowSource, row.rowAsOf, row.rowFromScan == true
    q.fromPeer, q.peerFrom = false, nil
    local which = figure
    -- The level of the player's own scan is worded as its min buyouts are; "value" is the delivered
    -- market value beside it.
    if figure == "market" and row.marketFromScan then
        which, q.source, q.asOf, q.fromScan = nil, row.marketSource, row.marketAsOf, true
    elseif figure == "value" then
        which, q.marketSource, q.marketAsOf = "market", row.valueSource, row.valueAsOf
    end
    local ok, text = pcall(BBB.PriceAgeText, BBB, q, which, true, bare ~= false)
    if ok and type(text) == "string" and text ~= "" then return text end
    return nil
end

function F.dealSubline(row)
    local text = TEXT.dealKinds[row.kind][1]()
    local phrase = F.dealPhrase(row)
    if phrase then text = TEXT.join(text, phrase) end
    local worth = row.stack > 1 and F.ask("FormatChatMoney", row.profit * row.stack) or nil
    if type(worth) == "string" then text = TEXT.join(text, TEXT.byTheStack(worth, row.stack)) end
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
    local model = p.rows[p.index[i]]
    if model ~= nil and type(row.cells) == "table" then F.drawDeal(row, model) end
end

-- A deal's row, this list's or the auction house tab's (UI/HouseFeeds.lua); `word` stands in the
-- place of its second line there, and `fold` is F.bindItem's.
function F.drawDeal(row, model, word, fold)
    local cells = row.cells
    local below = F.bindItem(cells.item, model, fold, row.subline ~= nil)
    F.bindMoney(cells.profit, model.profit)
    F.bindMoney(cells.buyout, model.buyout)
    F.call(cells.percent, "SetUntrusted", F.dealPercent(model))
    local sub = row.subline
    if sub ~= nil and type(sub.SetUntrusted) == "function" then
        local said = word or F.dealSubline(model)
        sub:SetUntrusted(below and TEXT.join(below, said) or said)
    end
end

function F.dealPercent(model)
    return TEXT.percentOf(math.min(F.RETURN_MOST, math.floor(model.ratio * 100 + 0.5)))
end

-- The row's item, or the version of it the row names, in full with the version's words never cut. With
-- `fold` those words are left out, for a list that says them elsewhere, and answered.
function F.bindItem(cell, model, fold, canFold)
    if type(cell) ~= "table" or type(cell.SetItem) ~= "function" then return nil end
    local id, suffix, quality = model.itemId, model.suffix, model.quality or market.qualityOf(model.itemId)
    if model.retailKey and type(cell.BindItem) == "function" then
        local name, tail, compact = BBB.RetailVariantName(model.retailKey)
        if name and tail then
            local below = nil
            if fold then
                name, below, tail = name:sub(1, #name - #tail), compact, nil
            end
            cell:BindItem(id, name, quality, model.link, tail)
            if tail and compact and (model.kind or model.place) and type(cell._cellWidth) == "number"
                and F.nameWidth(cell, 0) > cell._cellWidth then
                local head, brief = name:sub(1, #name - #tail), BBB.JoinSeparator() .. compact
                cell:BindItem(id, head .. brief, quality, model.link, brief)
                if canFold and F.nameWidth(cell, 0) > cell._cellWidth then
                    cell:BindItem(id, head, quality, model.link)
                    below = compact
                end
            end
            return below
        end
    end
    if (suffix or 0) > 0 and type(cell.BindItem) == "function" and type(BBB.ItemVersionName) == "function" then
        local ok, name, _, tail = pcall(BBB.ItemVersionName, BBB, id, suffix)
        if ok and type(name) == "string" then
            local below = nil
            if fold and tail ~= nil then
                name, below, tail = name:sub(1, #name - #tail), tail:match("^%s*(.-)$"), nil
            end
            cell:BindItem(id, name, quality, F.ask("ItemVersionString", id, suffix), tail)
            return below
        end
    end
    cell:SetItem(id, quality)
    return nil
end

function F.dealRow(p, id)
    for _, row in ipairs(p.rows) do
        if (row.retailKey or row.itemId) == id then return row end
    end
    return nil
end

function F.dealHover(p, id, write)
    local row = F.dealRow(p, id)
    if row ~= nil and type(write) == "table" then F.hoverDeal(row, write) end
end

-- `house`: on the auction house's own tab, where no Shop these stands.
function F.hoverDeal(row, write, house)
    if row.retailKey then write:Text((BBB.RetailVariantName(row.retailKey))) end
    local buyout = F.money(row.buyout)
    if buyout then
        write:Pair(label("SHOP_LOWEST_BUYOUT", "Min buyout"), buyout)
        write:Age(F.dealPhrase(row, nil, false))
    end
    for _, figure in ipairs(row.kind == "flip" and { "market", "value" } or {}) do
        local worth = F.money(row[figure])
        if worth then
            write:Pair((figure == "market" and TEXT.worth(row) or TEXT.marketValue)(), worth)
            write:Age(F.dealPhrase(row, figure, false))
        end
    end
    local made = row.kind == "disenchant" and F.money(row.sells) or nil
    if made then
        write:Pair(TEXT.materials(), made)
        write:Age(F.ask("AgeSinceText", row.madeAt))
    end
    if type(row.auctions) == "number" then
        local count = tostring(row.auctions)
        if type(BBB.GroupDigits) == "function" then count = BBB.GroupDigits(count) end
        write:Pair(label("MARKET_COL_AUCTIONS", "Auctions"), count)
        write:Age(F.dealPhrase(row, "row", false))
    end
    write:Text((row.marketFromScan or row.retailKey) and TEXT.flipScanHint() or TEXT.dealKinds[row.kind][2]())
    if row.unconfirmed then write:Text(TEXT.oneCheapHint()) end
    if row.kind == "vendor" and not row.proven then
        write:Text(house and TEXT.unprovenHouse() or TEXT.unprovenHint())
    end
end

-- How many of the good sell in a day by the delivered estimate, in the tooltip's own words, or nil.
function F.dealSold(row)
    local q = market.detailQuote(row.itemId, F.DEAL_SOLD, row.variant)
    return q ~= nil and (F.trendWords(q)) or nil
end
F.DEAL_SOLD = {}

function F.fillDeals(view)
    local p, list = view.dp, view.dealList
    if p == nil or list == nil or type(market.dealsRead) ~= "function" then return end
    local rows, state, stale, _, _, loading, old, reading, less, held = market.dealsRead()
    local copy = {}
    for k = 1, #(rows or {}) do copy[k] = rows[k] end
    local rule = BBB.MarketDeals
    if rule ~= nil then rule.sort(copy, p.sortKey, p.sortDir) end
    p.rows, p.phase, p.stale = copy, state, tonumber(stale) or 0
    p.old, p.loading = p.stale > 0 or old == true, loading == true or reading == true
    p.less, p.held = tonumber(less) or 0, held == true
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

--- Whether the player looks at Deals where the prices are too old for one, so that a scan held
--- back for their rest goes out at once (ScanRest.lua).
function UI.MarketWantsScan()
    local view = views[1]
    local p = view and view.dp
    return p ~= nil and p.phase == "open" and #p.rows == 0 and p.old == true
        and BBB.PlainValue(F.call(view.dealList, "IsVisible")) == true
end

-- Whether a scan of the open house brings the list nothing: a goblin house's prices, and those of a
-- house the addon cannot name, never reach it.
function F.scanElsewhere()
    return F.answers("IsNeutralAuctionHouse") or F.answers("IsUnidentifiedAuctionHouse")
end

-- Whether fresher prices reach the list with no press: a scan of ours is being read, or at an
-- open house is out or held back for the player's rest, which this page ends.
function F.scanComes()
    if F.scanElsewhere() then return false end
    local live = F.ask("ReplicateScanState")
    if type(live) == "table" and live.read == true then return true end
    return F.answers("IsAuctionHouseOpen") and (live ~= nil or F.answers("ScanWaitsForRest"))
end

-- Called as often as once a frame during a scan, so it repaints only when the answer changed.
function F.onScan(view)
    if UI.MarketWantsScan() and F.scanComes() ~= view.dealsWait then F.paintDealState(view) end
end

-- The deals list's own state: the model's closed and switched-off states, the pass under
-- way, and with no row the reason none stands: min buyouts older than the
-- floor, or none paying the minimum. Old prices a scan of ours is about to replace are work
-- under way, until the model has taken in what it read, and so are items still being loaded and
-- a scan whose goods are still being read.
function F.paintDealState(view)
    local list, p = view.dealList, view.dp
    if list == nil or p == nil then return end
    local variant, model = F.closedState(view)
    local waited = view.dealsWait
    view.dealsWait = false
    if variant == nil and p.phase ~= "open" then
        variant, model = "working", view.dealsWorking
    elseif variant == nil and #p.rows == 0 then
        if p.old then
            view.dealsWait = F.scanComes() or (waited == true and market.behind())
        end
        if view.dealsWait or p.loading then
            variant, model = "working", view.dealsWorking
        elseif p.old then
            variant, model = "empty", F.staleModel(view)
        else
            variant, model = "empty", F.noneModel(view)
        end
    end
    F.call(list, "SetState", variant, model)
end

-- What stands over a list while there are no prices at all: switched off, none held or a raise;
-- nil while the model stands or is built.
function F.closedState(view)
    local state = market.state()
    if state == "off" then return "empty", F.OFF end
    if state == "closed" then return F.closedModel(view) end
    if state ~= "error" then return nil end
    return "error", type(UI.StateModel) == "function" and UI.StateModel("error", SECTION_ID) or nil
end

-- Nothing pays the minimum: where something pays less, one press lists it until the player leaves
-- the list; the setting stays as it is.
function F.noneModel(view)
    local model, less = view.dealsNone, view.dp.less or 0
    view.lessAction = view.lessAction or {
        captionResolver = function() return TEXT.showLess(view.dp.less or 0) end,
        onClick = function() market.dealsLift(true) end }
    model.action = less > 0 and view.lessAction or nil
    return model
end

-- What an empty list says of a scan at the open house, set on its `model`: `because` and `press` (`step`
-- the words before it) where one mends the list; the house to scan where one here brings it nothing; and
-- while the account's whole-market scan is spent, when the next may go out. Those minutes move with no
-- event: `again` paints them anew, armed by the paint that shows them.
function F.scanNext(model, because, step, press, again)
    local wait = tonumber(F.ask("ReplicateThrottleWait"))
    local elsewhere = F.scanElsewhere()
    model.becauseResolver, model.nextResolver, model.action = because, step, press
    if elsewhere then
        model.nextResolver, model.action = TEXT.scanFaction, nil
    elseif wait ~= nil then
        model.becauseResolver, model.nextResolver, model.action = TEXT.scanWait, nil, nil
        if model.wakes then return end
        local left = wait - (F.scanMinutes(wait) - 1) * 60
        local due = (F.ask("ServerNow") or 0) + left
        model.wakes = BBB.ClientAfter(left + 0.5, function()
            model.wakes = nil
            -- One that runs before its time (a queue drained at once) paints nothing.
            if (F.ask("ServerNow") or 0) >= due then again() end
        end)
    end
end

-- No fresh deal: at an open house whose dock carries the Scan tab its one press goes there, a step of
-- navigation that scans nothing by itself, or what to do instead (F.scanNext); elsewhere, where to scan.
function F.staleModel(view)
    local model = view.dealsStale
    if model == nil then
        model = { titleResolver = TEXT.dealsStaleTitle }
        view.dealsStale = model
        view.scanTabAction = { captionResolver = TEXT.scanTab,
            onClick = function() F.showScanTab() end }
        view.scanAgain = function() if F.visible(view) then F.paintDealState(view) end end
    end
    if F.canGoScan() then
        F.scanNext(model, TEXT.dealsStale, TEXT.dealsStaleHouse, view.scanTabAction, view.scanAgain)
    else
        model.becauseResolver, model.nextResolver, model.action = TEXT.dealsStale, TEXT.closedScanNext, nil
    end
    return model
end

-- The dock shows a Scan tab only on WoW Forever or where the client's replicate scan runs.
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
    view.mode, view.refusal, view.said = id, nil, nil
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
        if id == "starred" then F.starList(view) end
        local _, list = F.activeList(view)
        selection = F.call(list, "Selection")
        view.selectedId = type(selection) == "table" and selection[1] or nil
        -- Words typed under another list pick their item as Browse comes up.
        F.pickTyped(view)
    end
    view.room, view.measured = nil, nil
    F.paint(view)
end

-- Only a new search drops picks it hides. A refresh must keep picks that vanished, so F.shopThese
-- can say what changed.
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

-- A pick in the list that stands in the table's place, Deals or Starred.
function F.onDealSelect(view, list)
    local _, on = F.activeList(view)
    if on == view.list or (list ~= nil and list ~= on) then return end
    local picked = F.call(on, "Selection")
    local id = type(picked) == "table" and picked[#picked] or nil
    if id ~= view.selectedId then view.addedAt, view.browseKey = nil, nil end
    if view.menuFor ~= nil and view.menuFor ~= id then F.closeMenu(view) end
    view.selectedId = id
    if id ~= nil then
        view.goneId, view.goneFresh, view.unpicked, view.said = nil, false, false, nil
    end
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

-- The deals list Shop these fills at this house, as it stands, or nil.
function F.dealsList() return F.ask("ShoppingLocalDealsList") end

-- Whether the player's deals list already holds an unconfirmed vendor deal not yet bought, but for the
-- lines about to leave it (`over`, by key): one that names no market value and buys for less than a merchant
-- pays, which no sale of this character's has proven.
function F.dealsListHoldsUnproven(over)
    local record = F.dealsList()
    for _, line in ipairs(record ~= nil and record.lines or {}) do
        local pays = line.capCopper ~= nil and line.capBasis ~= "market" and line.remaining > 0 and not over[line.key]
            and type(market.vendorData) == "function" and market.vendorData(line.itemId)
        if pays and line.capCopper < pays
            and not (type(market.vendorProven) == "function" and market.vendorProven(line.itemId)) then
            return true
        end
    end
    return false
end

-- What the open lines an earlier press left on the deals list come to now, `rows` the deals picked: the
-- keys of those a fresh listing shows to be none, as a list and a set, and a line for each one still a deal
-- whose max price today is lower. A price the player typed is his, and so is one whose purchase still waits.
function F.oldDeals(rule, rows)
    local picked, held, over, lower = {}, {}, {}, {}
    for _, row in ipairs(rows) do picked[row.retailKey or row.itemId .. ":" .. (row.suffix or 0)] = true end
    for _, line in ipairs((F.dealsList() or {}).lines or {}) do
        if line.remaining > 0 and not picked[line.retailKey or line.itemId .. ":" .. (line.suffix or 0)]
            and F.ask("ShoppingCapFrom", line) == "deal"
            and F.ask("AHBuyRenderState", line.key) ~= "unconfirmed" then
            held[#held + 1] = line
        end
    end
    local now = market.dealsOld(held)
    for k, line in ipairs(held) do
        if now[k] == false then
            over[#over + 1], over[line.key] = line.key, true
        elseif now[k] ~= nil and now[k].maxPrice < line.capCopper then
            local to = rule.lines({ now[k] }, F.ask("ServerNow"))[1]
            to.qty = line.qty
            lower[#lower + 1] = to
        end
    end
    return over, lower
end

-- The picked deals onto the player's deals list (ShoppingLists.lua), each judged again at
-- the press on what holds now and its line's max price the most that still pays the minimum
-- then, and at most one unconfirmed vendor deal on that list until it is bought. What an earlier press
-- left there is judged with them, and leaves where it is no deal any more, or takes today's lower price.
-- All on, Shopping opens on the first of the picks; one left out or no longer a deal stays picked, said on
-- the band, and so is what was written where the player hid Shopping.
function F.shopThese(view)
    local rule, p, list = BBB.MarketDeals, view.dp, view.dealList
    if rule == nil or p == nil or list == nil or view.mode ~= "deals" then return end
    local picked = F.call(list, "Selection")
    if type(picked) ~= "table" or #picked == 0 then return end
    local want, listed = {}, {}
    for _, id in ipairs(picked) do want[id] = true end
    for _, row in ipairs(p.rows) do
        local identity = row.retailKey or row.itemId
        if want[identity] then
            listed[#listed + 1] = row
            want[identity] = nil
        end
    end
    local rows, gone = market.dealsJudge(listed)
    -- A refresh may have removed some picks.
    for _, id in ipairs(picked) do
        if want[id] then gone[#gone + 1] = id end
    end
    if #rows == 0 then
        view.refusal = { id = view.selectedId, text = TEXT.shopGone(), code = "gone" }
        F.paint(view)
        return
    end
    local over, lower = F.oldDeals(rule, rows)
    local held = F.dealsListHoldsUnproven(over)
    local lines, left = rule.lines(rows, F.ask("ServerNow"), held)
    local leftWords = held and TEXT.shopLeftHeld or TEXT.shopLeft
    if #lines == 0 then
        view.refusal = { id = view.selectedId, text = leftWords(), code = "unproven" }
        F.paint(view)
        return
    end
    local picks = #lines
    for _, line in ipairs(lower) do lines[#lines + 1] = line end
    local ok, listId, code, answer = pcall(BBB.ShoppingLocalAddDeals, BBB, lines)
    if not ok or listId == nil then
        view.refusal = { id = view.selectedId, code = code,
            text = type(answer) == "string" and answer or leftWords() }
        F.paint(view)
        return
    end
    local wrote, went = {}, 0
    for k = 1, picks do wrote[k] = { uid = answer[k] } end
    for _, key in ipairs(over) do
        if F.ask("ShoppingRemoveLine", key) == true then went = went + 1 end
    end
    local said = went > 0 and TEXT.shopOld(went) or nil
    -- The last pick is the one the band's words are about.
    local keep, words, why = {}, nil, nil
    for _, id in ipairs(gone) do keep[#keep + 1] = id end
    for _, row in ipairs(left) do keep[#keep + 1] = row.retailKey or row.itemId end
    if #left > 0 then
        words, why = leftWords, "unproven"
    elseif #gone > 0 then
        words, why = TEXT.shopGone, "gone"
    end
    F.call(list, "SetSelection", keep)
    F.ask("ShoppingRefresh")
    if words ~= nil then
        view.refusal = { id = view.selectedId, code = why, text = said and words() .. " " .. said or words() }
        F.paint(view)
        return
    end
    if not F.canGo("shopping") then
        local on = TEXT.onYourList(F.dealsList().name)
        view.said = function() return said and on .. " " .. said or on end
        F.paint(view)
        return
    end
    F.showInShopping({ listId = listId, lines = wrote, said = said or "", short = said and TEXT.shopOldShort(went) })
end

-- ── Starred ─────────────────────────────────────────────────────────────────

-- The Starred list's columns: what the item asks now and the price the player set.
F.STAR_COLUMNS = {
    { key = "item", titleId = "ITEM", cell = "item", flex = true, minWidth = 104 },
    { key = "buyout", titleKey = "MARKET_COL_BUYOUT", titleFallback = "Min buyout",
        cell = "money", required = true },
    { key = "market", titleKey = "MARKET_COL_MARKET", titleFallback = "Market value",
        cell = "money", dropOrder = 1 },
    { key = "alert", titleKey = "MARKET_COL_ALERT", titleFallback = "Alert",
        cell = "money", required = true, hint = TEXT.colAlertHint },
}
F.STAR_SORT = { item = "filed", buyout = "buyout", market = "market", alert = "alert" }

-- Built the first time Starred is chosen, as the Deals list is.
function F.starList(view)
    if view.starBuilt then return view.starList end
    view.starBuilt = true
    local root = view.root
    local list = UI.List(root, {
        selectionMode = "single", stateFill = true, columnsId = "marketStarred", subline = true,
        height = 240, width = 600, follow = false,
        noMatchState = {
            titleResolver = UI.ListNoMatchTitle, becauseResolver = UI.ListNoMatchText,
            nextResolver = UI.ListNoMatchNext,
            action = { captionResolver = UI.ListClearSearchCaption, onClick = function()
                F.call(view.search, "SetQuery", "")
                F.call(view.search, "ClearFocus")
            end },
        },
        emptyState = view.starredNone,
        onSelectionChanged = function(on) F.onDealSelect(view, on) end,
        onContext = function(id) F.onContext(view, id) end,
    })
    view.starList, root.starList = list, list
    if list == nil then return nil end
    view.sp = F.starProvider()
    F.call(list, "SetSubline", true)
    pcall(list.SetProvider, list, view.sp)
    F.shown(list, false)
    if type(market.standIn) == "function" then market.standIn(list) end
    if type(view.query) == "string" and view.query ~= "" then F.call(list, "SetFilter", view.query) end
    return list
end

function F.starProvider()
    -- `old`: a star, a price or a name moved since the rows were read (F.fillStarred).
    local p = { columns = F.STAR_COLUMNS, cache = UI.RowCache(F.STAR_COLUMNS), rows = {}, index = {},
        held = {}, old = true, sortKey = "item", sortDir = "asc", filter = "",
        defaultSort = { key = "item", dir = "asc" }, hoverHeadKeys = { item = true } }
    local function field(i, key) return p.rows[i] and p.rows[i][key] end
    function p:count() return #self.index end
    function p:idFor(i)
        local row = self.rows[self.index[i]]
        return row and (row.retailKey or row.itemId) or nil
    end
    function p:indexOfId(id)
        for k = 1, #self.index do
            if self:idFor(k) == id then return k end
        end
        return nil
    end
    function p:sort(key, dir)
        if F.STAR_SORT[key] == nil then return false end
        self.sortKey, self.sortDir = key, dir == "desc" and "desc" or "asc"
        F.sortStars(self)
        self.cache:InvalidateAll()
        return self:setFilter(self.filter)
    end
    function p:setFilter(text)
        self.filter = type(text) == "string" and text or ""
        return self.cache:FilterIndex(self.index, #self.rows, F.DEAL_FIELDS, self.filter, field)
    end
    function p:bind(row, i) F.bindStar(self, row, i) end
    function p:hoverLines(id, _, write) F.starHover(self, id, write) end
    return p
end

-- One that has reached its alert before every other, whatever the column; a figure nobody holds
-- after those that have one.
function F.sortStars(p)
    local field, desc = F.STAR_SORT[p.sortKey], p.sortDir == "desc"
    table.sort(p.rows, function(a, b)
        if (a.reached ~= nil) ~= (b.reached ~= nil) then return a.reached ~= nil end
        local fa, fb = a[field], b[field]
        if fa ~= fb then
            if fa == nil or fb == nil then return fb == nil end
            if desc then return fa > fb end
            return fa < fb
        end
        return a.place < b.place
    end)
end

-- Every star of this market with the item page's own figures and the price the player set, one
-- nobody lists included; none while there are no prices at all, which the list's state says. The
-- rows stand until something of theirs moves, a name still to come included.
function F.fillStarred(view)
    local p, rows, seen, held = view.sp, {}, {}, {}
    p.old = false
    local stars = F.closedState(view) == nil and F.ask("AlertRows") or nil
    for place, star in ipairs(type(stars) == "table" and stars or {}) do
        local id, variant = star.itemId, star.variant
        local retailKey = type(variant) == "string" and variant or nil
        if not seen[retailKey or id] then
            seen[retailKey or id] = true
            held[star.key] = p.held[star.key] or {}
            local q = market.detailQuote(id, held[star.key], variant)
            if variant ~= nil and q ~= nil and q.variantExact ~= true then q = nil end
            local suffix = variant and F.ask("ItemSuffixOfBonus", variant) or nil
            local name = F.rowName(id, suffix, retailKey)
            p.old = p.old or name == ""
            -- `filed`: an accented name stands under its letter, as in Browse.
            rows[#rows + 1] = { itemId = id, place = place, q = q, name = name,
                filed = UI.SearchFold(name), variant = variant, suffix = suffix, retailKey = retailKey,
                buyout = q and q.buyout, market = q and q.market, below = star.below,
                above = star.above, reached = star.reached,
                alert = star.reached == "above" and star.above or star.below or star.above }
        end
    end
    p.rows, p.held = rows, held
    F.sortStars(p)
    p.cache:InvalidateAll()
    F.call(view.starList, "SetFilter", p.filter)
    F.call(view.starList, "Refresh")
end

-- Starred on screen: its rows, the state that stands where there are none, and where the rows show with
-- no search to hide any the player has now seen what the alerts reached.
function F.paintStarred(view)
    if view.starList == nil then return end
    if view.sp.old then F.fillStarred(view) end
    local variant, model = F.closedState(view)
    local shows = variant == nil and view.page == nil
    if variant == nil and #view.sp.rows == 0 then variant, model = "empty", view.starredNone end
    F.call(view.starList, "SetState", variant, model)
    if shows and view.sp.filter == "" then F.ask("AlertsSeen") end
end

function F.bindStar(p, row, i)
    local model, cells = p.rows[p.index[i]], row.cells
    if model == nil or type(cells) ~= "table" then return end
    F.bindItem(cells.item, model)
    F.bindMoney(cells.buyout, model.buyout)
    F.bindMoney(cells.market, model.market)
    F.bindMoney(cells.alert, model.alert)
    F.call(cells.alert, "SetInk", model.reached ~= nil and "accent" or "text.hi")
    local sub = row.subline
    if sub ~= nil and type(sub.SetUntrusted) == "function" then
        local q, text = model.q, nil
        if q ~= nil and (q.buyout or q.market) then
            local ok, said = pcall(BBB.PriceAgeText, BBB, q, not q.buyout and "market" or nil, true, true)
            text = ok and said or nil
        end
        sub:SetUntrusted(text or "")
    end
end

-- The item's prices as every row's hover says them, then the alerts set.
function F.starHover(p, id, write)
    local row = F.dealRow(p, id)
    if row == nil or type(write) ~= "table" then return end
    if row.retailKey then
        if row.q and row.q.buyout then
            write:Pair(label("SHOP_LOWEST_BUYOUT", "Min buyout"), F.money(row.q.buyout))
            write:Age(BBB:PriceAgeText(row.q, nil, true))
        end
    else
        market.hoverLines(id, write)
    end
    if row.below ~= nil then write:Pair(TEXT.alertBelow(), F.money(row.below)) end
    if row.above ~= nil then write:Pair(TEXT.alertAbove(), F.money(row.above)) end
end

-- Not for an item whose versions have different prices: the held figure would describe none of
-- them.
function F.starOffered(id, variant)
    if not F.alertsOn() then return false end
    if type(variant) == "string" then return F.itemId(variant) == id end
    local rule = BBB.MarketDeals
    if type(rule) == "table" and type(rule.versionsDiffer) == "function" then
        local ok, differ = pcall(rule.versionsDiffer, BBB, id)
        if not ok or differ then return false end
    end
    return true
end

function F.starKey(id, variant)
    if not F.alertsOn() then return nil end
    local retail = type(variant) == "string" and variant or nil
    local ok, key = pcall(BBB.AlertItemKey, BBB, F.itemId(id), retail)
    return ok and key or nil
end

function F.isStarred(id, variant)
    local key = F.starKey(id, variant)
    if key == nil then return false end
    local ok, on = pcall(BBB.IsStarred, BBB, key)
    return ok and on == true
end

function F.setStar(id, on, variant)
    local key = F.starKey(id, variant)
    if key == nil then return false end
    local ok, saved, why = pcall(BBB.SetStarred, BBB, key, on == true)
    return ok and saved == true, why
end

-- What Starred was read from has moved: its next paint reads it again.
function F.starsMoved(view)
    if view.sp ~= nil then view.sp.old = true end
end

function F.onAlerts(view)
    F.starsMoved(view)
    if view.page ~= nil and view.itemPage then F.call(view.itemPage, "Refresh") end
    if F.visible(view) then F.paint(view) else view.dirty = true end
end

-- ── The item page ───────────────────────────────────────────────────────────

function F.pageSeam(view)
    return {
        quote = market.detailQuote, byDay = market.byDay, byDayHeld = market.byDayHeld,
        pastListing = market.pastListing, pickVariant = function(key)
            if view.mode == "all" then view.browseKey = key end
            F.paint(view)
        end,
        counts = F.itemCounts,
        versionIds = market.versionIds, versionMeta = F.versionMeta, bindName = F.bindName,
        blackwater = market.blackwater,
        shareRow = function(...) return F.shareRow(view, ...) end,
        alertsOn = F.alertsOn, starOffered = F.starOffered,
        trend = F.answers("TooltipTrendOffered")
            and { sold = TEXT.sold, change = TEXT.change, words = F.trendWords } or nil,
        shareAges = function(grid, q) F.shareRun(grid, F.PAGE_RUN, q, nil) end,
        hoverByDay = F.hoverByDay, sayEnds = function(...) F.sayEnds(view, ...) end,
        setWords = F.setWords,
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
        if view.itemPage and type(market.standIn) == "function" then market.standIn(view.itemPage) end
    end
    if not view.itemPage then return end
    F.closeMenu(view)
    view.page = id
    local variant, suffix = F.versionFor(view, id)
    local text = view.linked or view.raw
    -- A deal's row names its version by number alone: the game gives the link of it.
    if view.mode ~= "all" and type(variant) == "number" and type(UI.WholeItemLink) == "function" then
        text = UI.WholeItemLink(F.ask("ItemVersionString", id, suffix))
    end
    F.call(view.itemPage, "ShowItem", F.itemId(id), text, variant)
    F.paint(view)
end

function F.closePage(view, quiet)
    if view.page == nil then return end
    view.page = nil
    F.call(view.itemPage, "Close")
    if not quiet then F.paint(view) end
end

function F.placePage(view, top, width, height)
    F.shown(view.list, false)
    F.shown(view.dealList, false)
    F.shown(view.starList, false)
    F.shown(view.band, false)
    if view.pane then F.shown(view.pane, false) end
    if view.block then F.shown(view.block, false) end
    F.call(view.itemPage, "Place", view.root, 0, -top, width, math.max(1, height - top))
end

-- ── The chip row's presses and its place ────────────────────────────────────

function F.paintPresses(view)
    if view.chips == nil then return end
    local open = not view.noSource
    -- The chip group lays itself out on every call, so it is told only of a change.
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
    if shop and view.shopWaits ~= view.dp.held then
        view.shopWaits = view.dp.held
        if view.shopWaits then
            F.call(view.shop, "SetReason", "MARKET_DEALS_READING", "Finding deals")
        else
            F.call(view.shop, "SetReason", nil)
        end
    end
    local paged = view.page ~= nil
    local details = open and type(UI.MarketItemPage) == "table"
        and (paged or view.selectedId ~= nil)
    if details then F.press(view, "details") end
    F.call(view.details, "SetWords", paged and TEXT.back or TEXT.details)
    F.shown(view.details, details)
end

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
    if root.token then root.token:Place(x + chipsW + sm, right, top, ctrl, sm) end
    return chipsW
end

-- ── The registration ────────────────────────────────────────────────────────

-- The alerts that reached their price since the player last opened Starred: the sidebar's number,
-- which To do reads too.
function F.unseenAlerts()
    if not F.badgeHeard and type(BBB.RegisterAlertsChanged) == "function" then
        F.badgeHeard = BBB:RegisterAlertsChanged("BootyBayBrokerMarketBadge", function()
            if type(UI.RefreshSectionBadge) == "function" then UI.RefreshSectionBadge(SECTION_ID) end
        end)
    end
    local n = F.ask("AlertsUnseen")
    return type(n) == "number" and n > 0 and n or nil
end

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
    badge = function()
        local n = F.unseenAlerts()
        if n == nil then return nil end
        return "ok", n
    end,
    badgeText = function()
        local n = F.unseenAlerts()
        return n and TEXT.reached(n) or nil
    end,
}

if type(UI.RegisterSection) == "function" then pcall(UI.RegisterSection, SECTION_ID, entry) end

function F.mount()
    return views[1]
end

--- Whether `words` name one item: its link, or its whole name where this session read it or an
--- earlier one saved it.
function UI.MarketKnows(words)
    return F.linkParts(words) ~= nil or market.knows(words)
end

--- Opens the Market with `query` in its search. Answers "window", or nil when nothing opened.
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
            -- Search the whole market: a category left from earlier would hide an item that has a
            -- price.
            if view.page ~= nil or view.mode ~= "all" then F.setMode(view, "all") end
            F.dropFilters(view)
            -- A link shows its name in the box and finds its item by id.
            local id, name, link = F.linkParts(query)
            F.call(view.search, "SetQuery", id and name or F.plainWords(query), true)
            local reduced = F.call(view.search, "Query")
            view.unpicked = true
            F.onQuery(view, type(reduced) == "string" and reduced or query, id and link or nil)
            -- A sole match is picked once the rows and their names are read.
            view.enterOwed = true
            F.settleEnter(view)
        end
    end
    return "window"
end

--- Open the Market on the player's starred items, whose alerts the sidebar's number counts. Answers
--- whether it is on screen.
function UI.MarketShowStarred()
    if type(UI.ShowSection) ~= "function" or UI.ShowSection(SECTION_ID) ~= true then return false end
    local view = F.mount()
    if view == nil then return false end
    -- The words of an earlier search would hide them.
    F.call(view.search, "SetQuery", "", true)
    F.onQuery(view, "")
    F.setMode(view, "starred")
    return true
end

-- The owed pick is dropped when several items match, but for the player's own Enter ("top"), and when
-- none does with every name known.
function F.settleEnter(view)
    if not view.enterOwed or market.state() ~= "open" or view.p == nil then return end
    local n = view.p:count()
    if n == 1 or n > 1 and view.enterOwed == "top" then
        view.enterOwed = nil
        F.onEnter(view)
        return
    end
    local pending = market.namesPending()
    if n > 1 or (tonumber(pending) or 0) <= 0 then view.enterOwed = nil end
end

-- A level range or rarity left from browsing would hide the item the words name.
function F.dropFilters(view)
    F.leaveLevels(view)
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

-- The visible category rows; `count` is nil while the model is not open.
function F.stateRows(view)
    local out = {}
    for _, node in ipairs(view.rows) do
        out[#out + 1] = { key = node.key, name = node.name, level = node.level or 1,
            count = F.countOf(node), picked = node == view.node,
            open = F.onPath(node, view.node) }
    end
    return out
end

--- What the Market shows, as counts and words, never a price; nil before it is built. `state` is
--- "released" for a model let go after it stood, "idle" for one never built.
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
    }
end

--- Prepares the model as the window opens, and again when a fight ends.
function UI.MarketWarm()
    if type(UI.SectionHidden) == "function" and UI.SectionHidden("market") then return end
    if type(market.warm) == "function" then market.warm() end
end

--- Called as the window closes.
function UI.MarketCool()
    if type(market.cool) == "function" then market.cool() end
end

-- The auction house's Deals tab lists the same rows (UI/HouseFeeds.lua): the model and what draws a
-- row are handed over once, and nothing of either stays on BBB.
do
    local take = BBB._houseFeeds
    BBB._houseFeeds = nil
    if type(take) == "function" then
        take(market, { columns = F.DEAL_COLUMNS, row = F.drawDeal, hover = F.hoverDeal, phrase = F.dealPhrase,
            item = F.bindItem, money = F.bindMoney, percent = F.dealPercent,
            sold = F.dealSold, soldWords = TEXT.sold, worth = TEXT.worth, off = F.OFF, scanComes = F.scanComes, scanNext = F.scanNext,
            working = TEXT.dealsReading, none = TEXT.dealsNone, noneTitle = TEXT.dealsNoneTitle })
    end
end
