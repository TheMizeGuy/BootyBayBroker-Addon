-- MerchantBooks.lua — what this character bought from the open merchant (Retail and WoW Forever),
-- whoever made the purchase: our press, the game's own window, a drag, another addon. It is read off
-- the bag readings VendorHistory.lua's visit makes anyway: what they gained of goods he sells for
-- gold, at his row's price, once the purse has fallen by as much. Each unit comes off the player's
-- own shopping lists as it is proved, and the ledger hears one row an item when he closes. Goods
-- bought back are the visit's, and what a purchase of the website's books itself is left to it.
local _, BBB = ...

local floor, min, max = math.floor, math.min, math.max

local function callable(value) return type(value) == "function" end

local B = {}

-- How long goods and gold that arrived apart may still belong together; how long an order of our own may
-- go without anything arriving, and how long goods may still trail the game's word that some of it is
-- refused, in seconds.
B.GRACE, B.ORDER_SECONDS, B.TRAIL = 5, 10, 1.5

function B.now()
    local ok, now = false, nil
    if callable(_G.GetTime) then ok, now = pcall(_G.GetTime) end
    return ok and tonumber(BBB.PlainValue(now)) or 0
end

function B.purse()
    local ok, copper = false, nil
    if callable(_G.GetMoney) then ok, copper = pcall(_G.GetMoney) end
    return ok and tonumber(BBB.PlainValue(copper)) or nil
end

