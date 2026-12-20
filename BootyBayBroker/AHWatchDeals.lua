-- AHWatchDeals.lua — Watch's Deals mode, WoW Forever only: after the player's Start press,
-- inside the auction house's own window, the Weapons and Armor categories the player ticked
-- are read through the house's own browse at Watch's rate, and an auction a vendor pays at
-- least the player's minimum profit more for opens on the Watch tab, where only their own
-- Buy next press acts on it. Watch's invariants hold here too: it reads and never buys,
-- posts, cancels or relists; a frame paces a message and nothing else; no row it reads is
-- banked, exported, uploaded, shared, drawn, or kept past the pass that judged it.
-- AHWatch.lua runs the session, its clock, holds and stops; this file is the mode it runs.
local _, BBB = ...

-- ── Tunables ────────────────────────────────────────────────────────────────

-- Deals' compiled kill switch, beside Watch's own and the buy family's.
BBB.AHW_DEALS_ENABLED = BBB.AHW_DEALS_ENABLED ~= false
-- A pass over one category: its pages, its counted item-data asks, the leads it keeps and
-- searches, and the searches again of a lead whose answer read no row.
BBB.AHW_DEALS_PAGES = BBB.AHW_DEALS_PAGES or 10
BBB.AHW_DEALS_ASKS = BBB.AHW_DEALS_ASKS or 4
BBB.AHW_DEALS_LEADS = BBB.AHW_DEALS_LEADS or 32
BBB.AHW_DEALS_CONFIRMS = BBB.AHW_DEALS_CONFIRMS or 6
BBB.AHW_DEALS_RETRIES = BBB.AHW_DEALS_RETRIES or 2
-- A key whose browse row has not changed since its search is searched again after this.
BBB.AHW_DEALS_RECHECK = BBB.AHW_DEALS_RECHECK or 600
-- The minimum profit in copper: its default and its ceiling.
BBB.AHW_DEALS_MIN_PROFIT_DEFAULT = BBB.AHW_DEALS_MIN_PROFIT_DEFAULT or 1000
BBB.AHW_DEALS_MIN_PROFIT_MAX = BBB.AHW_DEALS_MIN_PROFIT_MAX or 10000000

local label = BBB.LocaleLabel

local BROWSE_UPDATED = "AUCTION_HOUSE_BROWSE_RESULTS_UPDATED"
local BROWSE_ADDED = "AUCTION_HOUSE_BROWSE_RESULTS_ADDED"
local BROWSE_FAILURE = "AUCTION_HOUSE_BROWSE_FAILURE"
local BROWSE_EVENTS = { BROWSE_UPDATED, BROWSE_ADDED, BROWSE_FAILURE }

-- The two categories, by the client's own item class (its documented value where Enum
-- does not name it).
local CATEGORIES = {
    { id = "weapons", enum = "Weapon", class = 2 },
    { id = "armor", enum = "Armor", class = 4 },
}

-- The house's default filter set: every quality on, nothing else.
local QUALITIES = {
    { "PoorQuality", 6 }, { "CommonQuality", 7 }, { "UncommonQuality", 8 },
    { "RareQuality", 9 }, { "EpicQuality", 10 }, { "LegendaryQuality", 11 },
    { "ArtifactQuality", 12 },
}

local MODE = {}

-- Everything this file keeps, one table: nothing of it is saved.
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
-- its last search, the items whose data was asked, every deal opened (its key: proven at the
-- hit) and the unproven deals that spent the visit's one purchase of such an item (its key:
-- "pressed", "confirmed" or "unknown"). It ends only with the visit, never with a deal's line.
local function newVisit()
    return { listings = {}, keys = {}, asked = {}, opened = {}, unproven = {} }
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

-- A whole number in [low, high] read through BBB.PlainValue: a secret is no value.
local function whole(value, low, high)
    value = BBB.PlainValue(value)
    if type(value) ~= "number" or value ~= math.floor(value) then return nil end
    if value < low or value > high then return nil end
    return value
end

-- A key cell the client may leave out: absent reads as `default`.
local function cell(value, default, high)
    if type(value) == "nil" then return default end
    return whole(value, 0, high)
end

local function house()
    local ns = _G.C_AuctionHouse
    return type(ns) == "table" and ns or nil
end

