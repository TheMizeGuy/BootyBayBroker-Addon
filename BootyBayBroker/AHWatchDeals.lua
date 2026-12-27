-- AHWatchDeals.lua — Watch's Deals mode, WoW Forever only: after the player's Start press,
-- inside the auction house's own window, the Weapons and Armor categories the player ticked
-- are read through the house's own browse at Watch's rate, and an auction a vendor pays at
-- least the player's minimum profit more for opens on the Watch tab, where only their own
-- Buy next press acts on it. Watch's invariants hold here too: it reads and never buys,
-- posts, cancels or relists; a frame paces a message and nothing else; no row it reads is
-- banked, exported, uploaded, shared or drawn, and the visit keeps only a searched one's price and quantity.
-- AHWatch.lua runs the session, its clock, holds and stops; this file is the mode it runs.
-- Its page reader also serves a phrase on Watch's own list ("of the bear"), at the end of the file: the
-- cheapest page the house answers for the words, and its first lead at or under the phrase's max price.
local _, BBB = ...

-- ── Tunables ────────────────────────────────────────────────────────────────

BBB.AHW_DEALS_ENABLED = BBB.AHW_DEALS_ENABLED ~= false
-- A pass over one category: its pages, the leads it keeps and searches, and the searches again of a
-- lead whose answer read no row.
BBB.AHW_DEALS_PAGES = BBB.AHW_DEALS_PAGES or 10
BBB.AHW_DEALS_LEADS = BBB.AHW_DEALS_LEADS or 32
BBB.AHW_DEALS_CONFIRMS = BBB.AHW_DEALS_CONFIRMS or 6
BBB.AHW_DEALS_RETRIES = BBB.AHW_DEALS_RETRIES or 2
-- Seconds before a key whose browse row has not changed is searched again.
BBB.AHW_DEALS_RECHECK = BBB.AHW_DEALS_RECHECK or 600
-- The gear on a page the client has not loaded is asked for as the page is judged: so many a turn, and
-- so many with no answer yet.
BBB.AHW_DEALS_ASKS = BBB.AHW_DEALS_ASKS or 40
BBB.AHW_DEALS_ASKS_OUT = BBB.AHW_DEALS_ASKS_OUT or 200
-- An ask with no answer after these seconds makes room for another.
BBB.AHW_DEALS_ASK_WAIT = BBB.AHW_DEALS_ASK_WAIT or 10
-- Copper.
BBB.AHW_DEALS_MIN_PROFIT_DEFAULT = BBB.AHW_DEALS_MIN_PROFIT_DEFAULT or 1000
BBB.AHW_DEALS_MIN_PROFIT_MAX = BBB.AHW_DEALS_MIN_PROFIT_MAX or 10000000

local label = BBB.LocaleLabel

local BROWSE_UPDATED = "AUCTION_HOUSE_BROWSE_RESULTS_UPDATED"
local BROWSE_ADDED = "AUCTION_HOUSE_BROWSE_RESULTS_ADDED"
local BROWSE_FAILURE = "AUCTION_HOUSE_BROWSE_FAILURE"
local BROWSE_EVENTS = { BROWSE_UPDATED, BROWSE_ADDED, BROWSE_FAILURE }

-- `class` is the documented value, for a client whose `Enum` does not name it.
local CATEGORIES = {
    { id = "weapons", enum = "Weapon", class = 2 },
    { id = "armor", enum = "Armor", class = 4 },
}

-- The house's own default: every quality on.
local QUALITIES = {
    { "PoorQuality", 6 }, { "CommonQuality", 7 }, { "UncommonQuality", 8 },
    { "RareQuality", 9 }, { "EpicQuality", 10 }, { "LegendaryQuality", 11 },
    { "ArtifactQuality", 12 },
}

local MODE = {}

-- Nothing here is saved.
local D = {
    shared = nil,        -- AHWatch.lua's engine, handed over at a Start
    frame = nil,         -- the browse events' frame, listening only while Deals runs
    seq = 0,             -- deal lines opened this session
    generation = 0,      -- moves whenever a deal line opens, changes or closes
    lines = {},          -- [key] = a deal line whose hit stands or whose purchase is unsettled
    current = nil,       -- the key of the line the Watch tab shows
    visit = nil,         -- the visit's memory (newVisit)
}

-- The visit's memory: auctions judged short (by auction id), each key's browse row at
-- its last search, the items whose data was asked and when, for those with no answer yet, and every
-- deal opened (by its key). It ends only with the visit, never with a deal's line.
local function newVisit()
    return { listings = {}, keys = {}, asked = {}, waiting = {}, opened = {}, phrases = {} }
end
D.visit = newVisit()

-- ── Small helpers ───────────────────────────────────────────────────────────

local function callable(value)
    return type(value) == "function"
end

local function ask(self, name, a, b, c)
    local fn = self[name]
    if not callable(fn) then return nil end
    local ok, value, second, third = pcall(fn, self, a, b, c)
    if not ok then return nil end
    return value, second, third
end

local function number(value, fallback)
    return tonumber(value) or fallback
end

-- Read through `BBB.PlainValue`, because the client may answer a secret.
local function whole(value, low, high)
    value = BBB.PlainValue(value)
    if type(value) ~= "number" or value ~= math.floor(value) then return nil end
    if value < low or value > high then return nil end
    return value
end

-- The client may leave a cell out of an item key.
local function cell(value, default, high)
    if type(value) == "nil" then return default end
    return whole(value, 0, high)
end

local function house()
    local ns = _G.C_AuctionHouse
    return type(ns) == "table" and ns or nil
end

-- Asked of the house itself, never judged from the edition.
local function modernHouse(self)
    return ask(self, "AHGeneration") == "modern"
end

local function itemApi(name)
    local item = _G.C_Item
    local fn = type(item) == "table" and item[name] or nil
    return callable(fn) and fn or nil
end

local function enumClass(name, fallback)
    local enum = type(_G.Enum) == "table" and _G.Enum.ItemClass or nil
    local value = type(enum) == "table" and enum[name] or nil
    return type(value) == "number" and value or fallback
end

-- Reading data the client does not hold asks the server.
local function cachedItem(itemId)
    local read = itemApi("IsItemDataCachedByID")
    if read == nil then return false end
    local ok, cached = pcall(read, itemId)
    return ok and BBB.PlainValue(cached) == true
end

-- Asks the server nothing.
local function instantClass(itemId)
    local read = itemApi("GetItemInfoInstant")
    if read == nil then return nil end
    local ok, class = pcall(function() return select(6, read(itemId)) end)
    if not ok then return nil end
    return whole(class, 0, 100000)
end

local function bump()
    D.generation = D.generation + 1
end

-- ── The store ───────────────────────────────────────────────────────────────

