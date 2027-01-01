-- UI/HouseFeeds.lua — the auction house's Deals and Upgrades tabs (Retail and WoW Forever):
-- finds what is for sale that is worth buying, holds each row as a line in memory (ShoppingLists.lua), judges what
-- the house answers for one, and draws the header, the rows and the figures beside the listings.
-- UI/ShoppingFrames.lua builds the tabs; UI/Shopping.lua reads, walks and buys their rows as a list's. It names no
-- price reader: the deals are the Market model's, handed over by UI/MarketFrames.lua, the upgrades each game's own.

local _, BBB = ...

local UI = BBB.UI

-- One switch a tab, asked as the auction house's row of tabs is built: with it off the house and Settings stand as
-- if that tab did not exist.
BBB.HOUSE_DEALS_TAB_ENABLED = BBB.HOUSE_DEALS_TAB_ENABLED ~= false
BBB.HOUSE_UPGRADES_TAB_ENABLED = BBB.HOUSE_UPGRADES_TAB_ENABLED ~= false

-- Captured as a FUNCTION, resolved as a string at call time.
local label = BBB.LocaleLabel

-- Shopping's shared names, read here before UI/ShoppingFrames.lua takes them off BBB.
local shopping = BBB._shoppingShared
if type(UI) ~= "table" or type(shopping) ~= "table" then return end
local own, call, ask, themeSpace = shopping.own, shopping.call, shopping.ask, shopping.themeSpace
local setShown, shownFlag, clearLabel = shopping.setShown, shopping.shownFlag, shopping.clearLabel

-- The marks one line of `global.houseMarks` holds, more than a player makes while the listings put away can stand; how
-- many all its lines hold together; and how many lines there are.
local HOUSE_MARKS_MAX = 500
local HOUSE_MARKS_TOTAL = 4000
local HOUSE_MARK_LINES_MAX = 40
-- The most rows a tab holds at once: of more, the best by the column it is sorted by.
local HOUSE_ROWS_MAX = 240

local H = {}            -- this file's functions and state
local TEXT = {}         -- every string, as a resolver holding its literal key and fallback
local market, draw      -- the Market's model, and what draws a deal's row

-- ── Words ───────────────────────────────────────────────────────────────────

function TEXT.gone(name) return BBB.FormatLabel("HOUSE_LEFT_GONE", "%s is gone.", name) end
function TEXT.less(name) return BBB.FormatLabel("HOUSE_LEFT_LESS", "%s is no longer a deal.", name) end
TEXT.bought = function() return label("SHOP_STATUS_BOUGHT", "Bought") end
TEXT.unconfirmed = function() return label("SHOP_STATUS_UNCONFIRMED", "Not confirmed") end
TEXT.dismiss = function() return label("HOUSE_NOT_THIS_HINT", "Hidden until it gets cheaper.") end
TEXT.minimum = function() return label("SHOP_DEALS_PROFIT", "Minimum profit") end
TEXT.neutralTitle = function() return label("UI_DOCK_SCAN_STATE_NEUTRAL", "Neutral auction house") end
TEXT.dealsNeutral = function()
    return label("HOUSE_DEALS_NEUTRAL", "Deals are only listed at your faction's auction house.")
end
TEXT.unnamed = function()
    return label("SCANMSG_UNIDENTIFIED_HOUSE", "Can't tell which auction house this is. Use your faction's.")
end
TEXT.staleTitle = function() return label("MARKET_DEALS_STALE_TITLE", "No fresh deals") end
TEXT.stale = function() return label("MARKET_DEALS_STALE", "Deals need listings from the last hour.") end
TEXT.scanNow = function() return label("UI_DOCK_SCAN_NOW", "Scan now") end
TEXT.profit = function() return label("SHOP_DEALS_PROFIT_ROW", "Profit") end
TEXT.profitOf = function(count) return BBB.FormatLabel("HOUSE_DEAL_PROFIT_OF", "Profit on %d", count) end
TEXT.vendor = function() return label("SHOP_DEALS_VENDOR", "Vendor pays") end
TEXT.vendorData = function() return label("SHOP_DEALS_VENDOR_DATA", "The game's own figure.") end
TEXT.materials = function() return label("MARKET_DEAL_MATERIALS", "Materials") end
TEXT.buyout = function() return label("SHOP_LOWEST_BUYOUT", "Min buyout") end

-- ── Small layout ────────────────────────────────────────────────────────────

local function textWidth(region)
    if type(region) ~= "table" then return 0 end
    local ok, width = pcall(UI.TextWidth, region, 0)
    return ok and tonumber(width) or 0
end

local function pin(region, point, to, relative, x, y)
    call(region, "ClearAllPoints")
    call(region, "SetPoint", point, to, relative, x, y)
end

local function box(region, to, x, y, width, height)
    pin(region, "TOPLEFT", to, "TOPLEFT", x, -y)
    call(region, "SetWidth", math.max(1, width))
    call(region, "SetHeight", math.max(1, height))
end

local function whole(value)
    value = tonumber(BBB.PlainValue(value))
    if value == nil or value ~= value or value < 1 or value ~= math.floor(value) then return nil end
    return value
end

local function serverNow() return whole((ask("ServerNow"))) or 0 end

-- Whether the prices held, which are the player's own house's, are not known to be this one's: at a goblin house,
-- and at one the addon cannot name until an auction of theirs shows that it is theirs (AHPost.lua).
function H.away()
    return ask("IsNeutralAuctionHouse") == true or ask("AHPostAwayHouse") == true
end

-- Runs `fn` at each of the client's `events`, those it does not know left out.
function H.ear(events, fn)
    local ear = _G.CreateFrame("Frame")
    for _, event in ipairs(events) do pcall(ear.RegisterEvent, ear, event) end
    ear:SetScript("OnEvent", fn)
end

-- ── A feed ──────────────────────────────────────────────────────────────────
--
-- What a tab offers, as UI/Shopping.lua asks it (`own.feeds`). `offers` are its rows as drawn (`held` the same by `id`),
-- each `{ id, key, itemId, suffix, qty, row, live, total, gone }`: `id` the item and version, `key` its held line, `row`
-- what it was listed at, `live` that as the house last answered, `total` what the press would pay then, `gone` why
-- nothing of it is left. A tab says how its rows are found (`find`), what a line asks for (`terms`), what an answer leaves
-- of it (`judge`), the line of its marks (`scope`), which offers stay (`keeps`) or come up by themselves (`leads`), and
-- what follows its showing (`shown`), a bid (`paying`) and a purchase (`onBought`), marked where it `remembers`.

local FEED = {}
FEED.__index = FEED

FEED.lessWords = TEXT.less