-- The house's generation from the one discriminator alone, never from the edition.
local function modernHouse(self)
    return ask(self, "AHGeneration") == "modern"
end

-- An item read from C_Item, else the bare global of that name.
local function itemApi(name)
    local item = _G.C_Item
    local fn = type(item) == "table" and item[name] or nil
    if callable(fn) then return fn end
    fn = rawget(_G, name)
    return callable(fn) and fn or nil
end

local function enumClass(name, fallback)
    local enum = type(_G.Enum) == "table" and _G.Enum.ItemClass or nil
    local value = type(enum) == "table" and enum[name] or nil
    return type(value) == "number" and value or fallback
end

-- Whether the client holds an item's data: reading it then asks the server nothing.
local function cachedItem(itemId)
    local read = itemApi("IsItemDataCachedByID")
    if read == nil then return false end
    local ok, cached = pcall(read, itemId)
    return ok and BBB.PlainValue(cached) == true
end

-- An item's class with no server read.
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

-- Deals' cells (`profile.watch.deals`), or nil and whether a value this build cannot read
-- stands where they would be.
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

-- The cells for a write, made where nothing stands: nil where a value this build cannot
-- read does, which a write would decide for the player.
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

-- The client's own level-1 nodes for the two categories, in the client's order: a node
-- every one of whose filters names the category's class. Nil where the client has no tree.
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

-- The categories offered, each with whether the player ticked it (both, until they untick).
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

-- The dock stands as the pane inside the house's own window.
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

-- ── The vendor figure and its proof ─────────────────────────────────────────

-- The sell price the item data states for one, read only for an item the client holds:
-- the read would ask the server for any other.
local function dataPrice(itemId, link)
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

local function figureOf(data, paid)
    if data == nil then return nil end
    if paid ~= nil then return math.min(paid.unit, data), true, paid.at end
    return data, false, nil
end

-- What a merchant last paid this character for one of each item and version, from the
-- recorded sales a merchant's buyback list priced, newest first: built in one walk at a
-- Start, and again when the history moves. Read unnamed: a name asks the server for an
-- item's data outside Watch's clock.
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
        -- A sale recorded since moves figures: every key is worth a search again.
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

-- Lines whose hit is gone and whose purchase settled leave.
local function pruneLines(self)
    for key, line in pairs(D.lines) do
        if line.state ~= "unconfirmed" and key ~= D.current then
            closeLine(key)
        elseif line.state == "unconfirmed" and ask(self, "AHBuyRenderState", key) ~= "unconfirmed" then
            closeLine(key)
        end
    end
end

local function openLine(self, lead, figure, proven, paidAt, least)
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
            minProfit = least, foundAt = at, lead = lead } }
    D.lines[key] = line
    D.current = key
    D.visit.opened[key] = proven == true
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

-- A browse row's key as text, or nil where its item id is not a plain number.
local function keyText(row)
    local key = type(row) == "table" and row.itemKey or nil
    if type(key) ~= "table" then return nil end
    local id = whole(key.itemID, 1, 2 ^ 31)
    if id == nil then return nil end
    return tostring(id) .. ":" .. tostring(cell(key.itemLevel, 0, 2 ^ 31)) .. ":"
        .. tostring(cell(key.itemSuffix, 0, 2 ^ 31)) .. ":"
        .. tostring(cell(key.battlePetSpeciesID, 0, 2 ^ 31))
end

-- One browse row as plain numbers, or nil where any cell is not one.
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

-- The page a claimed answer holds: the first from the client's list, every later one from
-- its own event's rows, with how many rows it added and, for the first, the list's first
-- key. The coordinator is handed none, so none is cut at its row cap.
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
    d.pass = { cat = d.cats[d.catIndex], pages = 0, paging = true, full = false, rows = nil,
        next = 1, leads = {}, searched = 0, asks = 0, askQueue = {}, askSet = {}, unsent = 0,
        line = { counted = true, deals = true, neverSent = 0 } }
    return d.pass
end

local function endPass(d, pass)
    d.stats.read = d.stats.read + 1
    if pass.full then d.stats.whole = d.stats.whole + 1 end
    if d.firstPassLeft > 0 then d.firstPassLeft = d.firstPassLeft - 1 end
    d.pass = nil
end

-- Largest apparent profit first, proven before unproven at equal profit.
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