local REFUSAL = {
    invalid = function()
        return label("AUC_DEFAULT_REFUSED_INVALID",
            "That is not a value this setting takes. Nothing was changed.")
    end,
    unreadable = function()
        return label("SHOP_DEALS_UNREADABLE",
            "Your Watch settings could not be read. Type /reload, then try again.")
    end,
    fixed = function()
        return label("SHOP_DEALS_FIXED", "Stop Watch to change this.")
    end,
}

-- The second answer is true where something this build cannot read stands in their place.
local function dealsCells(self)
    local db = self.db
    local okProfile, profile = pcall(function() return db and db.profile end)
    if not okProfile or type(profile) ~= "table" then return nil, true end
    local okWatch, watch = pcall(function() return profile.watch end)
    if not okWatch or (watch ~= nil and type(watch) ~= "table") then return nil, true end
    if watch == nil then return nil, false end
    local okDeals, deals = pcall(function() return watch.deals end)
    if not okDeals or (deals ~= nil and type(deals) ~= "table") then return nil, true end
    return deals, false
end

-- nil where something this build cannot read stands in their place: writing over it would decide
-- for the player.
local function writableCells(self)
    local cells, broken = dealsCells(self)
    if cells ~= nil or broken then return cells end
    local db = self.db
    local ok = pcall(function()
        local profile = db.profile
        if profile.watch == nil then profile.watch = {} end
        profile.watch.deals = {}
        cells = profile.watch.deals
    end)
    if not ok or type(cells) ~= "table" then return nil end
    return cells
end

local function storedField(cells, name)
    if cells == nil then return nil end
    local ok, value = pcall(function() return cells[name] end)
    if ok then return value end
    return nil
end

local function profitValid(copper)
    return type(copper) == "number" and copper == math.floor(copper) and copper >= 1
        and copper <= number(BBB.AHW_DEALS_MIN_PROFIT_MAX, 10000000)
end

local function running(self)
    local state = ask(self, "WatchState")
    return type(state) == "table" and state.running == true
end

local function changed(self, id)
    if id ~= nil and callable(self.PreferenceChanged) then pcall(self.PreferenceChanged, self, id) end
    ask(self, "ShoppingRefresh")
end

-- ── The categories ──────────────────────────────────────────────────────────

-- The client's own top-level nodes, in its order. A node counts when every one of its filters names
-- the category's class. nil where the client has no tree.
local function treeCategories()
    local shell = BBB.UI
    local build = type(shell) == "table" and shell.MarketCategoryTree or nil
    if not callable(build) then return nil end
    local ok, tree = pcall(build)
    if not ok or type(tree) ~= "table" then return nil end
    local out = {}
    for _, node in ipairs(tree) do
        local filters = type(node) == "table" and node.filters or nil
        if type(filters) == "table" and #filters > 0 and not node.hidden then
            for _, cat in ipairs(CATEGORIES) do
                local class, every = enumClass(cat.enum, cat.class), true
                for _, filter in ipairs(filters) do
                    if type(filter) ~= "table" or filter.classID ~= class then
                        every = false
                        break
                    end
                end
                if every then
                    out[#out + 1] = { id = cat.id, class = class, name = node.name,
                        filters = filters }
                end
            end
        end
    end
    return out
end

-- Both are on until the player unticks one.
local function categories(self)
    local stored = storedField(dealsCells(self), "cats")
    local out = {}
    for _, cat in ipairs(treeCategories() or {}) do
        local on = true
        if type(stored) == "table" then
            local ok, value = pcall(function() return stored[cat.id] end)
            on = not ok or value ~= false
        end
        out[#out + 1] = { id = cat.id, class = cat.class, name = cat.name,
            filters = cat.filters, on = on }
    end
    return out
end