function H.newFeed(spec)
    spec.offers, spec.readGone, spec.sighted, spec.owed, spec.widths = {}, {}, false, false, {}
    spec.held, spec.marked, spec.paid, spec.unsettled = {}, {}, {}, {}
    own.feeds[#own.feeds + 1] = setmetatable(spec, FEED)
    return spec
end

-- The offer's figures as they stand: what the house answered, else what it was listed at.
local function figures(offer) return offer.live or offer.row end

function H.nameOf(offer) return (own.versionName(offer.itemId, offer.suffix, offer.retailKey)) end

local function versionKey(itemId, suffix) return ("%d:%s"):format(itemId, suffix or "") end

-- The purchases of these tabs' rows not confirmed yet at this market: the key of the line each was made over, by
-- item and version. A line of an earlier session too: its key says its version.
function H.unconfirmed()
    local out = {}
    for _, held in ipairs(ask("AHBuyPending", { market = true }) or {}) do
        local suffix = type(held.taskUid) == "string" and held.taskUid:match("^H%d+%-%d+%-?(%d*)$") or nil
        if suffix == nil and type(held.taskUid) == "string" and type(BBB.RetailVariantItemId) == "function" then
            local key = held.taskUid:match("^H%d+%-%d+%-([gp]:[%d:]+)$")
            if key and BBB.RetailVariantItemId(key) == held.itemId then suffix = key end
        end
        if suffix ~= nil and tonumber(held.itemId) ~= nil then
            out[versionKey(held.itemId, suffix)] = held.taskUid
        end
    end
    return out
end

-- One row's line held, or its terms moved where the row's did; nil for a row no line can hold, and for one of an
-- item whose purchase over another row, the other tab's, is not confirmed: nothing buys that item again.
function FEED:hold(offer, row)
    local qty, cap, suffix, retailKey = self:terms(row)
    if qty == nil then return nil end
    retailKey = retailKey or row.retailKey
    local waits = self.unsettled[versionKey(offer.itemId, retailKey or suffix)]
    if waits ~= nil and waits ~= offer.key and (offer.key ~= nil or ask("ShoppingLocalLine", waits) ~= nil) then
        return nil
    end
    if offer.key == nil then
        offer.suffix, offer.retailKey = suffix, retailKey
        offer.key = BBB:ShoppingHoldLine({ itemId = offer.itemId, qty = qty, capCopper = cap, suffix = suffix,
            retailKey = retailKey, origin = self.origin, key = waits })
        if offer.key == nil then return nil end
    elseif not offer.bought then
        BBB:ShoppingHeldTerms(offer.key, qty, cap)
    end
    -- An answer of the house stands over what was held before it. A price held since takes it back, and where it is
    -- another price the row is read again before a press stands over it.
    if offer.readAt ~= nil and (self:readAt(row) > offer.readAt or not BBB:HasPassed(offer.readAt)) then
        local same = offer.live ~= nil and offer.live.buyout == row.buyout
        offer.live, offer.total, offer.gone, offer.readAt = nil, nil, nil, nil
        if not same then own.readAnew(offer.key) end
    end
    offer.row, offer.qty = row, qty
    return offer
end

-- Whether `row`, the item and version `id`, is kept out: the player let it go (`hides`), bought it, or the house left
-- nothing of it, and its price was not held since.
function FEED:away(id, row)
    local offer, left, mark, at = self.held[id], self.readGone[id], self.marked[id], self:readAt(row)
    local paid = self.paid[id]
    local passed = offer ~= nil and offer.passed == true
        or mark ~= nil and (row.buyout >= mark.value or at <= mark.at and BBB:HasPassed(mark.at))
    self.hides = self.hides or passed
    return passed or left ~= nil and at <= left and BBB:HasPassed(left)
        or paid ~= nil and at <= paid.value and BBB:HasPassed(paid.value)
end

-- The rows as they are found now. A row listed already keeps its line. What was bought here, and the row
-- picked, stand until the house closes or the player moves on.
function FEED:refill()
    self.elsewhere = H.away()
    -- A purchase under way was armed over the lines as they stand.
    if own.purchaseAfoot() then
        self.late = true
        return
    end
    self.late, self.unsettled = nil, H.unconfirmed()
    local was, now, offers = {}, {}, {}
    for _, offer in ipairs(self.offers) do
        if self:keeps(offer) then was[offer.id] = offer end
    end
    local marks, paid = H.marks(self:scope()), H.marks("bought " .. self:scope())
    self.held, self.marked, self.paid, self.hides = was, marks.of, paid.of, false
    local rows = self:find()
    self.cut = #rows > HOUSE_ROWS_MAX
    if self.cut then rows = self:best(rows, #marks.list + #paid.list) end
    for _, row in ipairs(rows) do
        if #offers >= HOUSE_ROWS_MAX then break end
        local id = self:idOf(row)
        local offer = was[id] or self:newOffer(id, row)
        if now[id] == nil and not self:away(id, row) and self:hold(offer, row) ~= nil then
            now[id], offers[#offers + 1] = offer, offer
            self:onHeld(offer)
        end
    end
    for _, offer in ipairs(self.offers) do
        if now[offer.id] ~= offer then
            if own.pendingUids[offer.key] or now[offer.id] == nil and self:keeps(offer)
                and (offer.bought or offer.key == own.selectedUid()) then
                offers[#offers + 1] = offer
                now[offer.id] = now[offer.id] or offer
            else
                BBB:ShoppingHeldRelease(offer.key)
            end
        end
    end
    self.offers, self.held = offers, now
    self:order()
    own.forgetRows()
    own.judgeAgain(self)
end

-- Of `rows`, more than the tab holds, those that come first in its order, enough for the ones it leaves out as
-- well (`marked` of them, and what the house left nothing of). Kept while the model's rows (`gen`) and the order
-- stand.
function FEED:best(rows, marked)
    local need, kept = HOUSE_ROWS_MAX + marked, self.kept
    for _ in pairs(self.readGone) do need = need + 1 end
    if kept ~= nil and self.gen ~= nil and kept.gen == self.gen and kept.key == self.sortKey
        and kept.dir == self.sortDir and kept.room >= need then
        return kept.rows
    end
    local room, best = need + 100, {}
    for _, row in ipairs(rows) do
        if best[room] == nil or self:before(row, best[room]) then
            local low, high = 1, #best + 1
            while low < high do
                local mid = math.floor((low + high) / 2)
                if self:before(row, best[mid]) then high = mid else low = mid + 1 end
            end
            table.insert(best, low, row)
            best[room + 1] = nil
        end
    end
    self.kept = { gen = self.gen, key = self.sortKey, dir = self.sortDir, room = room, rows = best }
    return best
end

function FEED:newOffer(id, row) return { id = id, itemId = row.itemId } end

function FEED:order()
    table.sort(self.offers, function(a, b) return self:before(a.row, b.row) end)
end

-- What the press over an offer would cost at the figures it stands at.
function FEED:cost(offer)
    return offer.total or (figures(offer).buyout * offer.qty)
end

-- Whether the walk may bring the row up: its offer still stands and the player's gold covers it.
function FEED:stands(task)
    local offer = task.offer
    if offer.retailKey or offer.gone ~= nil or offer.passed or not self:leads(offer) then return false end
    local purse = own.purse()
    return purse == nil or self:cost(offer) <= purse
end

-- The row the tab opens on: the first the player's gold covers, else the first there is.
function FEED:first()
    local spare = nil
    for _, task in ipairs(own.rowsBeside({ feed = self })) do
        if own.walkable(task) then return task.taskUid end
        if not task.offer.retailKey and spare == nil and task.offer.gone == nil and not own.boughtOut(task) and self:leads(task.offer) then
            spare = task.taskUid
        end
    end
    return spare
end

function FEED:ready() return self.offers[1] ~= nil and self.settled == true end

-- An answer that left nothing of the row: held out of the list until a newer price is held for it.
function FEED:lose(offer, why)
    offer.gone, offer.live, offer.total = why, nil, nil
    self.readGone[offer.id] = offer.readAt
    return why
end

-- Why an answer with nothing for sale to a press left nothing: nobody lists it, or only dearer than
-- the row's line pays. nil where the search read only part.
function FEED:emptied(offer, result)
    if type(result) ~= "table" then return nil end
    if type(result.overCap) == "table" and result.overCap[1] ~= nil then return self:lose(offer, "less") end
    if result.soldOut == true then return self:lose(offer, "gone") end
    return nil
end

-- Why a row is no more what it was, on the row, in the pane and on the greyed press: a key and its English.
FEED.REASONS = { gone = { key = "SHOP_STATUS_NONE_LISTED", fallback = "Nothing listed" },
    less = { key = "MARKET_SHOP_GONE", fallback = "No longer a deal." } }

function FEED:words(why)
    local reason = self.REASONS[why]
    return function() return label(reason.key, reason.fallback) end
end

-- What the bar says over the next row of one the walk passed; nil for one whose answer left it on offer, as where
-- its only listing is the player's own.
function FEED:leaves(task)
    local offer = task.offer
    local name, why = H.nameOf(offer), offer.gone
    if why == nil then return nil end
    self:passed()
    return function() return why == "less" and self.lessWords(name) or TEXT.gone(name) end
end

-- What a row passed had hidden is listed before the next is picked, and the row goes once it is not the one picked.
function FEED:passed()
    self:refill()
    self.late = true
end

function FEED:dismiss(task)
    task.offer.passed = true
    H.mark(self:scope(), task.offer.id, figures(task.offer).buyout)
end

function FEED:dismissHint() return TEXT.dismiss() end

-- The house closed: a deal bought is listed again once a newer price is held for it.
function FEED:closed()
    for _, offer in ipairs(self.offers) do
        if offer.bought and not self.remembers then self.readGone[offer.id] = serverNow() end
        BBB:ShoppingHeldRelease(offer.key)
    end
    self.offers, self.held, self.sighted, self.owed, self.widths, self.kept = {}, {}, false, false, {}, nil
    for _, column in ipairs(self.base or {}) do column.hold = self.widths end
    self.longest = nil
    own.forgetRows()
end

-- What it lists or says moved: drawn on the next frame, or by the showing under way.
function FEED:moved()
    if not self.sighted then return end
    self:refill()
    if not self.showing then own.scheduleRefresh() end
end

-- The rows as UI/Shopping.lua's tasks, for the list; called at every repaint.
function FEED:provide(tasks)
    -- A purchase that is not confirmed, or that the player says was none, moves the other rows.
    local open = 0
    for _, offer in ipairs(self.offers) do open = open + (own.pendingUids[offer.key] and 1 or 0) end
    if open ~= (self.open or 0) then self.open, self.late = open, true end
    -- So does whose house it is, which can show while the tab is open.
    if self.sighted and H.away() ~= self.elsewhere then
        self:shown(true)
        self.late = true
    end
    if self.late and not own.purchaseAfoot() then
        self:refill()
        tasks = own.rowsBeside({ feed = self })
        if self.owed then own.scheduleRefresh() end
    end
    self:countAges()
    local provider = self.provider
    if provider == nil then return end
    provider.rows, provider.indexOf = tasks, {}
    for index, task in ipairs(tasks) do provider.indexOf[task.taskUid] = index end
end

-- The rows' ages count in minutes, and no event says that one passed, so in sight they are drawn anew each minute: half
-- a second late, since the server's clock counts whole ones, and never by a timer that runs before its time.
function FEED:countAges()
    if self.counts or not self.sighted or self.offers[1] == nil then return end
    local due = serverNow() + 60
    self.counts = BBB.ClientAfter(60.5, function()
        self.counts = nil
        if self.sighted and serverNow() >= due then own.scheduleRefresh() end
    end)
end

-- The walk goes on from a row bought.
function FEED:took() self:refill() end

-- Inside the click, before the row is judged: what is typed over the list and not entered yet is taken; the reason
-- where it cannot be, which stops the press.
function FEED:typed() end

function FEED:onHeld() end

-- ── The list's rows ─────────────────────────────────────────────────────────

-- The largest sum the rows hold in a column, which it is made as wide as.
function FEED:most(key)
    return function()
        local most = nil
        for _, offer in ipairs(self.offers) do
            local copper = tonumber(figures(offer)[key])
            if copper ~= nil and (most == nil or copper > most) then most = copper end
        end
        return most
    end
end

-- The tab's own copy of its columns: a sum's column as wide as its rows need and no narrower again in the visit,
-- and the last (`gives`) gone where the item's name would be cut for it.
function FEED:ownColumns(columns)
    local out = {}
    for i, column in ipairs(columns) do
        out[i] = { hold = self.widths }
        for key, value in pairs(column) do out[i][key] = value end
        if column.cell == "money" then out[i].figures = self:most(column.key) end
        if column.key == self.gives then out[i].dropOrder = 1 end
    end
    return out
end

function FEED.newProvider(feed, columns, sort)
    columns = feed:ownColumns(columns)
    feed.base = columns
    local p = { columns = columns, cache = UI.RowCache(columns), rows = {}, indexOf = {}, itemSet = {},
        defaultSort = sort, firstSort = { profit = "desc", percent = "desc", gain = "desc" },
        hoverHeadKeys = { item = true } }
    function p:count() return #self.rows end
    function p:idFor(index) return self.rows[index] and self.rows[index].taskUid or nil end
    function p:indexOfId(id) return self.indexOf[id] end
    -- Asked again at every repaint for the order that already stands.
    function p:sort(key, dir)
        dir = dir == "asc" and "asc" or "desc"
        if not feed:sortable(key) then return false end
        if feed.sortKey == key and feed.sortDir == dir then return true end
        feed.sortKey, feed.sortDir = key, dir
        if feed.cut then feed:refill() end
        feed:order()
        own.forgetRows()
        feed:provide(own.rowsBeside({ feed = feed }))
        return true
    end
    function p:bind(row, index)
        local task = self.rows[index]
        if task ~= nil and type(row.cells) == "table" then feed:drawRow(row, task) end
    end
    function p:hoverLines(id, _, write)
        local task = self.rows[self.indexOf[id] or 0]
        if task ~= nil and type(write) == "table" then feed:hover(task.offer, write) end
    end
    feed.provider = p
    return p
end

-- What became of a row, in the place of its second line's own words; nil while it is on offer.
function FEED:wordOf(task)
    if own.pendingUids[task.taskUid] then return TEXT.unconfirmed() end
    if task.offer.bought then return TEXT.bought() end
    if task.offer.gone ~= nil then return self:words(task.offer.gone)() end
    return nil
end

-- ── The name comes first ────────────────────────────────────────────────────
--
-- The item's column is as wide as the longest name the rows held this visit: the last column (`gives`) goes before
-- one is cut, then the icon beside it (a column's `want`, UI/List.lua), and where a version's whole name has no
-- room even so its suffix leads the row's second line (`fold`). Held for the visit, so a row that goes moves nothing.

local function wideIn(probe, words)
    probe:SetUntrusted(words)
    return textWidth(probe)
end

-- Whether `name`, a row's as own.versionName has it, is the one it will keep: the client says an item's only once it
-- has loaded it, and a saved one lacks the version's words.
local function nameStands(offer, name)
    if (offer.suffix or 0) > 0 then return ask("ItemVersionName", offer.itemId, offer.suffix) ~= nil end
    return name:sub(1, 1) ~= "#"
end

-- The longest whole name of the visit and the longest without its suffix, each `{ words, wide }`. Every row is
-- measured until its name stands, and anew where the text size moved.
function FEED:measureNames(view)
    local probe = own.nameProbe(view)
    if not probe then return nil end
    local unit, longest = wideIn(probe, "Mg"), self.longest
    if longest == nil or longest.unit ~= unit then
        longest = { unit = unit, read = {}, whole = { words = "", wide = 0 }, head = { words = "", wide = 0 } }
        self.longest = longest
    end
    for _, offer in ipairs(self.offers) do
        if not longest.read[offer.id] then
            local name, tail = own.versionName(offer.itemId, offer.suffix, offer.retailKey)
            longest.read[offer.id] = nameStands(offer, name)
            for key, words in pairs({ whole = name, head = tail and name:sub(1, #name - #tail) or name }) do
                local width = wideIn(probe, words)
                if width > longest[key].wide then longest[key] = { words = words, wide = width } end
            end
        end
    end
    clearLabel(probe)
    return longest
end

-- The tab's columns with the item's, its first, floored to hold `name` beside its icon, but never past `most`.
function FEED:columnsFor(name, most)
    local out, item = {}, { want = name.words }
    for i, column in ipairs(self.base) do out[i] = column end
    for key, value in pairs(out[1]) do item[key] = value end
    item.minWidth = math.max(item.minWidth, math.min(math.ceil(name.wide) + self.inset + 1, math.floor(most)))
    out[1] = item
    return out
end

-- After a layout: the columns the names need at the list's width, and what the detail says of the one that went.
function FEED:laidOut(view)
    local list, provider, longest = view.list, self.provider, self:measureNames(view)
    local width = tonumber(call(list, "LaidWidth"))
    if longest == nil or longest.whole.wide <= 0 or width == nil or width <= 0 then return end
    local fitted = self.fitted
    if fitted == nil or fitted.width ~= width or fitted.whole ~= longest.whole or fitted.head ~= longest.head
        or fitted.item ~= call(list, "ColumnWidth", "item") then
        local row, kept = call(list, "RowAt", 1), {}
        -- What the icon takes, though it yields to the names just now.
        self.inset = math.max(self.inset or 0, tonumber(call(row and row.cells and row.cells.item, "NameInset")) or 20)
        for _, column in ipairs(self.base) do
            if column.key ~= self.gives then kept[#kept + 1] = column end
        end
        local most = width - (tonumber(UI.ListDeclaredWidth(kept, list, true)) or width) + self.base[1].minWidth
        provider.columns = self:columnsFor(longest.whole, most)
        local _, wide = UI.ListShownFor(list, provider.columns)
        self.fold = longest.head.wide < longest.whole.wide and wide ~= nil
            and (wide.item or 0) + 0.5 < longest.whole.wide
        if self.fold then provider.columns = self:columnsFor(longest.head, most) end
        call(list, "SetProvider", provider)
        self.fitted = { width = width, whole = longest.whole, head = longest.head,
            item = call(list, "ColumnWidth", "item") }
    end
    local dropped = call(list, "ColumnShown", self.gives) == false
    if dropped ~= (self.dropped == true) then
        self.dropped = dropped
        own.scheduleRefresh()
    end
end

-- The head of the column the list had no room for, which the detail says instead.
function FEED:givesHead()
    for _, column in ipairs(self.base) do
        if column.key == self.gives then return label(column.titleKey, column.titleFallback) end
    end
end

-- A row's second line: a version's suffix that its first had no room for (`below`), then `said`.
function H.under(below, said)
    if below == nil then return said or "" end
    return H.join(below, said) or below
end

-- ── The figures beside the listings ─────────────────────────────────────────
--
-- In the place of a list line's editor: a word and what it speaks of a row, as Watch draws a deal: a
-- sum, words of up to two lines, or an item, with its source and age on its hover.

H.LINES = 4
H.LINE_HEIGHT = 20

function FEED:buildBlock(detail, row, block)
    detail._feed, detail.feedBlock = self, row
    if row == nil then return end
    block:Add(row, { measure = true })
    row.lines = {}
    for index = 1, H.LINES do
        local line = {
            words = UI.Label(row, { font = "small", color = "text.mid" }),
            money = UI.MoneyText(row, { mode = "table", justify = "LEFT", pad = false }),
            text = UI.TextBlock(row, { maxLines = 2, font = "body", color = "text.hi" }),
            cell = self.wears and index == 1 and UI.ItemCell(row, { height = H.LINE_HEIGHT, size = 16 }) or nil,
            hover = UI.Frame(row, {}),
        }
        if line.hover ~= nil and type(UI.AttachTooltip) == "function" then
            UI.AttachTooltip(line.hover, { bodyFn = function() return line.source and line.source() or nil end })
        end
        row.lines[index] = line
        row["line" .. index], row["words" .. index] = line.hover, line.text
        row.worn = row.worn or line.cell
    end
    call(row, "Hide")
end

-- The block's rows for `task`, or put away for none: `self:facts(offer)` answers each as
-- `{ words, copper | text | item, source }`.
function FEED:paintBlock(detail, task)
    local row = detail.feedBlock
    if row == nil then return end
    local facts = task ~= nil and self:facts(task.offer) or {}
    for index, line in ipairs(row.lines) do
        local fact = facts[index]
        line.on, line.source = fact ~= nil, fact and fact.source or nil
        if fact ~= nil then
            line.words:SetResolver(fact.words)
        else
            clearLabel(line.words)
        end
        if fact ~= nil and fact.copper ~= nil then
            line.money:SetSignedCopper(fact.copper)
        else
            clearLabel(line.money)
        end
        if fact ~= nil and fact.text ~= nil then line.text:SetUntrusted(fact.text) else line.text:Clear() end
        if fact ~= nil and fact.item ~= nil and line.cell ~= nil then fact.item(line.cell) end
        setShown(line.words, line.on)
        setShown(line.money, line.on and fact.copper ~= nil)
        setShown(line.text, line.on and fact.text ~= nil)
        setShown(line.cell, line.on and fact.item ~= nil)
        setShown(line.hover, line.on and line.source ~= nil)
    end
    setShown(row, #facts > 0)
end

function FEED:layoutBlock(detail, width)
    local row = detail.feedBlock
    if row == nil or not shownFlag(row) then return end
    local column, y, height = 0, 0, H.LINE_HEIGHT
    for _, line in ipairs(row.lines) do
        if line.on then
            column = math.max(column, textWidth(line.words))
            height = math.max(height, math.ceil(UI.TextHeight(line.words, 0)))
        end
    end
    column = math.min(math.ceil(column) + themeSpace("md", 8), math.floor(width / 2))
    for _, line in ipairs(row.lines) do
        if line.on then
            local room, tall = math.max(1, width - column), height
            local mid = -(y + math.floor(height / 2))
            pin(line.words, "LEFT", row, "TOPLEFT", 0, mid)
            pin(line.money, "LEFT", row, "TOPLEFT", column, mid)
            if line.cell ~= nil then
                box(line.cell, row, column, y, room, height)
            end
            if shownFlag(line.text) then
                line.text:SetTextWidth(room)
                local words = line.text:ContentHeight() or 0
                -- Words of one line stand on the row's own; a second one makes it taller.
                local top = math.max(0, math.floor((height - UI.TextHeight(line.words, 0)) / 2))
                box(line.text, row, column, y + top, room, words)
                tall = math.max(height, math.ceil(words) + 2 * top)
            end
            box(line.hover, row, 0, y, math.min(width, column + math.max(textWidth(line.money),
                shownFlag(line.text) and textWidth(line.text.text) or 0)), tall)
            y = y + tall
        end
    end
    row._shopHeight = y
    call(row, "SetHeight", math.max(1, y))
end

-- ── What is kept for the next visit ─────────────────────────────────────────
--
-- `global.houseMarks`: a line of text for each auction house (Deals) and character (Upgrades), its newest
-- mark last, each `<item and version>=<figure>@<when>`. "deals" and "upgrades" hold what the player said Not
-- this one to, at its min buyout then: it stays away until a price read later is lower. "bought" holds
-- what was bought for a character, by its slot and a hundred for each copy it wore already, or of a
-- house's deals, by when the money went out (`paid`); "sent" the same, the key of its line before the
-- item, until the purchase is booked: that can be after the house closed or in a later session.

H.lines = {}

local function readMarks(text)
    local held = { text = text, list = {}, of = {} }
    for id, value, at in text:gmatch("([gp%d:%-]+)=(%d+)@(%d+)") do
        if held.of[id] == nil then
            local mark = { id = id, value = tonumber(value), at = tonumber(at) }
            held.list[#held.list + 1], held.of[id] = mark, mark
        end
    end
    return held
end

-- One line's marks, `{ list = { { id, value, at } }, of = { [id] = mark } }`: read only.
function H.marks(scope)
    local ok, map = pcall(function() return BBB.db.global.houseMarks end)
    local text = ok and type(map) == "table" and map[scope] or nil
    text = type(text) == "string" and text or ""
    local held = H.lines[scope]
    if held == nil or held.text ~= text then
        held = readMarks(text)
        H.lines[scope] = held
    end
    return held
end

-- Puts the mark of `id`, made `at` (now), last on its line, or takes it off where `value` is nil. Past a cap the
-- oldest mark of the line goes, or the line whose newest is the oldest.
function H.mark(scope, id, value, at)
    local out = {}
    for _, mark in ipairs(H.marks(scope).list) do
        if mark.id ~= id then out[#out + 1] = ("%s=%.0f@%d"):format(mark.id, mark.value, mark.at) end
    end
    if value ~= nil then out[#out + 1] = ("%s=%.0f@%d"):format(id, value, at or serverNow()) end
    while #out > HOUSE_MARKS_MAX do table.remove(out, 1) end
    local map = ask("GlobalTable", "houseMarks")
    if map == nil then return end
    map[scope] = #out > 0 and table.concat(out, ",") or nil
    local lines, marks, oldest, oldestAt = 0, 0, nil, nil
    for line, text in pairs(map) do
        lines, marks = lines + 1, marks + #H.marks(line).list
        local newest = type(text) == "string" and tonumber(text:match("@(%d+)$")) or 0
        if line ~= scope and (oldestAt == nil or newest < oldestAt) then oldest, oldestAt = line, newest end
    end
    if oldest ~= nil and (lines > HOUSE_MARK_LINES_MAX or marks > HOUSE_MARKS_TOTAL) then map[oldest] = nil end
end

-- What line `other` keeps joins line `scope`, and of two marks for one item the newer stands.
function H.merge(scope, other)
    if H.marks(other).list[1] == nil then return end
    local all = {}
    for _, line in ipairs({ scope, other }) do
        for _, mark in ipairs(H.marks(line).list) do all[#all + 1] = mark end
    end
    table.sort(all, function(a, b) return a.at < b.at end)
    for _, mark in ipairs(all) do H.mark(scope, mark.id, mark.value, mark.at) end
    BBB.db.global.houseMarks[other] = nil
end

--- Forget what is kept for the character stored under `key` (OwnCharacters.lua's `ForgetCharacter`).
function BBB:ForgetHouseMarks(key)
    local ok, map = pcall(function() return BBB.db.global.houseMarks end)
    if ok and type(map) == "table" and key ~= nil then
        map["upgrades " .. key], map["bought " .. key], map["sent " .. key] = nil, nil, nil
    end
end

-- Whom the purchase made over line `key` was for, or the house's deals it was one of, the item and version, and its
-- mark's figure; nil where none is noted.
function H.sentFor(key)
    local ok, map = pcall(function() return BBB.db.global.houseMarks end)
    local at = key:sub(2) .. ":"
    for scope in pairs(ok and type(map) == "table" and map or {}) do
        local who = type(scope) == "string" and scope:match("^sent (.*)$") or nil
        for _, mark in ipairs(who ~= nil and H.marks(scope).list or {}) do
            if mark.id:sub(1, #at) == at then return who, mark.id:sub(#at + 1), mark.value end
        end
    end
    return nil
end

-- The money for line `key`, item and version `id`, went out for `who`. A line two tabs held in turn has one mark,
-- its newest purchase's: the one before it never arrived.
function H.payFor(who, id, figure, key)
    local mark = key:sub(2) .. ":" .. id
    local ok, map = pcall(function() return BBB.db.global.houseMarks end)
    for scope in pairs(ok and type(map) == "table" and map or {}) do
        if type(scope) == "string" and scope:find("^sent ") then H.mark(scope, mark, nil) end
    end
    H.mark("sent " .. who, mark, figure)
end

-- The purchase of line `key`, item and version `id`, was made for `who`, as H.sentFor answers it.
function H.paidFor(who, id, figure, key)
    H.mark("bought " .. who, id, figure)
    H.mark("sent " .. who, key:sub(2) .. ":" .. id, nil)
    ask("NeedsChanged")
end

--- A purchase made over held line `key`, a row of one of these tabs, is booked (ShoppingLists.lua), the row still
--- there or not.
function BBB:HouseFeedBought(key)
    local who, id, figure = H.sentFor(key)
    if who ~= nil then H.paidFor(who, id, figure, key) end
    for _, feed in ipairs(own.feeds) do
        for _, offer in ipairs(feed.offers) do
            if offer.key == key and not offer.bought then
                offer.bought = true
                feed:onBought(offer)
            end
        end
    end
end

-- ── The Deals tab ───────────────────────────────────────────────────────────

local deals = H.newFeed({ id = "deals", tabKey = "UI_DOCK_TAB_DEALS", tabFallback = "Deals",
    origin = "deals", bounded = true, gives = "percent", sortKey = "profit", sortDir = "desc" })

function H.rule()
    local rule = BBB.MarketDeals
    return type(rule) == "table" and rule or nil
end

-- An auction house is all its characters': on WoW Forever one side's share it under several realm names, on Retail both
-- factions share their realm's. What was kept under the character's own realm and faction joins the house's.
function deals:scope()
    local mine = ask("KnownMarketKey")
    local _, side = ask("CharacterSide", (ask("KnownCharacterKey")), (ask("GetUploadFaction")))
    local name = side or ask("GetGameVersion") == "retail" and ask("KnownRealmKey") or mine or ""
    if mine ~= nil and name ~= mine then
        for _, kept in ipairs({ "deals ", "bought deals ", "sent deals " }) do H.merge(kept .. name, kept .. mine) end
    end
    return "deals " .. name
end

function deals:offered()
    return BBB.HOUSE_DEALS_TAB_ENABLED == true and market ~= nil and H.rule() ~= nil and market.dealsOffered() == true
end

function deals:idOf(row)
    if row.retailKey then return row.retailKey end
    return row.suffix ~= nil and ("%d:%d"):format(row.itemId, row.suffix) or ("%d"):format(row.itemId)
end

-- When the row's own min buyout was read.
function deals:readAt(row) return H.rule().ownStamp(row) or 0 end

function deals:sortable(key) return H.rule().sortable(key) end

function deals:before(a, b) return H.rule().before(a, b, self.sortKey, self.sortDir) end

-- The Market's own rows, but the ones it shows only because it was asked for what pays less.
function deals:find()
    local rows, state, stale, minimum, gen, loading, old, reading = market.dealsRead()
    self.phase, self.loading, self.gen = state, loading == true or reading == true, gen
    self.old, self.settled = (tonumber(stale) or 0) > 0 or old == true, state == "open"
    local held = market.state()
    self.shut = held == "closed" or held == "off" or held == "error"
    local out = {}
    if H.away() then return out end
    for _, row in ipairs(rows or {}) do
        if row.profit * row.stack >= (tonumber(minimum) or 1) then out[#out + 1] = row end
    end
    return out
end

-- Prices that have ended (Retail's window, a source switched off) take every row they made with them, the picked
-- and the bought ones too. Only an unconfirmed purchase keeps its row, with no figure of theirs on it.
function deals:keeps() return not self.shut end

-- The line the Market's Shop these makes of the row.
function deals:terms(row)
    local line = H.rule().lines({ row }, serverNow())[1]
    if line == nil then return nil end
    return line.qty, line.capCopper, line.suffix, line.retailKey
end

-- Exact Retail searches, unconfirmed vendor prices and flips that listings alone vouch for (`unbacked`) need the
-- player's own pick.
function deals:leads(offer)
    return not offer.retailKey and not offer.row.unbacked and (offer.row.kind ~= "vendor" or offer.row.proven == true)
end

-- What is left of a deal on what the press would buy (`buys`) of the house's answer, read `at` a second of
-- the server's: the same rule that listed it, over the listing just read. A stack stops where the rule pays no
-- more and under the unit that costs what one brings (`offer.most`, own.dearLimit's); inside the `click` its press
-- is what it showed.
function deals:judge(task, result, buys, at, click)
    if task.offer.retailKey ~= nil and result.retailKey ~= task.offer.retailKey then
        return self:lose(task.offer, "less")
    end
    local offer, steps, row = task.offer, own.priceSteps(result), nil
    offer.readAt = at
    for _ = 1, 4 do
        if buys == nil or buys.total == nil then return self:emptied(offer, result) end
        local deal, _, most = market.dealsLive(offer.row, { unit = buys.unit, dearest = buys.dearest,
            quantity = buys.quantity, total = buys.total, retailKey = result.retailKey,
            next = H.rule().nextUp(steps, buys.dearest, buys.good, buys.quantity) })
        if deal ~= nil and buys.dearest >= deal.sells then most = deal.sells - 1 end
        if most == nil or not buys.good then
            row = deal
            break
        end
        offer.most = most
        if click then break end
        buys = own.pressBuys(task, result)
    end
    -- What listings alone vouch for is bought only where the player picked the row as that: newer prices can have made
    -- it one of a row brought up as a sound deal.
    local picked = own.playerPicked == task.taskUid and offer.picked or nil
    if row == nil or row.unbacked and not (picked and picked.unbacked) then return self:lose(offer, "less") end
    offer.live, offer.total, offer.gone = row, buys.total, nil
    self.readGone[offer.id] = nil
    return nil
end

function deals:paying(offer)
    H.payFor(self:scope(), offer.id, serverNow(), offer.key)
end

-- What was not to be had of a stack is another deal, once a newer price is held for it.
function deals:onBought(offer)
    local line = ask("ShoppingLocalLine", offer.key)
    if line ~= nil and line.remaining > 0 then BBB:ShoppingHeldTerms(offer.key, line.bought, line.capCopper) end
end

function deals:shown(on)
    local view = self.view
    if view ~= nil and view.list ~= nil and not self.stoodIn then
        self.stoodIn = true
        market.standIn(view.list)
    end
    if on and not self.heard then
        self.heard = true
        market.dealsOnChange(function() self:moved() end)
        H.hear()
    end
    market.dealsAtHouse(on)
    if on then self:refill() end
end

function deals:drawRow(row, task)
    local word = self:wordOf(task)
    if not self.shut then return draw.row(row, figures(task.offer), word, self.fold) end
    local below = draw.item(row.cells.item, figures(task.offer), self.fold)
    for _, key in ipairs({ "profit", "buyout", "percent" }) do clearLabel(row.cells[key]) end
    call(row.subline, "SetUntrusted", H.under(below, word))
end

function deals:hover(offer, write)
    if not self.shut then draw.hover(figures(offer), write, true) end
end

function deals:facts(offer)
    local row, out = figures(offer), {}
    if self.shut then return out end
    if row.kind == "flip" then
        out[1] = { words = draw.worth(row), copper = row.market,
            source = function() return draw.phrase(row, "market", false) end }
        local sold = draw.sold(row)
        if sold ~= nil then
            out[2] = { words = draw.soldWords, text = sold,
                source = function() return draw.phrase(row, "row", false) end }
        end
    elseif row.kind == "vendor" then
        out[1] = { words = TEXT.vendor, copper = row.sells,
            source = row.sells == market.vendorData(row.itemId) and TEXT.vendorData or nil }
    else
        out[1] = { words = TEXT.materials, copper = row.sells,
            source = function() return ask("AgeSinceText", row.madeAt) end }
    end
    -- The listings beside a row that is gone leave none.
    if offer.gone ~= nil then return out end
    local count = row.stack
    out[#out + 1] = { words = count > 1 and function() return TEXT.profitOf(count) end or TEXT.profit,
        copper = offer.total ~= nil and row.sells * count - offer.total or row.profit * count }
    if self.dropped then
        out[#out + 1] = { words = function() return self:givesHead() end, text = draw.percent(row) }
    end
    return out
end

-- ── Its header: the minimum profit ──────────────────────────────────────────

function deals:build(view, root)
    self.view, view.provider = view, self:newProvider(draw.columns, { key = "profit", dir = "desc" })
    local header = UI.Frame(root, {})
    view.header, view.container.header = header, header
    if header == nil then return end
    header.words = UI.Label(header, { font = "body", color = "text.mid" })
    header.words:SetResolver(TEXT.minimum)
    header.profit = UI.MoneyInput(header, { width = 110, height = view.press, inlineEcho = true,
        onChange = function(copper, valid)
            if self.refusal ~= nil and own.watchFocused(header.profit) and valid and copper ~= self.refusedFor then
                self.refusal = nil
                own.scheduleRefresh()
            end
        end,
        onEnter = function(copper, valid) self:profitEntered(copper, valid) end,
        onMode = function() own.scheduleRefresh() end })
    call(header.profit and header.profit.placeholder, "SetResolver", function() return "" end)
    -- Out of sight under the caret it gives up what was half typed, as Settings' boxes do (`grid.typedUnseen`).
    call(header.profit, "HookScript", "OnEditFocusLost", function(edit)
        if call(edit, "IsVisible") == false then edit:SetCopper((H.rule().minProfit(BBB))) end
        self:profitEntered(edit:GetCopper(), edit:IsValid())
    end)
    header.said = UI.TextBlock(header, { maxLines = 2, font = "small", color = "text.mid" })
    call(header.said, "Hide")
end

-- Enter in the box, or the keyboard leaving it: the amount is written, one the setting refuses stays
-- in the box with its reason under it, and an empty box puts the stored figure back.
function deals:profitEntered(copper, valid, click)
    local rule = H.rule()
    self.refusal, self.refusedFor = nil, nil
    if not click then own.typedRight() end
    if valid == false then
        self.refusal = shopping.TEXT.capInvalid()
    elseif copper ~= nil and copper ~= rule.minProfit(BBB) then
        -- The setting's own door, which tells whoever goes by it.
        local taken, sentence = BBB:SetPreference("watch.deals.profit", copper)
        if taken ~= true then
            self.refusal = type(sentence) == "string" and sentence or label("AUC_DEFAULT_REFUSED_INVALID",
                "That is not a value this setting takes. Nothing was changed.")
            self.refusedFor = copper
        end
    end
    own.scheduleRefresh()
end

function deals:typed()
    local edit = self.view and self.view.header and self.view.header.profit
    if edit == nil or not own.watchFocused(edit) then return nil end
    self:profitEntered(edit:GetCopper(), edit:IsValid(), true)
    return self.refusal
end

-- The model is asked again when the prices end, as the Market asks it for its own figures.
function H.pricesEnd()
    pcall(market.validate)
    deals:moved()
end

function deals:paintHeader(view)
    local header = view.header
    if header == nil or header.profit == nil then return end
    if market.state() == "open" and type(UI.ArmPriceRetraction) == "function" then
        pcall(UI.ArmPriceRetraction, header, H.pricesEnd, true)
    elseif type(UI.StandDownPriceRetraction) == "function" then
        pcall(UI.StandDownPriceRetraction, header)
    end
    if self.refusal == nil and not own.watchFocused(header.profit) then
        local copper = H.rule().minProfit(BBB)
        if header.profit:GetCopper() ~= copper then header.profit:SetCopper(copper) end
    end
    if self.refusal ~= nil then header.said:SetUntrusted(self.refusal) else call(header.said, "Clear") end
    setShown(header.said, self.refusal ~= nil)
end

function deals:layoutHeader(view, width)
    local header = view.header
    if header == nil or header.profit == nil then return 0 end
    local gap, small = themeSpace("md", 8), themeSpace("sm", 4)
    local boxWidth = UI.MoneyInputWidth(header.profit, 110)
    pin(header.words, "LEFT", header, "TOPLEFT", 0, -math.floor(view.press / 2))
    local x = math.min(math.ceil(textWidth(header.words)) + gap, math.max(0, width - boxWidth))
    pin(header.profit, "TOPLEFT", header, "TOPLEFT", x, 0)
    call(header.profit, "SetWidth", boxWidth)
    local rest = width - x - boxWidth - small
    call(header.profit.echo, "SetWidth", math.max(1, rest))
    setShown(header.profit.echo, rest >= 1)
    local y = view.press
    if shownFlag(header.said) then
        header.said:SetTextWidth(width)
        call(header.said, "SetWidth", width)
        pin(header.said, "TOPLEFT", header, "TOPLEFT", 0, -(y + small))
        local height = header.said:ContentHeight() or 0
        call(header.said, "SetHeight", height)
        y = y + small + height
    end
    header._shopHeight = y
    return y
end

-- ── What it says with no row ────────────────────────────────────────────────

function deals:emptyModel()
    self.working = { titleResolver = draw.working }
    self.none = { titleResolver = draw.noneTitle, becauseResolver = draw.none }
    self.neutral = { titleResolver = TEXT.neutralTitle, becauseResolver = TEXT.dealsNeutral }
    self.unnamed = { titleResolver = draw.noneTitle, becauseResolver = TEXT.unnamed }
    self.staleState = { titleResolver = TEXT.staleTitle }
    return self.none
end

-- The one press where the prices are too old, or there are none.
H.scanAction = { captionResolver = TEXT.scanNow, onClick = function()
    ask("StartScan", true, true)
    if type(UI.ScanSurfaceRefresh) == "function" then UI.ScanSurfaceRefresh() end
    own.scheduleRefresh()
end }

-- What an empty tab says at a house whose prices are not held (H.away).
function FEED:awayModel()
    return ask("IsNeutralAuctionHouse") == true and self.neutral or self.unnamed
end

-- `model`, an empty tab's, with what a scan does for it: the press, or the words where none here would help.
function FEED:scanState(model, because)
    self.again = self.again or function() if self.sighted then own.scheduleRefresh() end end
    draw.scanNext(model, because, nil, H.scanAction, self.again)
    return "empty", model
end

-- An empty tab says at once that a scan began or ended, and lists once an auction of the player's own shows that a
-- house the addon cannot name is theirs. The scan's word comes as often as once a frame while it reads, and is handed
-- on, since the dock and the Market hear it too.
function H.hear()
    if H.heard then return end
    H.heard, H.scanComes = true, draw.scanComes()
    H.ear({ "OWNED_AUCTIONS_UPDATED" }, function()
        for _, feed in ipairs(own.feeds) do
            if feed.sighted and feed.elsewhere then own.scheduleRefresh() end
        end
    end)
    local before = BBB.OnScanStateChanged
    BBB.OnScanStateChanged = function(...)
        if type(before) == "function" then pcall(before, ...) end
        local comes = draw.scanComes()
        for _, feed in ipairs(own.feeds) do
            if comes ~= H.scanComes and feed.sighted and #feed.offers == 0 then own.scheduleRefresh() end
        end
        H.scanComes = comes
        return true
    end
end

-- What an empty tab says where no scan and no delivery can price the realm, in the Market's words (F.NO_POOL in
-- UI/MarketFrames.lua), and with no press, since none would bring a price. A region not known yet is no answer.
H.noPool = {
    titleResolver = function() return label("MARKET_STATE_NO_POOL_TITLE", "No prices for this realm") end,
    becauseResolver = function()
        return label("MARKET_STATE_NO_POOL", "No price source covers this realm, so there is nothing to browse.")
    end,
}
function H.unpriced()
    return ask("GetUploadRegionKey") ~= nil and ask("HasSweepLane") == false
        and ask("CanReceivePriceDelivery") == false
end

function deals:stateOf()
    local state = market.state()
    local waited = self.waits
    self.waits = false
    if H.away() then return "empty", self:awayModel() end
    if state == "closed" and H.unpriced() then return "unsupported", H.noPool end
    if state == "off" then return "empty", draw.off end
    if state == "error" then
        return "error", type(UI.StateModel) == "function" and UI.StateModel("error", "market") or nil
    end
    if state ~= "closed" and self.phase ~= "open" then return "working", self.working end
    if #self.offers > 0 then return nil end
    -- The rows wait for a purchase of the visit before.
    if self.late then return "working", self.working end
    if state == "closed" or self.old then
        self.waits = draw.scanComes() or (waited == true and market.behind())
        if self.waits then return "working", self.working end
        return self:scanState(self.staleState, TEXT.stale)
    end
    if self.loading then return "working", self.working end
    -- Not with rows the player passed: those would pay.
    self.none.becauseResolver = not self.hides and draw.none or nil
    return "empty", self.none
end

function deals:prepareEmpty(view)
    local variant, model = self:stateOf()
    call(view.list, "SetState", variant, model)
end

-- Whether the player looks at the tab where the prices are too old for a deal, so that a scan held
-- back for their rest goes out at once (ScanRest.lua).
function deals:wantsScan()
    return self.sighted and #self.offers == 0 and (self.old == true or market.state() == "closed")
        and not H.away()
end

-- ── The Upgrades tab (WoW Forever) ──────────────────────────────────────────
--
-- The pieces for sale that make a character better in its role, cheapest first (Upgrades.lua weighs and
-- lists them). A piece is bought at the listing's own price, which its row takes over as the house answers.

-- `listMost`: what a version's long name takes beside its gain and price. The rest of the auction house's pane is the
-- detail's, whose bar says that name beside its price again.
local ups = type(BBB.UpgradeList) == "function" and H.newFeed({ id = "upgrades", tabKey = "UI_DOCK_TAB_UPGRADES",
    tabFallback = "Upgrades", wears = true, remembers = true, gives = "net", listMost = 396,
    sortKey = "buyout", sortDir = "asc" }) or {}
-- What was bought for the character listed for (ups:owned).
ups.have, ups.bought = {}, {}

TEXT.gainHint = function()
    return label("HOUSE_COL_GAIN_HINT", "How much better it makes the character in this role.")
end
TEXT.netHint = function()
    return label("HOUSE_COL_NET_HINT", "The min buyout, less what a vendor pays for it.")
end
TEXT.worn = function() return label("HOUSE_UP_WORN", "Worn now") end
TEXT.nothing = function() return label("HOUSE_UP_NOTHING", "Nothing") end
TEXT.won = function() return label("HOUSE_UP_WON", "Gains") end
TEXT.lost = function() return label("HOUSE_UP_LOST", "Loses") end
function TEXT.dearer(name) return BBB.FormatLabel("HOUSE_LEFT_DEARER", "%s costs more now.", name) end
TEXT.reading = function() return label("HOUSE_UP_READING", "Finding upgrades") end
TEXT.noneTitle = function() return label("HOUSE_UP_NONE_TITLE", "No upgrades right now") end
TEXT.none = function() return label("HOUSE_UP_NONE", "Nothing for sale beats what you wear.") end
function TEXT.noneFor(name)
    return BBB.FormatLabel("HOUSE_UP_NONE_OTHER", "Nothing for sale beats what %s wears.", name)
end
TEXT.lighter = function() return label("HOUSE_UP_LIGHTER", "Lighter armor for sale was not compared.") end
TEXT.wornLeft = function()
    return label("HOUSE_UP_WORN_LEFT", "Something worn cannot be compared: point at the spec above.")
end
function TEXT.unjudged(count)
    if count == 1 then
        return BBB.FormatLabel("HOUSE_UP_UNJUDGED_ONE", "%d piece for sale could not be compared.", count)
    end
    return BBB.FormatLabel("HOUSE_UP_UNJUDGED", "%d pieces for sale could not be compared.", count)
end
TEXT.noPricesTitle = function() return label("UI_SECTION_EMPTY_TITLE_MARKET", "No prices yet") end
TEXT.noPrices = function()
    return label("UI_SECTION_EMPTY_MARKET", "No item has a price at this auction house yet.")
end
TEXT.upgradesNeutral = function()
    return label("HOUSE_UPGRADES_NEUTRAL", "Upgrades are only listed at your faction's auction house.")
end
TEXT.level = function() return label("HOUSE_UP_LEVEL", "Your level is still too low for this spec.") end
TEXT.levelPick = function()
    return label("HOUSE_UP_LEVEL_PICK", "This level is too low to compare gear. Pick another character above.")
end
TEXT.logInOnce = function() return label("HOUSE_UP_LOG_IN_ONCE", "Log in once.") end
function TEXT.logIn(name)
    return BBB.FormatLabel("HOUSE_UP_LOG_IN", "Log in to %s once. Then its gear can be compared.", name)
end
TEXT.talents = function() return label("HOUSE_UP_TALENTS", "Spend a talent point, or pick a spec above.") end
TEXT.spec = function() return label("HOUSE_UP_SPEC", "Spec") end
TEXT.pickSpec = function() return label("HOUSE_UP_SPEC_PICK", "Pick one") end
TEXT.notCompared = function() return label("HOUSE_UP_NOT_COMPARED", "Not compared:") end
TEXT.left = {
    set = function() return label("HOUSE_UP_LEFT_SET", "part of a set") end,
    effect = function() return label("HOUSE_UP_LEFT_EFFECT", "has an effect") end,
    stat = function() return label("HOUSE_UP_LEFT_STAT", "has a stat that is not weighed") end,
    unread = function() return label("HOUSE_UP_LEFT_UNREAD", "not read yet") end,
}

ups.COLUMNS = {
    { key = "item", titleId = "ITEM", cell = "item", flex = true, minWidth = 104, sortable = false },
    { key = "gain", titleKey = "HOUSE_COL_GAIN", titleFallback = "Gain", cell = "num", sample = "+99.9%",
        required = true, hint = TEXT.gainHint },
    { key = "buyout", titleKey = "MARKET_COL_BUYOUT", titleFallback = "Min buyout", cell = "money",
        required = true },
    { key = "net", titleKey = "HOUSE_COL_NET", titleFallback = "Net cost", cell = "money", required = true,
        hint = TEXT.netHint },
}

-- The client's word for each worn slot.
H.SLOTS = { [1] = "INVTYPE_HEAD", [2] = "INVTYPE_NECK", [3] = "INVTYPE_SHOULDER", [5] = "INVTYPE_CHEST",
    [6] = "INVTYPE_WAIST", [7] = "INVTYPE_LEGS", [8] = "INVTYPE_FEET", [9] = "INVTYPE_WRIST",
    [10] = "INVTYPE_HAND", [11] = "INVTYPE_FINGER", [12] = "INVTYPE_FINGER", [13] = "INVTYPE_TRINKET",
    [14] = "INVTYPE_TRINKET", [15] = "INVTYPE_CLOAK", [16] = "INVTYPE_WEAPONMAINHAND",
    [17] = "INVTYPE_WEAPONOFFHAND", [18] = "INVTYPE_RANGED" }

function H.slotWord(slot)
    local word = BBB.PlainValue(rawget(_G, H.SLOTS[slot] or ""))
    return type(word) == "string" and word ~= "" and word or nil
end

-- A figure to one decimal, in the client's own decimal mark.
function H.tenth(value)
    local tenths, mark = math.floor(value * 10 + 0.5), BBB.PlainValue(rawget(_G, "DECIMAL_SEPERATOR"))
    if type(mark) ~= "string" or mark == "" or #mark > 4 or mark:find("%d") then mark = "." end
    return ("%d%s%d"):format(math.floor(tenths / 10), mark, tenths % 10)
end

function H.percent(gain) return "+" .. H.tenth(gain) .. "%" end

-- ── Whose gear it is ────────────────────────────────────────────────────────
--
-- The character playing, or another of the player's on this side as its own last login left it
-- (`who`, its key); closing the house goes back to the one playing.

-- The levels ahead whose pieces the list holds as well, and how long a piece bought is waited for to be worn.
ups.AHEAD, ups.WAITS = 2, 30 * 86400
-- The build picked for each character, by its key and "" for the one playing; its talents' own where none.
ups.roles = {}

function ups:keyOf() return self.who or ask("KnownCharacterKey") or "" end

function ups:scope() return "upgrades " .. self:keyOf() end

function ups:newOffer(id, row) return { id = id, itemId = row.itemId, who = self:keyOf() } end

function ups:keeps(offer) return offer.who == self:keyOf() end

-- Whether a list can be made for any of the player's other characters.
function ups:anyOther()
    for _, character in ipairs(ask("OwnCharacters") or {}) do
        if not character.self and #BBB:UpgradeRoles(character.key) > 0 then return true end
    end
    return false
end

function ups:offered(building)
    if BBB.HOUSE_UPGRADES_TAB_ENABLED ~= true then return false end
    if building ~= true then return true end
    local profile, why = BBB:UpgradeProfile()
    -- What only the next frames or a fight's end can tell is no reason to leave the tab out, nor are talents that
    -- do not read where there is a build to pick.
    return profile ~= nil or why == "wait" or why == "sheet"
        or why == "talents" and #BBB:UpgradeRoles() > 0 or self:anyOther()
end

function ups:idOf(row)
    local suffix = row.variant ~= nil and ask("ItemSuffixOfBonus", row.variant) or 0
    return tonumber(suffix) ~= nil and ("%d:%d"):format(row.itemId, suffix) or nil
end

function ups:readAt(row) return whole(row.at) or 0 end

function ups:sortable(key) return key == "gain" or key == "buyout" or key == "net" end

function ups:before(a, b)
    if (a.least == nil) ~= (b.least == nil) then return a.least == nil end
    local fa, fb = a[self.sortKey], b[self.sortKey]
    if fa ~= fb then
        if self.sortDir == "desc" then return fa > fb end
        return fa < fb
    end
    if a.buyout ~= b.buyout then return a.buyout < b.buyout end
    if a.gain ~= b.gain then return a.gain > b.gain end
    if a.itemId ~= b.itemId then return a.itemId < b.itemId end
    return (a.variant or 0) < (b.variant or 0)
end

-- How many of each item and version the character wears, by its record, and that record.
function ups:wears(key)
    local out, record = {}, ask("GearRecordFor", key)
    for _, link in pairs(record and record.worn or {}) do
        local item, suffix = ask("ItemVersionOfLink", link)
        local id = item ~= nil and suffix ~= nil and ("%d:%d"):format(item, suffix) or ""
        out[id] = (out[id] or 0) + 1
    end
    return out, record
end

-- The figure of an offer's mark: its slot, and a hundred for each copy worn already, which does not say that this one
-- has come.
function ups:figureOf(offer) return offer.row.slot + 100 * (self:wears(offer.who)[offer.id] or 0) end

-- Whether the client holds an item's data, true where it does not say.
function H.loaded(id)
    local items = _G.C_Item
    local read = type(items) == "table" and items.IsItemDataCachedByID or nil
    local ok, held = pcall(read or tostring, id)
    return read == nil or not ok or BBB.PlainValue(held) ~= false
end

--- The pieces bought here for others of the player's characters than the one playing, `{ [itemId] = { [version] = {
--- that character's name, ... } } }`, nil for none: each until that character has logged in, for ups.WAITS at most.
--- The lists that sell leave as many copies alone (Needs.lua).
function BBB:HouseBoughtForOthers()
    local ok, map = pcall(function() return BBB.db.global.houseMarks end)
    if not ok or type(map) ~= "table" or next(map) == nil then return nil end
    local now, out = serverNow(), nil
    for _, who in ipairs(ask("OwnCharacters") or {}) do
        for _, mark in ipairs(not who.self and H.marks("bought " .. who.key).list or {}) do
            local item, version = mark.id:match("^(%d+):(%-?%d+)$")
            if item ~= nil and now - mark.at <= ups.WAITS and (who.seenAt or 0) <= mark.at then
                item, version, out = tonumber(item), tonumber(version), out or {}
                out[item] = out[item] or {}
                out[item][version] = out[item][version] or {}
                table.insert(out[item][version], who.name)
            end
        end
    end
    return out
end

-- What was bought for the character counts as worn until it is, or until another one has logged in, one
-- whose purchase is not confirmed yet too: the rule weighs every other piece beside it (BBB:UpgradeRows).
-- `{ [item and version] = "bought" | "waits" }`, and the pieces as the rule takes them, in the order bought.
function ups:owned()
    local key, now, have, bought = self:keyOf(), serverNow(), {}, {}
    local line = "bought " .. key
    local marks = H.marks(line).list
    local function add(id, figure, how)
        local item, suffix = id:match("^(%d+):(%-?%d+)$")
        local link = item and have[id] == nil and ask("ItemVersionString", tonumber(item), tonumber(suffix)) or nil
        if link == nil then return end
        have[id], bought[#bought + 1] = how, { link = link, slot = figure % 100 }
        -- Its slot is judged once the client holds it.
        if not H.loaded(tonumber(item)) then self:soon() end
    end
    local worn, record, gone = {}, nil, {}
    if marks[1] ~= nil then worn, record = self:wears(key) end
    for _, mark in ipairs(marks) do
        if (worn[mark.id] or 0) > math.floor(mark.value / 100) or now - mark.at > self.WAITS
            or self.who ~= nil and record ~= nil and (record.at or 0) > mark.at then
            gone[#gone + 1] = mark.id
        else
            add(mark.id, mark.value, "bought")
        end
    end
    for _, id in ipairs(gone) do H.mark(line, id, nil) end
    for _, sent in pairs(self.unsettled) do
        local who, id, figure = H.sentFor(sent)
        if who == key then add(id, figure, "waits") end
    end
    return have, bought
end

-- The list's rows as what is bought, gone and passed leaves them, and the rows bought, which say so.
function ups:find()
    local list = self.list
    self.have, self.bought = {}, {}
    if list == nil or H.away() then return {} end
    self.have, self.bought = self:owned()
    local rows = BBB:UpgradeRows(list, { role = self.role, who = self.who, ahead = self.AHEAD, bought = self.bought,
        out = function(row)
            local id = self:idOf(row)
            return id == nil or self.have[id] ~= nil or list.less ~= nil and list.less[id] == true
                or self:away(id, row)
        end,
        price = function(row)
            local offer = self.held[self:idOf(row) or ""]
            local live = offer and offer.live
            if live and live.buyout > row.buyout then return live.buyout, live.net end
        end })
    for _, row in ipairs(list.rows) do
        local id = self:idOf(row)
        if id ~= nil and self.have[id] ~= nil then rows[#rows + 1] = row end
    end
    return rows
end

-- What the rule says of the row's piece now, beside what else was bought: BBB:UpgradeGain's answer.
function ups:weigh(offer)
    local beside = self.bought
    if self.have[offer.id] ~= nil then
        beside = {}
        for _, piece in ipairs(self.bought) do
            if piece.link ~= offer.row.link then beside[#beside + 1] = piece end
        end
    end
    return BBB:UpgradeGain(offer.row.link, self.role, self.who, self.AHEAD, beside)
end

function ups:terms(row)
    local suffix = row.variant ~= nil and ask("ItemSuffixOfBonus", row.variant) or 0
    if tonumber(suffix) == nil then return nil end
    return 1, nil, suffix
end

function ups:onHeld(offer)
    if offer.gone == "less" then offer.gone = nil end
    -- The price the house answered stands beside what the piece adds now.
    if offer.live ~= nil then
        offer.live.gain, offer.live.slot, offer.live.over = offer.row.gain, offer.row.slot, offer.row.over
    end
    if self.have[offer.id] == "bought" and not offer.bought then
        offer.bought = true
        BBB:ShoppingLocalRecordBought(offer.key, 1)
    end
end

function ups:paying(offer)
    H.payFor(offer.who, offer.id, self:figureOf(offer), offer.key)
end

function ups:onBought(offer)
    H.paidFor(offer.who, offer.id, self:figureOf(offer), offer.key)
    self.late = true
end

-- A piece that would take the place of one just bought waits for the player's own pick.
function ups:leads(offer) return offer.row.over ~= true end

function ups:stands(task) return FEED.stands(self, task) and not self:givesWay(task) end

-- Whether a row the walk may bring up gives way: its cheap listing is gone, and another row costs less than what is
-- left of it and is for no later a level. One the player picked stands at the price it shows.
function ups:givesWay(task)
    local offer = task.offer
    if offer.total == nil or offer.total <= offer.row.buyout or own.playerPicked == task.taskUid then return false end
    for _, row in ipairs(self:find()) do
        local id = self:idOf(row)
        local other = self.held[id]
        if id ~= offer.id and self.have[id] == nil and (row.least == nil or offer.row.least ~= nil)
            and (other ~= nil and figures(other) or row).buyout < offer.total then
            return true
        end
    end
    return false
end

-- The reasons the rule gives for a piece it can weigh in a moment.
H.MOMENTS = { wait = true, unread = true, sheet = true }

-- The listing the press would buy, at its own price, of a piece that still is an upgrade.
function ups:judge(task, result, buys, at)
    local offer = task.offer
    offer.readAt = at
    if buys == nil or buys.total == nil then return self:emptied(offer, result) end
    local gain, detail = self:weigh(offer)
    if gain == nil and H.MOMENTS[detail] then
        self:soon()
        return "reading"
    end
    if gain == nil or not detail.upgrade then
        -- That is the character's doing, not the listing's: out until the list is read again.
        self.list.less = self.list.less or {}
        self.list.less[offer.id] = true
        offer.gone, offer.live, offer.total = "less", nil, nil
        return "less"
    end
    local row, live = offer.row, {}
    for key, value in pairs(row) do live[key] = value end
    live.buyout, live.at, live.ownAsOf, live.ownFromScan = buys.total, at, at, false
    live.net = math.max(0, buys.total - (tonumber((ask("VendorSellValue", row.itemId, row.link))) or 0))
    offer.live, offer.total, offer.gone = live, buys.total, nil
    self.readGone[offer.id] = nil
    return self:givesWay(task) and "dearer" or nil
end

ups.REASONS = { gone = FEED.REASONS.gone,
    less = { key = "HOUSE_UP_LESS", fallback = "No longer an upgrade." },
    dearer = { key = "HOUSE_UP_DEARER", fallback = "Costs more now. Pick it again to buy it." },
    reading = { key = "HOUSE_UP_READING", fallback = "Finding upgrades" } }

function ups.lessWords(name) return BBB.FormatLabel("HOUSE_LEFT_UPGRADE", "%s is no longer an upgrade.", name) end

function ups:wordOf(task)
    if task.offer.gone ~= nil or task.offer.bought or own.pendingUids[task.taskUid] then
        return FEED.wordOf(self, task)
    end
    return nil
end

function ups:leaves(task)
    if task.offer.gone ~= nil or not self:givesWay(task) then return FEED.leaves(self, task) end
    local name = H.nameOf(task.offer)
    self:passed()
    return function() return TEXT.dearer(name) end
end

-- ── Reading what is for sale ────────────────────────────────────────────────

ups.ASKS = 6

-- The list asked for anew. The rows that stand stay until a new reading has ended, so nothing blinks.
function ups:ask()
    self.asks, self.stale, self.known = (self.asks or 0) + 1, false, nil
    self.next = BBB:UpgradeList({ role = self.role, who = self.who, ahead = self.AHEAD,
        changed = function(list) self:changed(list) end })
    self:changed(self.next)
end

-- Something of it is still loading: looked at again in a second, so often a showing.
function ups:soon()
    if self.waits or (self.asks or 0) >= self.ASKS then return end
    self.asks = (self.asks or 0) + 1
    self.waits = BBB.ClientAfter(1, function()
        self.waits = nil
        self:moved()
    end)
end

function ups:changed(list)
    if list ~= self.next then return end
    if list.state ~= "reading" or self.list == nil or #self.list.rows == 0 then self.list = list end
    self.settled = list.state ~= "reading" or self:covered(list)
    -- The character moved under it, or something of it is still loading: asked again, so often a showing.
    if (list.state == "stopped" or list.why == "sheet" or list.why == "wait") and self.sighted
        and self.asks < self.ASKS then
        BBB.ClientAfter(1, function()
            if self.sighted and self.next == list then self:ask() end
        end)
    end
    self:moved()
end

-- Whether the first row the gold covers is found: nothing that costs less is still to be judged.
function ups:covered(list)
    local first, purse = list.rows[1], own.purse()
    return first ~= nil and (purse == nil or first.buyout <= purse) and list.open ~= nil and first.buyout <= list.open
end

function ups:hear()
    if self.heard then return end
    self.heard = true
    H.hear()
    local function moved()
        self.stale = true
        if self.sighted then
            self.asks = 0
            self:ask()
        end
    end
    ask("RegisterPriceSourcesListener", moved)
    ask("RegisterScanSnapshotListener", moved)
    -- The one playing put a piece on, spent a point or went over to its other spec: the rule has let go of what it
    -- knew by then.
    local waits = false
    H.ear({ "PLAYER_EQUIPMENT_CHANGED", "PLAYER_LEVEL_CHANGED", "TRAIT_CONFIG_UPDATED",
        "ACTIVE_COMBAT_CONFIG_CHANGED", "ACTIVE_TALENT_GROUP_CHANGED", "PLAYER_TALENT_UPDATE" }, function()
        if waits or self.who ~= nil then return end
        waits = BBB.ClientAfter(0.5, function()
            waits = false
            moved()
        end)
    end)
end

-- Each visit starts with the one playing and what it wears then.
function ups:closed()
    self.who, self.role = nil, self.roles[""]
    self.list, self.next, self.known, self.settled = nil, nil, nil, false
    FEED.closed(self)
end

function ups:shown(on)
    if not on then return end
    self:hear()
    self.asks = 0
    if self.next == nil or self.stale or self.next.state == "stopped" or self.next.why ~= nil then
        self:ask()
    end
    self:refill()
end

-- ── Its rows and figures ────────────────────────────────────────────────────

function ups:drawRow(row, task)
    local cells, model = row.cells, figures(task.offer)
    local below = H.drawItem(cells.item, model.itemId, task.suffix, self.fold)
    call(cells.gain, "SetUntrusted", H.percent(model.gain))
    draw.money(cells.buyout, model.buyout)
    draw.money(cells.net, model.net)
    local word = self:wordOf(task) or H.join(H.slotWord(model.slot), H.levelWord(model.least),
        ask("AgeSinceText", model.at))
    call(row.subline, "SetUntrusted", H.under(below, word))
end

-- A piece in an item cell, in its quality's colour, which the Market's model holds for priced items alone.
function H.drawItem(cell, itemId, suffix, fold, retailKey)
    return draw.item(cell, { itemId = itemId, suffix = suffix, retailKey = retailKey,
        quality = own.itemQuality(itemId) }, fold)
end

-- "Averys · Frost · 3 d ago", of the ones there are.
function H.join(...)
    local out
    for i = 1, select("#", ...) do
        local word = select(i, ...)
        if type(word) == "string" and word ~= "" then
            out = out and BBB.FormatLabel("UI_SOURCE_AGE", "%s · %s", out, word) or word
        end
    end
    return out
end

-- The client's own "Requires Level 34" for a piece of a later level.
function H.levelWord(least)
    local format = least ~= nil and BBB.PlainValue(rawget(_G, "ITEM_MIN_LEVEL")) or nil
    local ok, word = pcall(string.format, format, least)
    return ok and type(format) == "string" and word or nil
end

-- What the piece changes, the worn one's name first: `{ worn, won, lost }`, nil while it cannot be weighed; and the
-- words before that name, since it may be a piece bought and not worn yet.
function ups:change(offer)
    local gain, detail = self:weigh(offer)
    if gain == nil then return nil end
    for _, piece in ipairs(self.bought) do
        if piece.link == detail.worn then return detail, TEXT.bought end
    end
    return detail, TEXT.worn
end

function H.statLine(stats, sign)
    local out = {}
    for _, stat in ipairs(stats or {}) do
        if stat.text ~= nil then
            local amount = stat.amount % 1 == 0 and ("%d"):format(stat.amount) or H.tenth(stat.amount)
            out[#out + 1] = ("%s%s %s"):format(sign, amount, stat.text)
        end
    end
    return #out > 0 and table.concat(out, ", ") or nil
end

-- A worn piece in an item cell: its version's whole name, its quality and its own link.
function H.bindWorn(cell, link)
    local id, suffix = ask("ItemVersionOfLink", link)
    id = tonumber(id)
    if id == nil then return cell:SetItem(nil) end
    H.drawItem(cell, id, tonumber(suffix))
end

function ups:facts(offer)
    local detail, words = self:change(offer)
    local out = {}
    if detail == nil then return out end
    if detail.worn ~= nil then
        out[1] = { words = words, item = function(cell) H.bindWorn(cell, detail.worn) end }
    else
        out[1] = { words = words, text = TEXT.nothing() }
    end
    local won, lost = H.statLine(detail.won, "+"), H.statLine(detail.lost, "-")
    if won ~= nil then out[#out + 1] = { words = TEXT.won, text = won } end
    if lost ~= nil then out[#out + 1] = { words = TEXT.lost, text = lost } end
    if self.dropped and offer.gone == nil then
        out[#out + 1] = { words = function() return self:givesHead() end, copper = figures(offer).net,
            source = TEXT.netHint }
    end
    return out
end

function ups:hover(offer, write)
    -- The game sets a piece against what the one playing wears: none of another character's business.
    if self.who ~= nil and type(_G.GameTooltip_HideShoppingTooltips) == "function" then
        pcall(_G.GameTooltip_HideShoppingTooltips, _G.GameTooltip)
    end
    local detail, words = self:change(offer)
    if detail == nil then return end
    local id, suffix = ask("ItemVersionOfLink", detail.worn)
    write:Pair(words(), tonumber(id) ~= nil and (own.versionName(id, suffix)) or TEXT.nothing())
    for _, side in ipairs({ { detail.won, "+" }, { detail.lost, "-" } }) do
        for _, stat in ipairs(side[1] or {}) do
            local text = H.statLine({ stat }, side[2])
            if text ~= nil then write:Text(text) end
        end
    end
    local row = figures(offer)
    write:Pair(TEXT.buyout(), ask("FormatMoneyIcons", row.buyout))
    write:Age(draw.phrase(row, nil, false))
end

-- ── Its header: the spec, and whose it is ───────────────────────────────────

function ups:build(view, root)
    self.view, view.provider = view, self:newProvider(self.COLUMNS, { key = "buyout", dir = "asc" })
    local header = UI.Frame(root, {})
    view.header, view.container.header = header, header
    if header == nil then return end
    header.words = UI.Label(header, { font = "body", color = "text.mid" })
    header.words:SetResolver(TEXT.spec)
    header.builds = UI.Dropdown(header, { dynamic = true, items = {}, width = 160, height = view.press,
        onSelect = function(id) self:pickBuild(id) end })
    if header.builds ~= nil and type(UI.AttachTooltip) == "function" then
        UI.AttachTooltip(header.builds, { bodyFn = function() return self:buildHint() end })
    end
    header.age = UI.Label(header, { font = "small", color = "text.mid" })
end

-- What the control offers: the roles the weights hold for the character listed for, its talents' own among
-- them, then the player's other characters, each with its spec and the age of its record, grey without one.
-- While nothing says which spec is its own, "Pick one" stands first, or its name where it has none to pick.
-- Read once a reading of the list, since the roles ask the client for every talent.
function ups:builds()
    if self.known ~= nil then return self.known end
    local out, name, mine = {}, nil, self.role ~= nil
    local characters = ask("OwnCharacters") or {}
    self.met = nil
    for _, character in ipairs(characters) do
        if character.key == self.who then
            name = character.name
            local record = ask("GearRecordFor", character.key)
            self.met = record and serverNow() - (record.age or 0) or nil
        end
    end
    self.name = name
    for _, role in ipairs(BBB:UpgradeRoles(self.who)) do
        out[#out + 1] = { id = role.key, untrusted = H.join(name, role.name), own = role.own }
        mine = mine or role.own
    end
    local bare = #out == 0
    for _, character in ipairs(characters) do
        local listed = character.key == self.who or character.self and self.who == nil
        if not listed or bare or not mine then
            local entry = self:entryOf(character)
            if listed and character.self and not bare then entry.untrusted = TEXT.pickSpec() end
            if listed then table.insert(out, 1, entry) else out[#out + 1] = entry end
        end
    end
    -- Nobody to pick from but the one playing, who has no build to weigh.
    if bare and #out == 1 then out = {} end
    self.known, self.bare, self.pickable = out, bare, bare and self.who == nil and self:anyOther()
    return out
end

function ups:entryOf(character)
    local entry = { id = "who:" .. character.key }
    if character.self then
        local profile = BBB:UpgradeProfile(self.roles[""])
        entry.untrusted = H.join(character.name, profile and profile.name)
        return entry
    end
    local record = ask("GearRecordFor", character.key)
    if record ~= nil and record.sheet ~= nil and record.can ~= nil then
        entry.untrusted = H.join(character.name, record.tree, ask("AgeSinceText", serverNow() - (record.age or 0)))
    else
        entry.untrusted, entry.quality = H.join(character.name, TEXT.logInOnce()), 0
    end
    return entry
end

function ups:pickBuild(id)
    local key = id:match("^who:(.*)$")
    if key ~= nil then
        self.who = key ~= ask("KnownCharacterKey") and key or nil
        self.role = self.roles[self.who or ""]
        return self:afresh()
    end
    local role = id
    for _, build in ipairs(self:builds()) do
        if build.id == id and build.own then role = nil end
    end
    if role == self.role then return end
    self.role, self.roles[self.who or ""] = role, role
    self:afresh()
end

-- Another build, or another character: its rows from the first one on.
function ups:afresh()
    self.list, self.asks, self.settled, self.known = nil, 0, false, nil
    if own.scopeOf(shopping.taskByUid(own.selectedUid())) == self.id then BBB:ShoppingSelect(nil) end
    self.owed = self.sighted
    self:ask()
    self:refill()
    BBB:ShoppingRefresh()
end

function ups:paintHeader(view)
    local pick = view.header and view.header.builds
    if pick == nil then return end
    local builds, mark, at = self:builds(), {}, self.role
    for i, build in ipairs(builds) do
        mark[i] = build.id .. "=" .. tostring(build.untrusted)
        if at == nil and build.own then at = build.id end
    end
    at = at or builds[1] and builds[1].id
    mark = table.concat(mark, "\1")
    if pick._builds ~= mark then
        pick._builds = mark
        pick:SetItems(builds, at)
    elseif pick:Selected() ~= at then
        pick:Select(at, true)
    end
    setShown(pick, #builds > 0)
    view.header.named = #builds > 0 and not self.bare
    local age = self.who ~= nil and ask("AgeSinceText", self.met) or nil
    call(view.header.age, "SetUntrusted", age or "")
    setShown(view.header.age, age ~= nil)
end

function ups:layoutHeader(view, width)
    local header = view.header
    if header == nil or header.builds == nil then return 0 end
    local gap, least = themeSpace("md", 8), 160
    local x = header.named and math.ceil(textWidth(header.words)) + gap or 0
    local age = shownFlag(header.age) and math.ceil(textWidth(header.age)) + gap or 0
    -- The word gives way before the control does.
    if x + least + age > width then x = 0 end
    setShown(header.words, x > 0)
    pin(header.words, "LEFT", header, "TOPLEFT", 0, -math.floor(view.press / 2))
    pin(header.builds, "TOPLEFT", header, "TOPLEFT", x, 0)
    local room = math.min(math.max(1, width - x - age), math.max(least, math.floor(width * 0.6)))
    call(header.builds, "SetWidth", room)
    pin(header.age, "LEFT", header.builds, "RIGHT", gap, 0)
    call(header.age, "SetWidth", math.max(1, width - x - room - gap))
    header._shopHeight = view.press
    return view.press
end

-- What the list leaves out: each worn slot nothing is compared with, and why.
function ups:buildHint()
    local lines, list = {}, self.list
    for slot = 1, 18 do
        local why = list ~= nil and list.left[slot] or nil
        if why ~= nil then
            lines[#lines + 1] = ("%s: %s"):format(H.slotWord(slot) or tostring(slot),
                (TEXT.left[why] or TEXT.left.unread)())
        end
    end
    if #lines == 0 then return nil end
    return TEXT.notCompared() .. "\n" .. table.concat(lines, "\n")
end

-- ── What it says with no row ────────────────────────────────────────────────

function ups:emptyModel()
    self.working = { titleResolver = TEXT.reading }
    self.none = { titleResolver = TEXT.noneTitle }
    self.neutral = { titleResolver = TEXT.neutralTitle, becauseResolver = TEXT.upgradesNeutral }
    self.unnamed = { titleResolver = TEXT.noneTitle, becauseResolver = TEXT.unnamed }
    self.noPrices = { titleResolver = TEXT.noPricesTitle }
    return self.none
end

function ups:stateOf()
    if H.away() then return "empty", self:awayModel() end
    if #self.offers > 0 then return nil end
    if H.unpriced() then return "unsupported", H.noPool end
    local list = self.list
    local why = list ~= nil and list.why or nil
    if why == "prices" then
        if draw.scanComes() then return "working", self.working end
        return self:scanState(self.noPrices, TEXT.noPrices)
    end
    if why == "fault" then
        return "error", type(UI.StateModel) == "function" and UI.StateModel("error", "shopping") or nil
    end
    if list == nil or list.state ~= "done" or why == "sheet" or why == "wait" or self.late then
        return "working", self.working
    end
    local none = self.none
    if why == "talents" and self:builds() and not self.bare then
        none.becauseResolver = TEXT.talents
    elseif why == "record" then
        none.becauseResolver = function() return TEXT.logIn(self.name or "") end
    elseif why ~= nil then
        none.becauseResolver = self:builds() and (self.pickable or self.who ~= nil) and TEXT.levelPick or TEXT.level
    elseif list.unjudged > 0 then
        none.becauseResolver = function() return TEXT.unjudged(list.unjudged) end
    elseif next(list.left) ~= nil then
        none.becauseResolver = TEXT.wornLeft
    elseif list.lighter > 0 then
        none.becauseResolver = TEXT.lighter
    elseif self.hides then
        none.becauseResolver = nil
    else
        none.becauseResolver = self.who ~= nil and function() return TEXT.noneFor(self.name or "") end or TEXT.none
    end
    return "empty", none
end

function ups:prepareEmpty(view)
    local variant, model = self:stateOf()
    call(view.list, "SetState", variant, model)
end

-- ── The Upgrades tab (Retail) ───────────────────────────────────────────────

local retail = BBB.RetailUpgrades
if retail then
    local levels = H.newFeed({ id = "upgrades", tabKey = "UI_DOCK_TAB_UPGRADES", tabFallback = "Upgrades",
        wears = true, gives = "wornLevel", listMost = 370, sortKey = "buyout", sortDir = "asc" })
    levels.keyOf, levels.scope, levels.readAt = ups.keyOf, ups.scope, ups.readAt
    levels.emptyModel, levels.prepareEmpty, levels.lessWords = ups.emptyModel, ups.prepareEmpty, ups.lessWords
    levels.REASONS = ups.REASONS

    local function byLevel()
        return label("HOUSE_UP_BY_LEVEL", "Higher item level than equipped")
    end

    local function itemLevel() return label("HOUSE_UP_ITEM_LEVEL", "Item level") end
    local function noGear() return label("HOUSE_UP_NO_GEAR", "No current prices for gear by item level.") end
    local function unread() return label("HOUSE_UP_UNREAD", "Some equipped gear could not be read.") end

    levels.COLUMNS = {
        ups.COLUMNS[1],
        { key = "gain", titleKey = "HOUSE_UP_LEVEL_GAIN", titleFallback = "+iLvl", cell = "num",
            sample = "+999", required = true, hint = byLevel },
        ups.COLUMNS[3],
        { key = "wornLevel", titleKey = "HOUSE_UP_WORN", titleFallback = "Worn now", cell = "num", sample = "999" },
    }

    function levels:offered()
        return BBB.HOUSE_UPGRADES_TAB_ENABLED == true and retail.available()
    end

    function levels:idOf(row) return row.retailKey end
    function levels:terms(row) return 1, nil, nil, row.retailKey end
    function levels:sortable(key) return key == "gain" or key == "buyout" or key == "wornLevel" end

    function levels:before(a, b)
        if a[self.sortKey] ~= b[self.sortKey] then
            if self.sortDir == "desc" then return a[self.sortKey] > b[self.sortKey] end
            return a[self.sortKey] < b[self.sortKey]
        end
        if a.buyout ~= b.buyout then return a.buyout < b.buyout end
        if a.gain ~= b.gain then return a.gain > b.gain end
        return a.retailKey < b.retailKey
    end

    -- No first search or walk: each exact version waits for the player's pick.
    function levels:leads() return false end
    function levels:ready() return false end
    function levels:keeps(offer) return offer.list == self.list end
    function levels:onHeld(offer) offer.list = self.list end
    function levels:find() return self.list and not H.away() and self.list.rows or {} end
    function levels:paying(offer) H.payFor(self:scope(), offer.id, serverNow(), offer.key) end
    function levels:onBought() self.late = true end

    function levels:judge(task, result, buys, at, click)
        local offer = task.offer
        offer.readAt = at
        if not buys or not buys.total then
            if click then return "gone" end
            return self:emptied(offer, result)
        end
        local key = offer.row.retailKey
        local live = offer.list == self.list and offer.retailKey == key and task.retailKey == key
            and result and result.retailKey == key and buys.retailKey == key
            and buys.quantity == 1 and not buys.good and whole(buys.total) == buys.total and buys.total <= 10 ^ 12
            and retail.live(offer.row, buys.itemLink, buys.itemKey)
        if not live or click and (not offer.live or offer.live.worn ~= live.worn) then
            return self:lose(offer, "less")
        end
        if click and offer.total ~= buys.total then
            return offer.total and buys.total > offer.total and "dearer" or "reading"
        end
        live.buyout, live.at, live.ownAsOf, live.ownFromScan = buys.total, at, at, false
        offer.live, offer.total, offer.gone = live, buys.total, nil
        self.readGone[offer.id] = nil
    end

    function levels:ask()
        if not self.sighted then return end
        self.list = retail.list(function(list)
            if list == self.list then self:moved() end
        end)
        self:moved()
    end

    function levels:shown(on)
        if not on then
            retail.cancel()
            return
        end
        if not self.heard then
            self.heard = true
            H.hear()
            local function moved() self:ask() end
            ask("RegisterPriceSourcesListener", moved)
            ask("RegisterScanSnapshotListener", moved)
            H.ear({ "PLAYER_EQUIPMENT_CHANGED", "PLAYER_LEVEL_CHANGED", "PLAYER_SPECIALIZATION_CHANGED" },
                function(_, event, unit)
                    if event ~= "PLAYER_SPECIALIZATION_CHANGED" or BBB.PlainValue(unit) == "player" then moved() end
                end)
        end
        self:ask()
    end

    function levels:closed()
        retail.cancel()
        self.list = nil
        FEED.closed(self)
    end

    function levels:drawRow(row, task)
        local cells, model = row.cells, figures(task.offer)
        local below = draw.item(cells.item, { itemId = model.itemId, quality = own.itemQuality(model.itemId),
            retailKey = model.retailKey, link = model.link }, self.fold or self.dropped)
        call(cells.gain, "SetUntrusted", "+" .. model.gain)
        call(cells.wornLevel, "SetUntrusted", tostring(model.wornLevel))
        draw.money(cells.buyout, model.buyout)
        local words = self:wordOf(task) or H.join(H.slotWord(model.slot), ask("AgeSinceText", model.at))
        call(row.subline, "SetUntrusted", H.under(below, words))
    end

    local function change(was, now)
        if not was then return tostring(now) end
        return BBB.FormatLabel("HOUSE_UP_CHANGE", "%d to %d (+%d)", was, now, now - was)
    end

    function levels:facts(offer)
        local row = figures(offer)
        local out = {
            { words = TEXT.worn, item = function(cell)
                cell:BindItem(row.wornId, own.versionName(row.wornId), own.itemQuality(row.wornId), row.worn)
            end },
            { words = itemLevel, text = change(row.wornLevel, row.itemLevel) },
        }
        if row.stat then
            out[#out + 1] = { words = function() return row.stat end, text = change(row.wornMain, row.main) }
        end
        return out
    end

    function levels:hover(offer, write)
        local row = figures(offer)
        write:Pair(TEXT.worn(), (own.versionName(row.wornId)))
        for _, fact in ipairs(self:facts(offer)) do
            if fact.text then write:Pair(fact.words(), fact.text) end
        end
        write:Pair(TEXT.buyout(), ask("FormatMoneyIcons", row.buyout))
        write:Age(draw.phrase(row, nil, false))
    end

    function levels:build(view, root)
        self.view, view.provider = view, self:newProvider(self.COLUMNS, { key = "buyout", dir = "asc" })
        local header = UI.Frame(root, {})
        view.header, view.container.header = header, header
        header.words = UI.Label(header, { font = "body", color = "text.mid" })
        header.words:SetResolver(byLevel)
        header.spec = UI.Label(header, { font = "body", color = "text.hi" })
        header.expire = function() self:ask() end
    end

    function levels:paintHeader(view)
        local header = view.header
        call(header.spec, "SetUntrusted", self.list and self.list.spec or "")
        if type(UI.ArmPriceRetraction) == "function" then
            UI.ArmPriceRetraction(header, header.expire, true)
        end
    end

    function levels:layoutHeader(view, width)
        local header = view.header
        local gap = themeSpace("md", 8)
        header.words:SetResolver(byLevel)
        if textWidth(header.words) > width then header.words:SetResolver(itemLevel) end
        local space = width - math.ceil(textWidth(header.words)) - gap
        setShown(header.spec, space >= textWidth(header.spec))
        call(header.spec, "SetWidth", math.max(1, space))
        pin(header.words, "LEFT", header, "LEFT", 0, 0)
        pin(header.spec, "LEFT", header.words, "RIGHT", gap, 0)
        header._shopHeight = view.press
        return view.press
    end

    function levels:stateOf()
        if H.away() then return "empty", self:awayModel() end
        if #self.offers > 0 then return nil end
        if H.unpriced() then return "unsupported", H.noPool end
        local list = self.list
        if not list or list.state == "reading" then return "working", self.working end
        if list.why == "prices" then
            self.noPrices.becauseResolver = noGear
            return "empty", self.noPrices
        end
        if list.why == "fault" then return "error", UI.StateModel("error", "shopping") end
        self.none.becauseResolver = list.why == "unread" and unread
            or list.unjudged > 0 and function() return TEXT.unjudged(list.unjudged) end or nil
        return "empty", self.none
    end
end

-- ── The Market's side ───────────────────────────────────────────────────────
--
-- UI/MarketFrames.lua calls this once as it loads, with the model's operations and what it draws a
-- deal with, and takes it off BBB.
BBB._houseFeeds = function(model, drawn)
    market, draw = model, drawn
    local before = UI.MarketWantsScan
    UI.MarketWantsScan = function() return deals:wantsScan() or before() end
end