local function queueAsk(pass, itemId)
    if D.visit.asked[itemId] or pass.askSet[itemId] then return end
    pass.askSet[itemId] = true
    pass.askQueue[#pass.askQueue + 1] = itemId
end

-- One browse row: a lead, an item to ask for, or passed over. `ctx` holds what one frame's
-- judging reads once: the minimum, and whether the visit's unproven allowance is spent.
local function judge(self, s, pass, row, ctx, now)
    local d = s.deals
    if row.pet ~= 0 or instantClass(row.itemId) ~= pass.cat.class then return end
    local bonus = 0
    if row.suffix ~= 0 then
        bonus = whole(ask(self, "ItemSuffixBonus", row.itemId, row.suffix), 1, 2 ^ 31)
        if bonus == nil then return end
    elseif ask(self, "ItemVersionKind", row.itemId) == "versions" then
        return
    end
    if not cachedItem(row.itemId) then
        d.stats.notCached = d.stats.notCached + 1
        return queueAsk(pass, row.itemId)
    end
    local data = dataPrice(row.itemId, nil)
    local figure, proven = figureOf(data, ctx.paid[tostring(row.itemId) .. ":" .. tostring(bonus)])
    if figure == nil or figure <= 0 then return end
    if row.minPrice < 1 or figure - row.minPrice < ctx.least then return end
    if not proven and ctx.spent then
        d.stats.unprovenLeft = d.stats.unprovenLeft + 1
        return
    end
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

-- Milliseconds on the finest clock the client has, or nil.
local function millis()
    local profile = rawget(_G, "debugprofilestop")
    if callable(profile) then
        local ok, value = pcall(profile)
        if ok and type(value) == "number" then return value end
    end
    local precise = rawget(_G, "GetTimePreciseSec")
    if callable(precise) then
        local ok, value = pcall(precise)
        if ok and type(value) == "number" then return value * 1000 end
    end
    return nil
end

-- ── Messages ────────────────────────────────────────────────────────────────

local function issueBrowse(self, s, pass, more, now)
    local shared, ns = D.shared, house()
    local record = shared.open(s, now, { browse = true, more = more, pass = pass,
        line = pass.line })
    local token = record.token
    local query = (not more) and browseQuery(pass.cat) or nil
    if not more then pass.dirty = false end
    shared.stamp(now)
    shared.issuing(true)
    local okCall, id = pcall(self.AHRequest, self, {
        band = "W", family = "buy", browse = true,
        timeout = number(BBB.AHW_ANSWER_TIMEOUT, 3),
        issue = function(request)
            -- The record holds its id before the client call, which can answer inside it.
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
        -- A call the client refused counts toward the refusal stop and the Start's bound.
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

-- An item's data, asked for: counted as a message, since the client asks the server.
local function issueAsk(self, s, pass, itemId, now)
    local request = itemApi("RequestLoadItemDataByID")
    pass.asks = pass.asks + 1
    D.visit.asked[itemId] = true
    D.shared.stamp(now)
    pcall(request, itemId)
    D.shared.bookSent(s, now)
    s.deals.stats.asks = s.deals.stats.asks + 1
end

local function nextAsk(pass)
    if pass.asks >= number(BBB.AHW_DEALS_ASKS, 4) or itemApi("RequestLoadItemDataByID") == nil then
        return nil
    end
    while #pass.askQueue > 0 do
        local id = table.remove(pass.askQueue, 1)
        if not D.visit.asked[id] and not cachedItem(id) then return id end
    end
    return nil
end

-- The lead a confirmed purchase put back, or nil: an unproven one is dropped once the
-- visit's unproven purchase is spent.
local function requeued(self, d)
    local lead = d.requeue
    d.requeue = nil
    if lead ~= nil and (lead.proven or not self:WatchDealsUnprovenSpent()) then return lead end
    return nil
end

local function nextLead(self, s, pass)
    local d = s.deals
    if pass.searched >= number(BBB.AHW_DEALS_CONFIRMS, 6) then return nil end
    while #pass.leads > 0 do
        local lead = table.remove(pass.leads, 1)
        if lead.proven or not self:WatchDealsUnprovenSpent() then
            pass.searched = pass.searched + 1
            return lead
        end
        d.stats.unprovenLeft = d.stats.unprovenLeft + 1
    end
    return nil
end

-- A lead confirmed by Watch's own item search, the variant's exact key.
local function confirm(self, s, lead, now)
    s.deals.stats.searched = s.deals.stats.searched + 1
    return D.shared.sendLine(self, s, { key = "deal:" .. lead.key, itemId = lead.itemId,
        suffix = lead.suffix, rev = 0, qty = 1, wanted = 1, committed = 0, status = "watching",
        neverSent = 0, counted = true, deals = true, lead = lead }, now)
end

-- A lead whose search read no row goes back to the head of its pass, at most twice a
-- pass; it is never recorded as searched.
local function retry(s, lead)
    local pass = s.deals.pass
    if pass == nil or lead.retries >= number(BBB.AHW_DEALS_RETRIES, 2) then return end
    lead.retries = lead.retries + 1
    table.insert(pass.leads, 1, lead)
end

-- Whether the client's browse list is still the one the pass's last page left: no other
-- sender's auction call since that page was answered and, where a browse event not ours
-- was heard since, as long and under the same first key.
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
        -- The house refused the page: a refusal and a sign, and the paging ends.
        D.shared.sign(s, "busy", record, now)
        pass.paging = false
        return
    end
    if not ok or record.unreadable then
        pass.paging = false
        return
    end
    pass.pages = pass.pages + 1
    s.deals.stats.pages = s.deals.stats.pages + 1
    if not record.more then
        pass.list = { length = record.length, first = record.first, at = now }
    elseif pass.list ~= nil then
        pass.list.length, pass.list.at = pass.list.length + record.length, now
    end
    pass.full = record.full == true
    pass.rows, pass.next = record.rows, 1
    record.rows = nil
    if pass.full or pass.pages >= number(BBB.AHW_DEALS_PAGES, 10) then pass.paging = false end
end

local function answerLead(self, s, record, ok, result, now)
    local shared, d = D.shared, s.deals
    local lead = record.line.lead
    paidIndex(self, s)
    if not ok or type(result) ~= "table" or (tonumber(result.rowsRead) or 0) == 0 then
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
    if seen ~= nil and seen.least <= least and seen.price == unit and seen.figure == figure and seen.proven == proven then
        return
    end
    if figure == nil or figure - unit < least
        or (proven ~= true and self:WatchDealsUnprovenSpent()) then
        D.visit.listings[auctionId] = { price = unit, figure = figure, proven = proven, least = least }
        return
    end
    local line = openLine(self, lead, figure, proven, paidAt, least)
    local okTest, prepared = pcall(self.AHBuyRevalidate, self, {
        lane = "local", taskUid = line.key, row = winner, taskRevision = 1, readOnly = true,
    })
    if not okTest or type(prepared) ~= "table" then
        closeLine(line.key)
        d.stats.refused = d.stats.refused + 1
        return
    end
    local quiet = d.firstPassLeft > 0 or record.via == "response" or memory == "alerted"
    if not shared.takeHit(self, s, { line = line, listingKey = listingKey, unit = unit,
        open = true, deal = true, floorKey = lead.key }, result, quiet, now) then
        closeLine(line.key)
        D.visit.keys[lead.key] = nil
        table.insert(s.deals.pass and s.deals.pass.leads or {}, 1, lead)
        return
    end
    d.stats.found = d.stats.found + 1
end

-- ── The browse events ───────────────────────────────────────────────────────

-- A browse event is ours only on a clean cycle: one message sent since our call, no
-- other sender's auction call since, and our browse the one in flight. An event of the
-- kind the call did not ask for (a first page's for a further page) is not its answer.
-- Answers whether it was ours.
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

-- Any other browse event may have moved the client's list: the pass reads it before
-- asking for a further page (`listIntact`).
local function onBrowseEvent(self, event, payload)
    local shared = D.shared
    local s = shared ~= nil and shared.session() or nil
    if s == nil or s.deals == nil then return end
    if not ourBrowseEvent(self, s, event, payload) and s.deals.pass ~= nil then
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
    s.deals = { cats = plan.cats, catIndex = 0, firstPassLeft = #plan.cats, pass = nil,
        requeue = nil, stats = { pages = 0, whole = 0, read = 0, searched = 0, found = 0,
            notCached = 0, unprovenLeft = 0, asks = 0, refused = 0 } }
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

-- Judge the page in hand, a frame budget at a time: true while rows are left to judge,
-- and nothing is sent until they are.
function MODE.work(self, s, now)
    local pass = s.deals.pass
    local rows = pass ~= nil and pass.rows or nil
    if rows == nil then return false end
    local limit = math.max(1, math.floor(number(BBB.AHC_ROWS_PER_TURN, 500)))
    local budget = number(BBB.AHC_WORK_BUDGET_MS, 2)
    local ctx = { least = self:WatchDealsMinProfit(), spent = self:WatchDealsUnprovenSpent(),
        paid = paidIndex(self, s) }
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
-- pages, an item-data ask, the best lead's search; else the pass ends and the next ticked
-- category's begins.
function MODE.next(self, s, now)
    local d = s.deals
    for _ = 1, #d.cats + 1 do
        local pass = d.pass or beginPass(d)
        if pass.rows ~= nil then return end
        local lead = requeued(self, d)
        if lead ~= nil then return confirm(self, s, lead, now) end
        if pass.paging and pass.line.out == nil then
            -- A list another sender replaced is never paged: the category starts again.
            if pass.list ~= nil and not listIntact(pass) then pass.list = nil end
            return issueBrowse(self, s, pass, pass.list ~= nil, now)
        end
        pass.paging = false
        local id = nextAsk(pass)
        if id ~= nil then return issueAsk(self, s, pass, id, now) end
        lead = nextLead(self, s, pass)
        if lead ~= nil then return confirm(self, s, lead, now) end
        endPass(d, pass)
    end
end

function MODE.answer(self, s, record, ok, result, _, now)
    if record.browse then return answerPage(s, record, ok, now) end
    return answerLead(self, s, record, ok, result, now)
end

function MODE.hitEnded(_, _, hit)
    local line = D.lines[hit.line.key]
    if line ~= nil and line.state ~= "unconfirmed" then closeLine(line.key) end
end

-- A purchase over a deal settled: true where `uid` is a deal this visit opened, its line
-- standing or not. A purchase that may have gone through spends the visit's unproven one.
function MODE.settled(_, uid, kind, count)
    local line, opened = D.lines[uid], D.visit.opened[uid]
    if line == nil and opened == nil then return false end
    if (kind == "confirmed" or kind == "unknown") and line == nil then
        if opened ~= true then D.visit.unproven[uid] = kind end
        bump()
    elseif kind == "confirmed" or kind == "unknown" then
        if line.deal.proven ~= true then D.visit.unproven[uid] = kind end
        line.bought = math.min(line.qty, line.bought + math.max(1, tonumber(count) or 1))
        line.remaining = 0
        line.state = kind == "unknown" and "unconfirmed" or "bought"
        if kind == "confirmed" then
            local lead = line.deal.lead
            D.visit.keys[lead.key] = nil
            local shared = D.shared
            local s = shared ~= nil and shared.session() or nil
            if shared ~= nil then shared.forgetFloor(lead.key) end
            if s ~= nil and s.deals ~= nil then s.deals.requeue = lead end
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
    out.categories = #d.cats
    out.firstPassLeft = d.firstPassLeft
    local pass = d.pass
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
    if stats.notCached > 0 or stats.unprovenLeft > 0 then
        out[#out + 1] = BBB.FormatLabel("CMD_WATCH_DEALS_PASSED",
            "Items skipped: %d not loaded yet, and %d with an unconfirmed vendor price, since you"
                .. " can buy only one per visit.",
            stats.notCached, stats.unprovenLeft)
    end
    out[#out + 1] = BBB.FormatLabel("CMD_WATCH_DEALS_ASKS",
        "Item-data asks: %d. Item-key reads counted: %d.", stats.asks,
        tonumber(state.stats.keyReads) or 0)
    return out
end

BBB._watchModes = BBB._watchModes or {}
BBB._watchModes.deals = MODE

-- ── Public ──────────────────────────────────────────────────────────────────

--- Whether Watch offers Deals here and now: WoW Forever's modern house, the dock as the
--- pane inside the house's own window, every client call it makes, and one of its two
--- categories in the client's tree.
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

--- The mode a Start runs: "deals" where the player chose it and Deals is offered, else
--- "list" (the stored choice is kept for the pane).
function BBB:WatchMode()
    if not self:WatchDealsOffered() then return "list" end
    local db = self.db
    local ok, mode = pcall(function() return db.profile.watch.mode end)
    if ok and mode == "deals" then return "deals" end
    return "list"
end

--- Choose the mode: true, or nil, the refusal word (`invalid`, `fixed` while Watch runs,
--- `unreadable`) and its sentence. A Watch item left selected is let go.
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

--- The categories Deals offers, in the client's order, as `{ id, name, on }`.
function BBB:WatchDealsCategories()
    local out = {}
    for i, cat in ipairs(categories(self)) do out[i] = { id = cat.id, name = cat.name, on = cat.on } end
    return out
end

--- Tick or untick a category (`weapons`, `armor`): true, or nil, the word and its sentence.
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

--- The minimum profit a deal needs, in copper: the player's where readable and valid, the
--- shipped default otherwise. Answers `copper, isDefault`.
function BBB:WatchDealsMinProfit()
    local value = storedField(dealsCells(self), "minProfit")
    if profitValid(value) then return value, false end
    return number(BBB.AHW_DEALS_MIN_PROFIT_DEFAULT, 1000), true
end

function BBB:WatchDealsMinProfitDefault()
    return number(BBB.AHW_DEALS_MIN_PROFIT_DEFAULT, 1000)
end

--- Set the minimum profit (a whole number of copper from 1 to the ceiling): true, or nil,
--- the word (`invalid`, `unreadable`) and its sentence. Refused rather than clamped.
function BBB:SetWatchDealsMinProfit(copper)
    if not profitValid(copper) then return nil, "invalid", REFUSAL.invalid() end
    local cells = writableCells(self)
    if cells == nil or not pcall(function() cells.minProfit = copper end) then
        return nil, "unreadable", REFUSAL.unreadable()
    end
    changed(self, "watch.deals.profit")
    return true
end

--- Put the minimum profit back to the shipped default: true, or false where the store
--- cannot be read.
function BBB:ResetWatchDealsMinProfit()
    local cells, broken = dealsCells(self)
    if broken then return false end
    if cells ~= nil and not pcall(function() cells.minProfit = nil end) then return false end
    changed(self, "watch.deals.profit")
    return true
end

--- Whether this visit's one purchase of an item no sale of the player's has proven is
--- spent: from the press on, whatever became of the deal's line since.
function BBB:WatchDealsUnprovenSpent()
    return next(D.visit.unproven) ~= nil
end

--- The buy lane's press over the unproven deal `uid`, inside its own click and before its
--- bid is sent: the visit's one purchase of such an item is spent from here on. Answers
--- true once recorded.
function BBB:WatchDealUnprovenPressed(uid)
    if type(uid) ~= "string" or uid == "" then return false end
    if D.visit.unproven[uid] == nil then D.visit.unproven[uid] = "pressed" end
    bump()
    return true
end

--- A press over `uid` that bought nothing (no message went out, the game refused the call,
--- or a failure the game reported stood through its late watch): what it spent goes back.
--- A purchase that may have happened never does. Answers whether anything went back.
function BBB:WatchDealUnprovenReleased(uid)
    if D.visit.unproven[uid] ~= "pressed" then return false end
    D.visit.unproven[uid] = nil
    bump()
    return true
end

--- What a vendor pays for one of `itemId` (its version `bonus`, 0 for none), with `link`
--- the listing's own where known: the lower of what a merchant last paid this character for
--- that exact item and the item data's figure, proven; the item data's alone, unproven; or
--- nil while the client does not hold the item's data. Answers `copper, proven, paidAt`.
function BBB:WatchDealVendorUnit(itemId, link, bonus)
    local id = whole(itemId, 1, 2 ^ 31)
    if id == nil then return nil end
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
--- of a list line, with `deal` (`figure`, `proven`, `paidAt`, `bonus`, `minProfit`,
--- `foundAt`), or nil. Session memory: it lives while its hit stands or its purchase is
--- unsettled.
function BBB:WatchDealLine(key)
    if key == nil then key = D.current end
    return copyLine(key ~= nil and D.lines[key] or nil)
end

--- Moves whenever a deal line opens, changes or closes.
function BBB:WatchDealGeneration()
    return D.generation
end

--- A purchase over the deal line `uid` the player made in the house's own window.
function BBB:WatchDealBought(uid, count)
    return MODE.settled(self, uid, "confirmed", count)
end