local function ticked(self)
    local out = {}
    for _, cat in ipairs(categories(self)) do
        if cat.on then out[#out + 1] = cat end
    end
    return out
end

-- Whether the dock stands inside the auction house's own window.
local function paneMounted()
    local shell = BBB.UI
    if type(shell) ~= "table" or type(shell.AHPane) ~= "table" or not callable(shell.AHDock) then
        return false
    end
    local ok, dock = pcall(shell.AHDock)
    if not ok or type(dock) ~= "table" or not callable(dock.Mode) then return false end
    local okMode, mode = pcall(dock.Mode, dock)
    return okMode and mode == "pane"
end

-- ── The vendor figure ───────────────────────────────────────────────────────

-- The item data lists a price for some items that no merchant buys.
local function refused(itemId)
    return ask(BBB, "MerchantRefuses", itemId) == true
end

-- 0 where no merchant buys it; nil where the client does not hold the item, because reading it
-- would ask the server.
local function dataPrice(itemId, link)
    if refused(itemId) then return 0 end
    if not cachedItem(itemId) then return nil end
    local read = itemApi("GetItemInfo")
    if read == nil then return nil end
    local function sellOf(arg)
        local ok, sell = pcall(function() return select(11, read(arg)) end)
        if not ok then return nil end
        return whole(sell, 0, 2 ^ 53)
    end
    if link ~= nil then
        local byLink = sellOf(link)
        if byLink ~= nil then return byLink end
    end
    return sellOf(itemId)
end

-- Answers the figure, whether a sale by this character proves it, and when that sale was.
local function figureOf(data, paid)
    if data == nil then return nil end
    if paid ~= nil then return math.min(paid.unit, data), true, paid.at end
    return data, false, nil
end

-- What a merchant last paid this character for each item and version, built at a Start and again
-- when the history changes. Read with `names = false`: a name would ask the server for item data
-- outside Watch's pace.
local function paidIndex(self, s)
    local d = s ~= nil and s.deals or nil
    local generation = ask(self, "VendorHistoryGeneration")
    if d ~= nil and d.paid ~= nil and d.paidGeneration == generation then return d.paid end
    local index = {}
    if BBB.VENDOR_HISTORY_ENABLED ~= false then
        local rows = ask(self, "VendorHistoryRows", { names = false })
        for _, row in ipairs(type(rows) == "table" and rows or {}) do
            if type(row) == "table" and not row.byItemValue and not row.boughtBack then
                local key = tostring(row.itemId) .. ":" .. tostring(row.variant or 0)
                local unit = whole(row.unitCopper, 0, 2 ^ 53)
                if index[key] == nil and unit ~= nil then index[key] = { unit = unit, at = row.at } end
            end
        end
    end
    if d ~= nil then
        -- A new sale moves the figures, so every key is worth another search.
        if d.paid ~= nil then D.visit.keys = {} end
        d.paid, d.paidGeneration = index, generation
    end
    return index
end

-- ── The deal lines ──────────────────────────────────────────────────────────

local function closeLine(key)
    if D.lines[key] == nil then return end
    D.lines[key] = nil
    if D.current == key then D.current = nil end
    bump()
end

-- Lines whose hit is gone and whose purchase settled leave. A phrase's find stands as one of them, with
-- the phrase in its `deal` where a deal has what a vendor pays.
local function pruneLines(self)
    for key, line in pairs(D.lines) do
        if line.state ~= "unconfirmed" and key ~= D.current then
            closeLine(key)
        elseif line.state == "unconfirmed" and ask(self, "AHBuyRenderState", key) ~= "unconfirmed" then
            closeLine(key)
        end
    end
end

local function openLine(self, lead, figure, proven, paidAt)
    if D.current ~= nil and D.lines[D.current] ~= nil
        and D.lines[D.current].state ~= "unconfirmed" then
        closeLine(D.current)
    end
    D.current = nil
    pruneLines(self)
    D.seq = D.seq + 1
    local at = whole(ask(self, "ServerNow"), 0, 2 ^ 53) or 0
    local key = "D" .. tostring(at) .. "." .. tostring(D.seq)
    local line = { key = key, listId = 0, listName = label("SHOP_DEALS_MODE_DEALS", "Deals"),
        watch = true, id = D.seq, itemId = lead.itemId, suffix = lead.suffix, qty = 1,
        bought = 0, remaining = 1, capSetAt = at, rev = 1,
        deal = { figure = figure, proven = proven == true, paidAt = paidAt, bonus = lead.bonus,
            lead = lead, phrase = lead.phrase } }
    D.lines[key] = line
    D.current = key
    D.visit.opened[key] = true
    bump()
    return line
end

local function copyLine(line)
    if line == nil then return nil end
    local out = {}
    for key, value in pairs(line) do
        if key ~= "deal" and key ~= "state" then out[key] = value end
    end
    out.deal = {}
    for key, value in pairs(line.deal) do
        if key ~= "lead" then out.deal[key] = value end
    end
    return out
end

-- ── Reading a category ──────────────────────────────────────────────────────

local function browseQuery(cat)
    local enum = type(_G.Enum) == "table" and _G.Enum.AuctionHouseFilter or nil
    local filters = {}
    for _, quality in ipairs(QUALITIES) do
        local value = type(enum) == "table" and enum[quality[1]] or nil
        filters[#filters + 1] = type(value) == "number" and value or quality[2]
    end
    local classes = {}
    for i, filter in ipairs(cat.filters) do
        classes[i] = { classID = filter.classID, subClassID = filter.subClassID,
            inventoryType = filter.inventoryType }
    end
    local order = _G.Enum.AuctionHouseSortOrder.Price
    return { searchString = "", sorts = { { sortOrder = order, reverseSort = false } },
        filters = filters, itemClassFilters = classes }
end

-- nil where the item id is not a plain number.
local function keyText(row)
    local key = type(row) == "table" and row.itemKey or nil
    if type(key) ~= "table" then return nil end
    local id = whole(key.itemID, 1, 2 ^ 31)
    if id == nil then return nil end
    return tostring(id) .. ":" .. tostring(cell(key.itemLevel, 0, 2 ^ 31)) .. ":"
        .. tostring(cell(key.itemSuffix, 0, 2 ^ 31)) .. ":"
        .. tostring(cell(key.battlePetSpeciesID, 0, 2 ^ 31))
end

-- nil where any cell is not a plain number.
local function plainRow(row)
    if type(row) ~= "table" then return nil end
    local key = row.itemKey
    if type(key) ~= "table" then return nil end
    local copy = {
        itemId = whole(key.itemID, 1, 2 ^ 31),
        suffix = cell(key.itemSuffix, 0, 2 ^ 31),
        pet = cell(key.battlePetSpeciesID, 0, 2 ^ 31),
        minPrice = whole(row.minPrice, 0, 2 ^ 53),
        quantity = whole(row.totalQuantity, 0, 2 ^ 31),
    }
    for _, name in ipairs({ "itemId", "suffix", "pet", "minPrice", "quantity" }) do
        if copy[name] == nil then return nil end
    end
    return copy
end

-- The first page comes from the client's list, a later one from its event's own rows. The request
-- itself is answered with no rows: they stay on the record.
local function readPage(record)
    local ns = house()
    local source
    if record.more then
        source = record.added
    elseif ns ~= nil and callable(ns.GetBrowseResults) then
        local ok, rows = pcall(ns.GetBrowseResults)
        source = ok and rows or nil
    end
    if type(source) ~= "table" then
        record.unreadable = true
        return {}
    end
    record.length = #source
    if not record.more then
        local okKey, first = pcall(keyText, source[1])
        record.first = okKey and first or nil
    end
    if ns ~= nil and callable(ns.HasFullBrowseResults) then
        local ok, full = pcall(ns.HasFullBrowseResults)
        record.full = ok and BBB.PlainValue(full) == true
    end
    local out = {}
    for _, row in ipairs(source) do
        local ok, copy = pcall(plainRow, row)
        if ok and copy ~= nil then out[#out + 1] = copy end
    end
    record.rows = out
    return {}
end

-- ── The pass ────────────────────────────────────────────────────────────────

local function beginPass(d)
    d.catIndex = d.catIndex % #d.cats + 1
    -- `pages` are those of the client's present list, `read` all of the pass.
    d.pass = { cat = d.cats[d.catIndex], pages = 0, read = 0, paging = true, full = false, rows = nil,
        next = 1, leads = {}, searched = 0, unread = {}, askAt = 1, unsent = 0,
        line = { deals = true, neverSent = 0 } }
    return d.pass
end

local function endPass(d, pass)
    d.stats.read = d.stats.read + 1
    if pass.full then d.stats.whole = d.stats.whole + 1 end
    d.pass = nil
end

-- Largest profit first; at equal profit, one that a real sale proves.
local function leadBefore(a, b)
    if a.profit ~= b.profit then return a.profit > b.profit end
    if a.proven ~= b.proven then return a.proven end
    if a.itemId ~= b.itemId then return a.itemId < b.itemId end
    return a.suffix < b.suffix
end

local function addLead(pass, lead)
    for i, held in ipairs(pass.leads) do
        if held.key == lead.key then
            if not leadBefore(lead, held) then return end
            table.remove(pass.leads, i)
            break
        end
    end
    local at = #pass.leads + 1
    for i, held in ipairs(pass.leads) do
        if leadBefore(lead, held) then
            at = i
            break
        end
    end
    table.insert(pass.leads, at, lead)
    local most = math.max(1, math.floor(number(BBB.AHW_DEALS_LEADS, 32)))
    while #pass.leads > most do pass.leads[#pass.leads] = nil end
end

-- Asks for the data of the pass's unread rows, once an item a visit, so many a turn and out at once.
local function askUnread(d, pass, now)
    local request = itemApi("RequestLoadItemDataByID")
    if request == nil or pass.askAt > #pass.unread then return end
    local visit, out, sent = D.visit, 0, 0
    for itemId, at in pairs(visit.waiting) do
        if cachedItem(itemId) or now - at >= number(BBB.AHW_DEALS_ASK_WAIT, 10) then
            visit.waiting[itemId] = nil
        else
            out = out + 1
        end
    end
    local most, room = number(BBB.AHW_DEALS_ASKS, 40), number(BBB.AHW_DEALS_ASKS_OUT, 200)
    while pass.askAt <= #pass.unread and sent < most and out < room do
        local itemId = pass.unread[pass.askAt].itemId
        pass.askAt = pass.askAt + 1
        if not visit.asked[itemId] then
            visit.asked[itemId], visit.waiting[itemId] = true, now
            sent, out = sent + 1, out + 1
            pcall(request, itemId)
            d.stats.asks = d.stats.asks + 1
        end
    end
end

-- One browse row: a lead, one whose item is still to be loaded, or passed over. `ctx` holds what one
-- frame's judging reads once: the minimum, and what merchants last paid.
local function judge(self, s, pass, row, ctx, now)
    local d = s.deals
    if row.pet ~= 0 or instantClass(row.itemId) ~= pass.cat.class or refused(row.itemId) then return end
    local bonus = 0
    if row.suffix ~= 0 then
        bonus = whole(ask(self, "ItemSuffixBonus", row.itemId, row.suffix), 1, 2 ^ 31)
        if bonus == nil then return end
    elseif ask(self, "ItemVersionKind", row.itemId) == "versions" then
        return
    end
    if not cachedItem(row.itemId) then
        -- Judged once more when the category's pages are read; what is still not here then is passed over.
        if pass.second then
            d.stats.notCached = d.stats.notCached + 1
        else
            pass.unread[#pass.unread + 1] = row
        end
        return
    end
    local data = dataPrice(row.itemId, nil)
    local figure, proven = figureOf(data, ctx.paid[tostring(row.itemId) .. ":" .. tostring(bonus)])
    if figure == nil or figure <= 0 then return end
    if row.minPrice < 1 or figure - row.minPrice < ctx.least then return end
    local key = tostring(row.itemId) .. ":" .. tostring(row.suffix)
    local seen = D.visit.keys[key]
    if seen ~= nil and seen.least <= ctx.least and seen.minPrice == row.minPrice and seen.quantity == row.quantity
        and now - seen.at < number(BBB.AHW_DEALS_RECHECK, 600) then
        return
    end
    addLead(pass, { key = key, itemId = row.itemId, suffix = row.suffix, bonus = bonus,
        minPrice = row.minPrice, quantity = row.quantity, profit = figure - row.minPrice,
        proven = proven == true, retries = 0 })
end

-- nil where the clock cannot be read: the rows a frame may judge then bound the work alone.
local function millis()
    local ok, value = pcall(rawget(_G, "debugprofilestop"))
    return ok and type(value) == "number" and value or nil
end

-- ── Messages ────────────────────────────────────────────────────────────────

local function issueBrowse(self, s, pass, more, now)
    local shared, ns = D.shared, house()
    local record = shared.open(s, now, { browse = true, more = more, pass = pass,
        line = pass.line })
    local token = record.token
    local query = (not more) and (pass.query or browseQuery(pass.cat)) or nil
    if not more then pass.dirty = false end
    shared.stamp(now)
    shared.issuing(true)
    local okCall, id = pcall(self.AHRequest, self, {
        band = "W", family = "buy", browse = true,
        timeout = number(BBB.AHW_ANSWER_TIMEOUT, 3),
        issue = function(request)
            -- Set before the client call, which can answer inside it.
            if type(request) == "table" then record.requestId = request.id end
            record.called = true
            if more then ns.RequestMoreBrowseResults() else ns.SendBrowseQuery(query) end
            record.issued = true
        end,
        read = function() return readPage(record) end,
        onDone = function(ok, _, reason)
            return shared.onDone(self, token, ok, { browse = true }, reason, true)
        end,
    })
    shared.issuing(false)
    if shared.session() ~= s then return end
    if not okCall or id == nil then
        if s.pending == record then s.pending = nil end
        -- A call the client refused counts toward the refusal stop and the limit of one Start.
        if record.called and not record.issued then
            s.searches = s.searches + 1
            s.refusalStamps[#s.refusalStamps + 1] = now
        end
        pass.unsent = pass.unsent + 1
        if pass.unsent >= number(BBB.AHW_NEVER_SENT_SKIP, 3) then pass.paging = false end
        return
    end
    shared.bookSent(s, now)
    if s.pending == record then record.requestId = id end
end

local function nextLead(pass)
    if #pass.leads == 0 or pass.searched >= number(BBB.AHW_DEALS_CONFIRMS, 6) then return nil end
    pass.searched = pass.searched + 1
    return table.remove(pass.leads, 1)
end

-- Watch's own item search, for the exact version.
local function confirm(self, s, lead, now)
    s.deals.stats.searched = s.deals.stats.searched + 1
    return D.shared.sendLine(self, s, { key = "deal:" .. lead.key, itemId = lead.itemId,
        suffix = lead.suffix, rev = 0, qty = 1, wanted = 1, committed = 0, status = "watching",
        neverSent = 0, deals = true, lead = lead }, now)
end

-- A search that read no row, or whose deal the tab could not show, does not count as one: the lead goes back to
-- the front of its pass, up to `AHW_DEALS_RETRIES` times.
local function retry(s, lead)
    local pass = s.deals.pass
    if pass == nil or lead.retries >= number(BBB.AHW_DEALS_RETRIES, 2) then return end
    lead.retries = lead.retries + 1
    pass.searched = math.max(0, pass.searched - 1)
    table.insert(pass.leads, 1, lead)
end

-- Whether the client's browse list is still the one this pass's last page left: nobody else has
-- called the auction house since, and after a browse event that was not ours the list has the same
-- length and first key.
local function listIntact(pass)
    local list = pass.list
    local foreign = D.shared.lastForeignAt()
    if foreign ~= nil and foreign >= list.at then return false end
    if not pass.dirty then return true end
    local ns = house()
    local ok, rows = pcall(ns.GetBrowseResults)
    if not ok or type(rows) ~= "table" or #rows ~= list.length then return false end
    local okKey, first = pcall(keyText, rows[1])
    if not okKey or first == nil or first ~= list.first then return false end
    pass.dirty = false
    return true
end

-- ── Answers ─────────────────────────────────────────────────────────────────

local function answerPage(s, record, ok, now)
    local pass = s.deals.pass
    if pass == nil or record.pass ~= pass then return end
    if record.failed then
        -- The house refused the page: noted as a sign that it is busy, and paging ends.
        D.shared.sign(s, "busy", record, now)
        pass.paging = false
        return
    end
    if not ok or record.unreadable then
        pass.paging = false
        return
    end
    pass.pages, pass.read = pass.pages + 1, pass.read + 1
    s.deals.stats.pages = s.deals.stats.pages + 1
    if not record.more then
        pass.list = { length = record.length, first = record.first, at = now }
    elseif pass.list ~= nil then
        pass.list.length, pass.list.at = pass.list.length + record.length, now
    end
    pass.full = record.full == true
    pass.rows, pass.next = record.rows, 1
    record.rows = nil
    -- Where others keep taking the list, twice a category's pages end the reading, so its leads get their searches.
    local most = number(BBB.AHW_DEALS_PAGES, 10)
    if pass.full or pass.pages >= most or pass.read >= 2 * most then pass.paging = false end
end

local function answerLead(self, s, record, ok, result, now)
    local shared, d = D.shared, s.deals
    local lead = record.line.lead
    paidIndex(self, s)
    if not ok or type(result) ~= "table" then return retry(s, lead) end
    if (tonumber(result.rowsRead) or 0) == 0 then
        -- The player just bought this lead's listing, which may have been the last one, so an empty
        -- answer is believed.
        if lead.sold then return end
        return retry(s, lead)
    end
    local least = self:WatchDealsMinProfit()
    D.visit.keys[lead.key] = { minPrice = lead.minPrice, quantity = lead.quantity, at = now, least = least }
    local rows = ask(self, "AHSearchBuyRows", result.rows)
    local winner = type(rows) == "table" and rows[1] or nil
    if type(winner) ~= "table" or winner.commodity == true then return end
    local unit = whole(winner.perAuctionCopper, 1, 2 ^ 53)
    local auctionId = winner.auctionId
    if unit == nil or auctionId == nil then return end
    local listingKey = "deal|" .. tostring(auctionId)
    local memory = shared.visitMemory(listingKey)
    if memory == "dismissed" or memory == "ignored" then return end
    local floor = shared.visitFloor(lead.key)
    if floor ~= nil and unit >= floor then return end
    local figure, proven, paidAt = self:WatchDealVendorUnit(lead.itemId, winner.itemLink, lead.bonus)
    local seen = D.visit.listings[auctionId]
    if seen ~= nil and seen.least <= least and seen.price == unit and seen.figure == figure then
        return
    end
    if figure == nil or figure - unit < least then
        D.visit.listings[auctionId] = { price = unit, figure = figure, least = least }
        return
    end
    local line = openLine(self, lead, figure, proven, paidAt)
    local okTest, prepared, why = pcall(self.AHBuyRevalidate, self, {
        lane = "local", taskUid = line.key, row = winner, taskRevision = 1, readOnly = true,
    })
    if not okTest or type(prepared) ~= "table" then
        closeLine(line.key)
        if why == "insufficient_funds" and not d.dear[auctionId] then
            d.dear[auctionId], d.stats.tooDear = true, d.stats.tooDear + 1
        end
        return
    end
    local quiet = record.via == "response" or memory == "alerted"
    if not shared.takeHit(self, s, { line = line, listingKey = listingKey, unit = unit,
        open = true, deal = true, floorKey = lead.key }, result, quiet, now) then
        closeLine(line.key)
        D.visit.keys[lead.key] = nil
        return retry(s, lead)
    end
    d.stats.found = d.stats.found + 1
end

-- ── The browse events ───────────────────────────────────────────────────────

-- A browse event is ours only while our browse is in flight, with one message sent since our call
-- and no auction call by anyone else since. A first page's event does not answer a request for a
-- further page. Answers whether it was ours.
local function ourBrowseEvent(self, s, event, payload)
    local record = s.pending
    if record == nil or not record.browse or record.requestId == nil then return false end
    if record.cycleSent ~= 1 then return false end
    local foreign = D.shared.lastForeignAt()
    if foreign ~= nil and foreign >= record.issuedAt then return false end
    if event == BROWSE_FAILURE then
        record.failed = true
        pcall(self.AHCancel, self, record.requestId, "cancelled")
        return true
    end
    if (event == BROWSE_ADDED) ~= (record.more == true) then return false end
    if record.more then record.added = payload end
    ask(self, "AHRequestAnswered", record.requestId, event, nil)
    return true
end

-- Any other browse event may have changed the client's list, so the pass checks it before it asks
-- for a further page (`listIntact`).
local function onBrowseEvent(self, event, payload)
    local shared = D.shared
    local s = shared ~= nil and shared.session() or nil
    if s == nil or (s.deals == nil and s.phrases == nil) then return end
    if not ourBrowseEvent(self, s, event, payload) and s.deals ~= nil and s.deals.pass ~= nil then
        s.deals.pass.dirty = true
    end
end

local function listen(self, on)
    if D.frame == nil then
        if not callable(_G.CreateFrame) then return end
        local ok, frame = pcall(_G.CreateFrame, "Frame")
        if not ok or type(frame) ~= "table" or not callable(frame.SetScript) then return end
        frame:SetScript("OnEvent", function(_, event, payload)
            pcall(onBrowseEvent, self, event, payload)
        end)
        D.frame = frame
    end
    for _, event in ipairs(BROWSE_EVENTS) do
        if on then
            pcall(D.frame.RegisterEvent, D.frame, event)
        else
            pcall(D.frame.UnregisterEvent, D.frame, event)
        end
    end
end

-- ── The mode, as AHWatch.lua runs it ────────────────────────────────────────

function MODE.startChecks(self)
    if not self:WatchDealsOffered() then return "adapter_disabled" end
    local cats = ticked(self)
    if #cats == 0 then return "none_ticked" end
    local _, broken = dealsCells(self)
    if broken then return "unreadable" end
    return nil, { cats = cats }
end

function MODE.start(self, s, plan, shared)
    D.shared = shared
    -- `dear`: the auctions that cost more than the player had, each counted once.
    s.deals = { cats = plan.cats, catIndex = 0, pass = nil, dear = {},
        requeue = nil, stats = { pages = 0, whole = 0, read = 0, searched = 0, found = 0,
            notCached = 0, asks = 0, tooDear = 0 } }
    ask(self, "ReadMerchantRefusals")
    paidIndex(self, s)
    listen(self, true)
end

function MODE.stop(self)
    listen(self, false)
    local line = D.current ~= nil and D.lines[D.current] or nil
    if line ~= nil and line.state ~= "unconfirmed" then closeLine(line.key) end
end

function MODE.stopWord()
    if not paneMounted() then return "pane" end
    return nil
end

-- Judges the page in hand within one frame's budget. Nothing is sent while this answers true.
function MODE.work(self, s, now)
    local pass = s.deals.pass
    local rows = pass ~= nil and pass.rows or nil
    if pass ~= nil and not pass.second then askUnread(s.deals, pass, now) end
    if rows == nil then return false end
    local limit = math.max(1, math.floor(number(BBB.AHC_ROWS_PER_TURN, 500)))
    local budget = number(BBB.AHC_WORK_BUDGET_MS, 2)
    local ctx = { least = self:WatchDealsMinProfit(), paid = paidIndex(self, s) }
    local from, count = millis(), 0
    while pass.next <= #rows and count < limit do
        local row = rows[pass.next]
        rows[pass.next] = false
        pass.next = pass.next + 1
        count = count + 1
        judge(self, s, pass, row, ctx, now)
        if from ~= nil and count % 25 == 0 and millis() - from >= budget then break end
    end
    if pass.next > #rows then pass.rows, pass.next = nil, 1 end
    return true
end

-- The next message, in order: a lead a purchase put back, the next page while the category
-- pages, the best lead's search, once the rows whose items were not loaded are judged; else the pass
-- ends and the next ticked category's begins.
function MODE.next(self, s, now)
    local d = s.deals
    for _ = 1, #d.cats + 1 do
        local pass = d.pass or beginPass(d)
        if pass.rows ~= nil then return end
        local lead = d.requeue
        d.requeue = nil
        if lead ~= nil then return confirm(self, s, lead, now) end
        if pass.paging and pass.line.out == nil then
            -- Never page a list that another sender replaced: the category starts again.
            if pass.list ~= nil and not listIntact(pass) then pass.list, pass.pages = nil, 0 end
            return issueBrowse(self, s, pass, pass.list ~= nil, now)
        end
        pass.paging = false
        if #pass.unread > 0 then
            pass.rows, pass.next, pass.unread, pass.second = pass.unread, 1, {}, true
            return
        end
        lead = nextLead(pass)
        if lead ~= nil then return confirm(self, s, lead, now) end
        endPass(d, pass)
    end
end

function MODE.answer(self, s, record, ok, result, _, now)
    if record.browse then return answerPage(s, record, ok, now) end
    return answerLead(self, s, record, ok, result, now)
end

-- Whether a find that ended is worth offering again: nobody said no to it (`how`), and no purchase of it is on
-- its way.
local function mayReturn(self, hit, how)
    if how ~= nil then return false end
    local state = ask(self, "AHBuyState")
    local attempt = type(state) == "table" and state.attempt or nil
    return type(attempt) ~= "table" or attempt.taskUid ~= hit.line.key
end

function MODE.hitEnded(self, _, hit, how)
    if hit.floorKey ~= nil and mayReturn(self, hit, how) then D.visit.keys[hit.floorKey] = nil end
    local line = D.lines[hit.line.key]
    if line ~= nil and line.state ~= "unconfirmed" then closeLine(line.key) end
end

-- True where `uid` is a deal this visit opened, even if its line has gone.
function MODE.settled(_, uid, kind, count)
    local line = D.lines[uid]
    if line == nil then return D.visit.opened[uid] == true end
    if kind == "confirmed" or kind == "unknown" then
        line.bought = math.min(line.qty, line.bought + math.max(1, tonumber(count) or 1))
        line.remaining = 0
        line.state = kind == "unknown" and "unconfirmed" or "bought"
        if kind == "confirmed" then
            local lead = line.deal.lead
            D.visit.keys[lead.key] = nil
            lead.sold = true
            local shared = D.shared
            local s = shared ~= nil and shared.session() or nil
            if shared ~= nil then shared.forgetFloor(lead.key) end
            if s ~= nil and s.deals ~= nil then s.deals.requeue = lead end
            -- A phrase goes on past what was bought of it, the same item's next listing first.
            if s ~= nil and s.phrases ~= nil and lead.line ~= nil then s.phraseLead = lead end
        end
        bump()
    end
    return true
end

function MODE.newVisit()
    D.visit = newVisit()
    for key, line in pairs(D.lines) do
        if line.state ~= "unconfirmed" then closeLine(key) end
    end
end

function MODE.lineCount(self, s)
    if s ~= nil and s.deals ~= nil then return #s.deals.cats end
    if not self:WatchDealsOffered() then return 0 end
    return #ticked(self)
end

function MODE.state(s)
    local d, out = s.deals, {}
    for key, value in pairs(d.stats) do out[key] = value end
    local pass = d.pass
    -- The category being read by its pages, and the page it reads now.
    if pass ~= nil and pass.paging then out.category, out.page = pass.cat.name, pass.pages + 1 end
    out.rowsLeft = pass ~= nil and pass.rows ~= nil and (#pass.rows - pass.next + 1) or 0
    return out
end

function MODE.readout(_, s, state)
    local d = s.deals
    local stats, out = d.stats, {}
    out[1] = #d.cats == 1
        and label("CMD_WATCH_DEALS_RUNNING_ONE", "Watching for deals in 1 category.")
        or BBB.FormatLabel("CMD_WATCH_DEALS_RUNNING", "Watching for deals in %d categories.", #d.cats)
    out[2] = BBB.FormatLabel("CMD_WATCH_DEALS_COUNTS",
        "Pages read: %d. Times a category was read to its last page: %d of %d. Possible deals"
            .. " checked: %d. Deals found: %d.",
        stats.pages, stats.whole, stats.read, stats.searched, stats.found)
    if stats.notCached > 0 then
        out[#out + 1] = BBB.FormatLabel("CMD_WATCH_DEALS_PASSED", "Items skipped: %d not loaded yet.",
            stats.notCached)
    end
    if stats.tooDear > 0 then
        out[#out + 1] = BBB.FormatLabel("CMD_WATCH_DEALS_TOO_DEAR", "Deals that cost more than you have: %d.",
            stats.tooDear)
    end
    out[#out + 1] = BBB.FormatLabel("CMD_WATCH_DEALS_ASKS",
        "Item-data asks: %d. Item-key reads counted: %d.", stats.asks,
        tonumber(state.stats.keyReads) or 0)
    return out
end

-- ── A phrase on Watch's own list ────────────────────────────────────────────
--
-- One message a turn asks the house for the phrase's cheapest page; the first row on it at or under the
-- phrase's max price whose name holds the phrase is a lead, confirmed by Watch's own item search in the
-- next slot, since a row's price can be a bid. A lead searched already is passed while its row stands as
-- it was, and so is one TRIES searches answered nothing for. What stacks is no find: it is bought by the
-- unit, and a phrase asks for no number of anything. The phrase is never bought out: it goes on until the
-- player removes it.

local PHRASES = { TRIES = 3 }

function PHRASES.start(self, _, shared)
    D.shared = shared
    listen(self, true)
end

function PHRASES.stop(self) return MODE.stop(self) end

local function phraseSeen(line, key) return line.key .. "|" .. key end

function PHRASES.hitEnded(self, s, hit, how)
    local lead = hit.line.deal.lead
    if mayReturn(self, hit, how) then D.visit.phrases[phraseSeen(lead.line, lead.key)] = nil end
    return MODE.hitEnded(self, s, hit, how)
end

local function phraseQuery(text)
    local query = browseQuery({ filters = {} })
    query.searchString, query.itemClassFilters = text, nil
    return query
end

-- Whether a row's item bears the phrase, by its full name: one the client does not hold the name of is
-- taken at the house's word.
local function bears(self, row, phrase)
    local fold = BBB.WatchPhraseFold
    local suffix = row.suffix > 0 and row.suffix or nil
    local own = suffix ~= nil and ask(self, "ItemSuffixName", suffix) or nil
    if type(own) == "string" and fold(own):find(phrase, 1, true) then return true end
    local name = suffix ~= nil and ask(self, "ItemVersionName", row.itemId, suffix)
        or ask(self, "AHSearchItemName", row.itemId)
    if type(name) ~= "string" or name == "" then return true end
    return fold(name):find(phrase, 1, true) ~= nil
end

--- Whether an item stacks, as the client says it: nil where it does not say.
function BBB:WatchItemStacks(itemId)
    local ns = rawget(_G, "C_Item")
    local read = type(ns) == "table" and ns.GetItemMaxStackSizeByID or nil
    if not callable(read) then return nil end
    local ok, most = pcall(read, itemId)
    most = ok and whole(most, 1, 2 ^ 31) or nil
    if most == nil then return nil end
    return most > 1
end

-- The suffix a page's row is searched by, 0 for gear of one version and nil for anything but gear, and
-- its bonus; nil and nil for a row no phrase finds.
local function phraseTarget(self, row)
    if row.pet ~= 0 or row.minPrice <= 0 then return nil, nil end
    if row.suffix ~= 0 then
        local bonus = whole(ask(self, "ItemSuffixBonus", row.itemId, row.suffix), 1, 2 ^ 31)
        return bonus and row.suffix or nil, bonus
    end
    local kind = ask(self, "ItemVersionKind", row.itemId)
    if kind == "plain" then return 0, 0 end
    if kind ~= "item" or self:WatchItemStacks(row.itemId) then return nil, nil end
    return nil, 0
end

function PHRASES.read(self, s, line, now)
    issueBrowse(self, s, { line = line, unsent = 0, query = phraseQuery(BBB.WatchPhraseWords(line.phrase)) },
        false, now)
end

-- The next message where a page led to one: its search, sent ahead of the next line's turn.
function PHRASES.confirm(self, s, now)
    local lead = s.phraseLead
    s.phraseLead = nil
    if lead == nil or lead.line.out ~= nil then return false end
    D.shared.sendLine(self, s, { key = "phrase:" .. lead.key, itemId = lead.itemId, suffix = lead.suffix,
        capCopper = lead.line.capCopper, rev = 0, qty = 1, wanted = 1, committed = 0, status = "watching",
        neverSent = 0, deals = true, lead = lead }, now)
    return true
end

-- What the buy lane said no to among a phrase's listings stands on its line, as on an item's, so that the list can
-- say why nothing was offered. `note` is that listing's in the visit's memory, nil for none.
local function refuse(self, line, note)
    local had = line.refusal
    line.refusal, line.refusalDetail = note and note.refusal, note and note.detail
    if line.refusal ~= had then ask(self, "ShoppingRefresh") end
end

local function answerPhrasePage(self, s, record, ok, now)
    local line = record.line
    if record.failed then return D.shared.sign(s, "busy", record, now) end
    if not ok or record.unreadable then return end
    local phrase, cap = BBB.WatchPhraseFold(line.phrase), tonumber(line.capCopper) or 0
    local standing = nil
    for _, row in ipairs(record.rows or {}) do
        -- The page is cheapest first.
        if row.minPrice > cap then break end
        local key = tostring(row.itemId) .. ":" .. tostring(row.suffix)
        local seen = D.visit.phrases[phraseSeen(line, key)]
        local suffix, bonus = phraseTarget(self, row)
        if bonus ~= nil and bears(self, row, phrase) then
            if not (seen ~= nil and seen.minPrice == row.minPrice and seen.quantity == row.quantity
                    and seen.cap == cap and (seen.tries or PHRASES.TRIES) >= PHRASES.TRIES
                    and now - seen.at < number(BBB.AHW_DEALS_RECHECK, 600)) then
                s.phraseLead = { key = key, itemId = row.itemId, suffix = suffix, bonus = bonus,
                    minPrice = row.minPrice, quantity = row.quantity, phrase = line.phrase, line = line }
                return
            end
            if standing == nil and seen.refusal ~= nil then standing = seen end
        end
    end
    refuse(self, line, standing)
end

local function answerPhraseLead(self, s, record, ok, result, now)
    local shared, lead = D.shared, record.line.lead
    local line = lead.line
    local key, answered = phraseSeen(line, lead.key), ok and type(result) == "table"
    local was = D.visit.phrases[key]
    local note = { minPrice = lead.minPrice, quantity = lead.quantity, at = now,
        cap = tonumber(line.capCopper) or 0, tries = not answered and (was and was.tries or 0) + 1 or nil }
    D.visit.phrases[key] = note
    if not answered then return end
    local rows = ask(self, "AHSearchBuyRows", result.rows)
    local winner = type(rows) == "table" and rows[1] or nil
    if type(winner) ~= "table" or winner.commodity == true then return end
    local unit = whole(winner.perAuctionCopper, 1, 2 ^ 53)
    if unit == nil or winner.auctionId == nil or unit > (tonumber(line.capCopper) or 0) then return end
    local listingKey = line.key .. "|a" .. tostring(winner.auctionId)
    local memory = shared.visitMemory(listingKey)
    if memory == "dismissed" or memory == "ignored" then return end
    local found = openLine(self, lead)
    local okTest, prepared, why, detail = pcall(self.AHBuyRevalidate, self, {
        lane = "local", taskUid = found.key, row = winner, taskRevision = 1, readOnly = true,
    })
    if not okTest or type(prepared) ~= "table" then
        closeLine(found.key)
        note.refusal = okTest and why or "client_error"
        note.detail = okTest and type(detail) == "table" and detail or nil
        return refuse(self, line, note)
    end
    local quiet = record.via == "response" or memory == "alerted"
    if not shared.takeHit(self, s, { line = found, listingKey = listingKey, unit = unit, deal = true },
        result, quiet, now) then
        closeLine(found.key)
        -- A listing the pane could not take now is looked for again.
        D.visit.phrases[key] = nil
        return
    end
    -- What was refused before is no word on the listing offered now.
    refuse(self, line, nil)
end

function PHRASES.answer(self, s, record, ok, result, _, now)
    if record.browse then return answerPhrasePage(self, s, record, ok, now) end
    return answerPhraseLead(self, s, record, ok, result, now)
end

BBB._watchModes = BBB._watchModes or {}
BBB._watchModes.deals, BBB._watchModes.phrases = MODE, PHRASES

-- ── Public ──────────────────────────────────────────────────────────────────

--- Needs WoW Forever's modern house, the dock inside the house's own window, every client call
--- listed here and at least one of the two categories.
function BBB:WatchDealsOffered()
    if BBB.AHW_ENABLED == false or BBB.AHW_DEALS_ENABLED == false then return false end
    if ask(self, "GetGameVersion") ~= "forever" or not modernHouse(self) then
        return false
    end
    local ns = house()
    if ns == nil then return false end
    for _, name in ipairs({ "SendBrowseQuery", "RequestMoreBrowseResults", "GetBrowseResults",
        "HasFullBrowseResults" }) do
        if not callable(ns[name]) then return false end
    end
    for _, name in ipairs({ "IsItemDataCachedByID", "GetItemInfo", "GetItemInfoInstant" }) do
        if itemApi(name) == nil then return false end
    end
    local sorts = type(_G.Enum) == "table" and _G.Enum.AuctionHouseSortOrder or nil
    if type(sorts) ~= "table" or sorts.Price == nil then return false end
    if not paneMounted() then return false end
    local cats = treeCategories()
    return cats ~= nil and #cats > 0
end

--- A stored "deals" is kept while Deals is not offered.
function BBB:WatchMode()
    if not self:WatchDealsOffered() then return "list" end
    local db = self.db
    local ok, mode = pcall(function() return db.profile.watch.mode end)
    if ok and mode == "deals" then return "deals" end
    return "list"
end

--- Answers true, or nil with a refusal word and its sentence. The mode is fixed while Watch runs. A
--- selected Watch item is let go.
function BBB:SetWatchMode(mode)
    if mode ~= "list" and mode ~= "deals" then return nil, "invalid", REFUSAL.invalid() end
    if running(self) then return nil, "fixed", REFUSAL.fixed() end
    local db = self.db
    local ok = pcall(function()
        local profile = db.profile
        if profile.watch == nil then profile.watch = {} end
        profile.watch.mode = mode
    end)
    if not ok then return nil, "unreadable", REFUSAL.unreadable() end
    local view = ask(self, "ShoppingWatchView")
    if type(view) == "table" and view.selected ~= nil then ask(self, "ShoppingSelect", nil) end
    changed(self, nil)
    return true
end

function BBB:WatchDealsCategories()
    local out = {}
    for i, cat in ipairs(categories(self)) do out[i] = { id = cat.id, name = cat.name, on = cat.on } end
    return out
end

--- Answers true, or nil with a refusal word and its sentence.
function BBB:SetWatchDealsCategory(id, on)
    local known = false
    for _, cat in ipairs(CATEGORIES) do
        if cat.id == id then known = true end
    end
    if not known or type(on) ~= "boolean" then return nil, "invalid", REFUSAL.invalid() end
    if running(self) then return nil, "fixed", REFUSAL.fixed() end
    local cells = writableCells(self)
    if cells == nil then return nil, "unreadable", REFUSAL.unreadable() end
    local stored, cats = storedField(cells, "cats"), {}
    for _, cat in ipairs(CATEGORIES) do
        local was = true
        if type(stored) == "table" then
            local okRead, value = pcall(function() return stored[cat.id] end)
            was = not okRead or value ~= false
        end
        cats[cat.id] = was
    end
    cats[id] = on
    if not pcall(function() cells.cats = cats end) then
        return nil, "unreadable", REFUSAL.unreadable()
    end
    changed(self, nil)
    return true
end

--- In copper. The second answer says whether it is the shipped default.
function BBB:WatchDealsMinProfit()
    local value = storedField(dealsCells(self), "minProfit")
    if profitValid(value) then return value, false end
    return number(BBB.AHW_DEALS_MIN_PROFIT_DEFAULT, 1000), true
end

--- Refused, not clamped, outside 1 to the ceiling. Answers true, or nil with a refusal word and its
--- sentence.
function BBB:SetWatchDealsMinProfit(copper)
    if not profitValid(copper) then return nil, "invalid", REFUSAL.invalid() end
    local cells = writableCells(self)
    if cells == nil or not pcall(function() cells.minProfit = copper end) then
        return nil, "unreadable", REFUSAL.unreadable()
    end
    changed(self, "watch.deals.profit")
    return true
end

--- Answers false where the stored settings cannot be read.
function BBB:ResetWatchDealsMinProfit()
    local cells, broken = dealsCells(self)
    if broken then return false end
    if cells ~= nil and not pcall(function() cells.minProfit = nil end) then return false end
    changed(self, "watch.deals.profit")
    return true
end

--- What a vendor pays for one, in copper: the lower of the item data's price and what a merchant
--- last paid this character for that exact version (`bonus`, 0 for none). 0 where no merchant buys
--- it, nil while the client does not hold the item's data. Answers `copper, proven, paidAt`;
--- `proven` means such a sale stands behind it.
function BBB:WatchDealVendorUnit(itemId, link, bonus)
    local id = whole(itemId, 1, 2 ^ 31)
    if id == nil then return nil end
    ask(self, "ReadMerchantRefusals")
    local data = dataPrice(id, type(link) == "string" and link or nil)
    if data == nil then return nil end
    local paid = nil
    if BBB.VENDOR_HISTORY_ENABLED ~= false then
        local unit, at = ask(self, "VendorLastPaid", id, whole(bonus, 0, 2 ^ 31) or 0)
        unit = whole(unit, 0, 2 ^ 53)
        if unit ~= nil then paid = { unit = unit, at = at } end
    end
    return figureOf(data, paid)
end

--- A deal line, by key (the one the Watch tab shows for nil): a fresh copy in the shape
--- of a list line, with `deal` (`figure`, `proven`, `paidAt`, `bonus`; for what a phrase of
--- Watch's list found, `phrase` and no figure), or nil.
--- Session memory: it lives while its hit stands or its purchase is unsettled.
function BBB:WatchDealLine(key)
    if key == nil then key = D.current end
    return copyLine(key ~= nil and D.lines[key] or nil)
end

--- Moves whenever a deal line opens, changes or closes.
function BBB:WatchDealGeneration()
    return D.generation
end

--- Bought by the player in the house's own window.
function BBB:WatchDealBought(uid, count)
    return MODE.settled(self, uid, "confirmed", count)
end