--- A merchant opened: `visit` is VendorHistory.lua's record of him, whose `rows` and `bags` it reads
--- anew as the game says they moved. The books are kept with it: what he sells for gold by item
--- (`sells`), what is proved (`here`: its `units`, their `total` copper and how many are `booked`; `ids`
--- in the order they came), what arrived and is not paid for yet (`waiting`), units bought back still to
--- arrive (`back`), what our own presses ordered (`orders`, with those of the merchant before that may
--- still arrive), what a purchase of the website's books (`theirs`), what the proved goods cost (`cost`),
--- and gold that left and nothing here explains: for the moment (`loose`, since `looseAt`), and for good
--- (`other`).
function BBB:MerchantBooksOpen(visit)
    B.enterAll(self, B.last)
    local orders = {}
    for _, order in ipairs(B.last ~= nil and B.last.orders or {}) do
        if self:MerchantOrderDue(order) then orders[#orders + 1] = order end
    end
    B.last = { visit = visit, sells = {}, here = {}, ids = {}, waiting = {}, back = {}, theirs = {},
        orders = orders, cost = 0, loose = 0, looseAt = 0, other = 0 }
    visit.books = B.last
    B.learn(B.last)
end

-- What he asks for each of his goods, off the visit's reading of his rows. An item keeps its last
-- price once its row goes: the last of a few leaves his list before it is in the bags. Two rows of
-- one item count at the cheaper, which the purse cannot say was too dear.
function B.learn(books)
    local rows = books.visit.rows
    if rows == nil or books.rows == rows then return end
    books.rows = rows
    local seen = {}
    for _, row in ipairs(rows) do
        if row.price > 0 and not row.extended then
            local held = seen[row.itemId]
            if held == nil or row.price / row.lot < held.price / held.lot then
                seen[row.itemId] = { price = row.price, lot = row.lot, name = row.name }
            end
        end
    end
    for id, sells in pairs(seen) do books.sells[id] = sells end
end

function B.costOf(books, id, units)
    local sells = books.sells[id]
    return floor(sells.price * units / sells.lot + 0.5)
end

-- ── The player's lists ──────────────────────────────────────────────────────

-- `units` of the item off the player's own shopping lists, each line up to what it still wants past what
-- the player took off it as held (BBB:ShoppingStockOffset): of the lines Shopping leaves to a merchant at
-- `price` for one those the player typed first, since the next press counts what is held on one of its own; then
-- any other that names the plain item. Neither Watch's list is among them nor one a press on another character
-- wrote, whose need these goods do not reach.
function B.credit(self, itemId, units, price)
    if not callable(self.ShoppingLocalLists) or not callable(self.ShoppingLocalRecordBought) then return end
    local marked = {}
    if callable(self.ShoppingAtMerchant) then
        local ok, asked = pcall(self.ShoppingAtMerchant, self, { [itemId] = price })
        asked = ok and type(asked) == "table" and asked[itemId] or nil
        for _, key in ipairs(asked and asked.keys or {}) do marked[key] = true end
    end
    local ok, lists = pcall(self.ShoppingLocalLists, self)
    if not ok or type(lists) ~= "table" then return end
    local left = units
    local function passOf(line)
        if marked[line.key] ~= true then return 3 end
        return callable(self.BoughtOnLine) and self:BoughtOnLine(line) > 0 and 2 or 1
    end
    for pass = 1, 3 do
        for _, list in ipairs(lists) do
            for _, line in ipairs(not list.others and list.lines or {}) do
                local wants = line.itemId == itemId and (tonumber(line.suffix) or 0) == 0
                    and tonumber(line.remaining) or 0
                if wants > 0 and callable(self.ShoppingStockOffset) then
                    local read, held = pcall(self.ShoppingStockOffset, self, line.key)
                    wants = wants - (read and tonumber(held) or 0)
                end
                if wants > 0 and left > 0 and passOf(line) == pass then
                    local take = min(wants, left)
                    local fine, wrote = pcall(self.ShoppingLocalRecordBought, self, line.key, take)
                    if fine and wrote == true then left = left - take end
                end
            end
        end
    end
    if left < units and callable(self.ShoppingRefresh) then pcall(self.ShoppingRefresh, self) end
end

-- ── The proof ───────────────────────────────────────────────────────────────

-- `units` of the item were bought here.
function B.book(self, books, id, units)
    local sells, copper = books.sells[id], B.costOf(books, id, units)
    local row = books.here[id]
    if row == nil then
        row = { units = 0, total = 0, booked = 0 }
        books.here[id] = row
        books.ids[#books.ids + 1] = id
    end
    row.name = sells.name or row.name
    row.units, row.total = row.units + units, row.total + copper
    books.cost = books.cost + copper
    B.credit(self, id, units, sells.price / sells.lot)
end

-- `units` more of the item are in the bags: bought back, of an order of our own, or bought by any other
-- hand, which waits for the purse to say so.
function B.arrived(self, books, id, units, at)
    local back = min(units, books.back[id] or 0)
    if back > 0 then books.back[id], units = books.back[id] - back, units - back end
    for _, order in ipairs(books.orders) do
        local take = order.itemId == id and self:MerchantOrderDue(order) and min(units, order.units - order.arrived) or 0
        if take > 0 then
            order.arrived, order.movedAt = order.arrived + take, at
            B.book(self, books, id, take)
            units = units - take
        end
    end
    if units > 0 and not books.closed then
        local held = books.waiting[id] or { units = 0 }
        books.waiting[id] = held
        held.units, held.at = held.units + units, at
    end
end

-- What the bags gained of his goods between two readings, by item: a stack that only moved gained
-- nothing.
function B.arrivals(self, books, was, bags, at)
    local gained = {}
    for key, held in pairs(bags.byKey) do
        if books.sells[held.id] ~= nil then
            local before = was.byKey[key]
            gained[held.id] = (gained[held.id] or 0) + held.count - (before and before.count or 0)
        end
    end
    for key, held in pairs(was.byKey) do
        if gained[held.id] ~= nil and bags.byKey[key] == nil then
            gained[held.id] = gained[held.id] - held.count
        end
    end
    for id, units in pairs(gained) do
        if units > 0 then B.arrived(self, books, id, units, at) end
    end
end

-- A sale bought back brings its goods in at what it sold for, never at his row's price: those that
-- arrived ahead of the list's word leave the ones waiting to be proved.
function B.boughtBack(books, entry)
    local id = tonumber(entry.itemId or entry.linkId)
    if id == nil then return end
    local units = max(1, tonumber(entry.qty) or 1)
    local held = books.waiting[id]
    if held ~= nil then
        local take = min(held.units, units)
        held.units, units = held.units - take, units - take
        if held.units == 0 then books.waiting[id] = nil end
    end
    books.back[id] = (books.back[id] or 0) + units
end

-- The copper that left the purse and that no sale, buyback, repair or proved purchase explains, or
-- nil where the purse cannot be read.
function B.unexplained(books)
    local visit, now = books.visit, B.purse()
    if now == nil or visit.openMoney == nil then return nil end
    return visit.openMoney + visit.recorded - visit.buybackCost - (visit.repairs or 0)
        - books.cost - books.other - now
end

function B.asked(books)
    local copper = 0
    for id, held in pairs(books.waiting) do copper = copper + B.costOf(books, id, held.units) end
    return copper
end

function B.proveAll(self, books)
    local waiting = books.waiting
    books.waiting = {}
    for id, held in pairs(waiting) do B.book(self, books, id, held.units) end
end

-- What waited longer than the grace belongs to nothing here: the goods came from elsewhere, and the
-- gold went elsewhere.
function B.expire(books, at)
    for id, held in pairs(books.waiting) do
        if at - held.at > B.GRACE then books.waiting[id] = nil end
    end
    if books.loose ~= 0 and at - books.looseAt > B.GRACE then
        books.other, books.loose = books.other + books.loose, 0
    end
end

--- One reading of the visit's: what arrived between the bags `was` and `bags`, the sales the player
--- bought back since (`removed`, the buyback list's entries), and what the purse now proves. Called
--- after the visit has recorded what it sold.
function BBB:MerchantBooksSettle(visit, was, bags, removed)
    local books, at = visit.books, B.now()
    if books == nil then return end
    B.learn(books)
    B.expire(books, at)
    for _, entry in ipairs(removed or {}) do B.boughtBack(books, entry) end
    if was ~= bags then B.arrivals(self, books, was, bags, at) end
    local paid = B.unexplained(books)
    if paid == nil then return end
    local asked = B.asked(books)
    if asked > 0 and paid >= asked then
        B.proveAll(self, books)
        paid = paid - asked
    end
    if paid ~= books.loose then books.loose, books.looseAt = paid, at end
end

--- What the goods bought at `visit` cost, in copper, and what those still waiting for the purse's
--- word would: for the proof of a sale the purse alone can make.
function BBB:MerchantBooksSpent(visit)
    local books = visit.books
    if books == nil then return 0, 0 end
    return books.cost, B.asked(books)
end

--- The purse has proved a sale and the goods still waiting together.
function BBB:MerchantBooksProve(visit)
    if visit.books ~= nil then B.proveAll(self, visit.books) end
end

-- ── The ledger ──────────────────────────────────────────────────────────────

-- A closed visit's row an item, each less what was booked already and what a purchase of the website's
-- books itself. `books.enter` is VendorHistory.lua's one way into the ledger.
function B.enterAll(self, books)
    if books == nil or not books.closed then return end
    for _, id in ipairs(books.ids) do
        local row = books.here[id]
        local units = row.units - row.booked - (books.theirs[id] or 0)
        if units > 0 then
            row.booked = row.booked + units
            local held = books.visit.bags.byKey["i:" .. id]
            books.enter(self, "vendor_purchase_observed", id, row.name or held ~= nil and held.name or nil, units,
                floor(row.total * units / row.units + 0.5))
        end
    end
end

--- The visit is over: one ledger row an item, written by `enter`.
function BBB:MerchantBooksClose(visit, enter)
    local books = visit.books
    if books == nil then return end
    books.closed, books.enter, books.waiting = true, enter, {}
    B.enterAll(self, books)
end

--- Whether more of `order` (MerchantOrdered's) may still arrive, and for how many seconds if nothing
--- does: the one clock of every wait for a purchase of ours.
function BBB:MerchantOrderDue(order)
    if order.arrived >= order.units then return false, 0 end
    local from, wait = max(order.at, order.movedAt or 0), B.ORDER_SECONDS
    if order.refusedAt ~= nil then from, wait = max(from, order.refusedAt), B.TRAIL end
    local left = from + wait - B.now()
    return left > 0, left
end

--- Whether goods our own presses ordered are still on their way, so that a bag reading after the
--- merchant closed is worth making.
function BBB:MerchantOrderOwed()
    for _, order in ipairs(B.last ~= nil and B.last.orders or {}) do
        if self:MerchantOrderDue(order) then return true end
    end
    return false
end

--- The bags of a visit already closed, read again for what our own press ordered there: one more row
--- once all of it is in, or at the next merchant or the session's end for a part.
function BBB:MerchantBooksLate(visit, was, bags)
    local books = visit.books
    if books == nil or books ~= B.last then return end
    B.arrivals(self, books, was, bags, B.now())
    if not self:MerchantOrderOwed() then B.enterAll(self, books) end
end

--- The session ends with goods of ours on their way: they are in the bags at the next login, so they
--- come off the lists now, or the next visit would sell them again. The ledger hears nothing of those.
function BBB:MerchantBooksLogout()
    B.enterAll(self, B.last)
    for _, order in ipairs(B.last ~= nil and B.last.orders or {}) do
        if self:MerchantOrderDue(order) then
            local sells, units = B.last.sells[order.itemId], order.units - order.arrived
            order.arrived = order.units
            B.credit(self, order.itemId, units, sells and sells.price / sells.lot or 0)
        end
    end
end

-- ── What our presses ask ────────────────────────────────────────────────────

--- The visit of the merchant open now, or nil: `serial`, `rows` (BBB:MerchantRows' answer) and `bags`
--- (the carried bags, `byKey` each with its item's `id` and `count`), both new tables whenever they were
--- read again. Read it only.
function BBB:MerchantVisitNow()
    local visit = B.last and B.last.visit
    return visit ~= nil and visit.open == true and visit or nil
end

--- Our own press is about to buy `units` of the item at the open merchant: they need no other proof
--- than to arrive. Answers the order, whose `arrived` counts them and whose `movedAt` says when the
--- last came; its `refusedAt` is the press's to set. Nil with no merchant open.
function BBB:MerchantOrdered(itemId, units)
    local visit = self:MerchantVisitNow()
    if visit == nil then return nil end
    local order = { itemId = itemId, units = units, arrived = 0, at = B.now(), visit = visit }
    B.last.orders[#B.last.orders + 1] = order
    return order
end

--- How many of the item our own presses ordered at a merchant before the open one and may still
--- arrive, and for how many seconds at most.
function BBB:MerchantStillComing(itemId)
    local units, seconds = 0, 0
    for _, order in ipairs(B.last ~= nil and B.last.orders or {}) do
        local due, left = self:MerchantOrderDue(order)
        if due and order.itemId == itemId and order.visit ~= B.last.visit then
            units, seconds = units + order.units - order.arrived, max(seconds, left)
        end
    end
    return units, seconds
end

--- How many of the item this character bought at the merchant open now, by whatever hand, those the
--- purse has still to speak for included.
function BBB:MerchantBoughtHere(itemId)
    if self:MerchantVisitNow() == nil then return 0 end
    local row, held = B.last.here[itemId], B.last.waiting[itemId]
    return (row ~= nil and row.units or 0) + (held ~= nil and held.units or 0)
end

--- A purchase that books `units` of the item in the ledger itself (a task of the website's): they are
--- left out of the visit's rows. Answers how many of them the last visit booked as it closed, which
--- the caller leaves out instead.
function BBB:MerchantBooksClaim(itemId, units)
    local books = B.last
    if books == nil then return 0 end
    local row = books.here[itemId]
    if books.closed then
        local had = row ~= nil and min(units, row.booked - (row.claimed or 0)) or 0
        if had > 0 then row.claimed = (row.claimed or 0) + had end
        return max(0, had)
    end
    books.theirs[itemId] = (books.theirs[itemId] or 0) + units
    return 0
end
