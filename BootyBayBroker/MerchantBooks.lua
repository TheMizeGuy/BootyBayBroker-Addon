-- MerchantBooks.lua — what this character bought from the open merchant (Retail and WoW Forever),
-- whoever made the purchase: our press, the game's own window, a drag, another addon. It is read off
-- the bag readings VendorHistory.lua's visit makes anyway: what they gained of goods he sells for
-- gold, at his row's price, once the purse has fallen by as much. What our own press ordered needs no
-- such proof and has the price it was ordered at. Each unit comes off the player's own shopping lists as
-- it is counted, and the ledger hears one row an item when he closes. Goods bought back are the visit's,
-- and what a purchase of the website's books itself is left to it.
local _, BBB = ...

local ceil, floor, min, max, huge = math.ceil, math.floor, math.min, math.max, math.huge

local function callable(value) return type(value) == "function" end

local B = {}

-- How long goods and gold that arrived apart may still belong together; how long after the game last answered
-- a purchase the rest of a click may still arrive; and how long once it has refused as many purchases of the
-- click as are missing, in seconds.
B.GRACE, B.ORDER_SECONDS, B.TRAIL = 5, 10, 1.5
-- What other hands than our press's have asked merchants for and the game may still answer, oldest first: goods, as an
-- order has them, or a sale to be bought back (`back`); and how many of those it has refused, which it does not name. And
-- when one of each kind was last asked for, or still owed at an answer to anything: `handAt`, which goods that nobody was
-- heard to ask for move on too, and `backAt`.
B.others, B.othersDenied, B.handAt, B.backAt = {}, 0, -huge, -huge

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

--- A merchant opened: `visit` is VendorHistory.lua's record of him, whose `rows` and `bags` it reads anew as the game
--- says they moved. The books are kept with it: what he sells for gold by item (`sells`); what is proved (`here`: its
--- `units` and `total` copper, those `booked` and `entered`, and the units our presses `ordered`; `ids` in the order they came) and what it cost (`cost`);
--- what arrived and is not paid for yet, in the order it came (`waiting`); units bought back still to arrive (`back`);
--- what our own presses ordered (`orders`, with those of the merchant before that may still arrive) and when some of it
--- last came (`cameAt`); what a purchase of the website's books (`theirs`); and the gold that left and nothing here
--- explains, for the moment (`loose`, its last readings, the newest at the end), for good (`other`), and as the last
--- press of ours found it (`even`).
function BBB:MerchantBooksOpen(visit)
    B.enterAll(self, B.last)
    local orders = {}
    for _, order in ipairs(B.last ~= nil and B.last.orders or {}) do
        if self:MerchantOrderDue(order) then orders[#orders + 1] = order end
    end
    B.last = { visit = visit, sells = {}, here = {}, ids = {}, waiting = {}, back = {}, theirs = {},
        orders = orders, cost = 0, loose = { { copper = 0, at = 0 } }, other = 0, even = 0 }
    visit.books = B.last
    B.learn(B.last)
end

--- Whether our own press may buy a row of his (BBB:MerchantRows'): for gold alone, by this character, the
--- plain item, and some of it left.
function BBB.MerchantSells(row)
    return row.sold and not row.extended and row.price > 0 and row.version == nil
        and row.stock ~= false and row.stock ~= 0
end

-- What he asks for each of his goods, off the visit's reading of his rows. An item keeps its last
-- price once its row goes: the last of a few leaves his list before it is in the bags. Of two rows of one
-- item the one our press may buy counts, else the cheaper, which the purse cannot say was too dear.
function B.learn(books)
    local rows = books.visit.rows
    if rows == nil or books.rows == rows then return end
    books.rows = rows
    local seen = {}
    for _, row in ipairs(rows) do
        if row.price > 0 and not row.extended then
            local held, ours = seen[row.itemId], BBB.MerchantSells(row) == true
            if held == nil or ours and not held.ours
                or ours == held.ours and row.price / row.lot < held.price / held.lot then
                seen[row.itemId] = { price = row.price, lot = row.lot, name = row.name, ours = ours }
            end
        end
    end
    for id, sells in pairs(seen) do
        local held = books.sells[id]
        if held == nil or sells.ours or not held.ours then books.sells[id] = sells end
    end
end

-- What `units` cost by `sells`, an entry of the books' or an order.
function B.costOf(sells, units) return floor(sells.price * units / sells.lot + 0.5) end

--- What our press read of his rows in its click is the visit's from then on: they can move with no word of the
--- game's. An empty reading says nothing.
function BBB:MerchantRowsRead(rows)
    if self:MerchantVisitNow() == nil or rows[1] == nil then return end
    B.last.visit.rows = rows
    B.learn(B.last)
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
                local wants = line.itemId == itemId and not line.retailKey and (tonumber(line.suffix) or 0) == 0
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

-- `units` of the item were bought here, by `sells`: the order of ours they came for (`ordered`), else his price for it.
function B.book(self, books, id, units, sells, ordered)
    local row, copper = books.here[id], B.costOf(sells, units)
    if row == nil then
        row = { units = 0, total = 0, booked = 0, entered = 0, ordered = 0 }
        books.here[id] = row
        books.ids[#books.ids + 1] = id
    end
    row.name = sells.name or row.name
    row.units, row.total = row.units + units, row.total + copper
    if ordered then row.ordered = row.ordered + units end
    books.cost = books.cost + copper
    B.credit(self, id, units, sells.price / sells.lot)
end

-- `units` of the item came that no task of the website's bought: its own reading of the bags must not take them.
function B.notTheirs(self, id, units)
    if units > 0 and callable(self.VendorBuyOthersCame) then pcall(self.VendorBuyOthersCame, self, id, units) end
end

-- How many units of the item other hands have asked for since the game last had a word for `click`. It may have
-- refused all that is missing of it, so those are served first; none while the word may have been about another
-- hand's request of before it. Once he has closed nothing else books what was bought by hand, so of those only a
-- task's press, which books its own, is served before the order.
function B.askedSince(id, click, closed)
    local units = 0
    for _, other in ipairs(click.toldAt ~= nil and B.owed() or {}) do
        if other.at <= click.toldAt then return 0 end
        if other.itemId == id and (other.task or not closed) then units = units + other.units end
    end
    return units
end

-- Gives `units` that came to our own orders of the item that may still be due; answers what is left.
function B.toOrders(self, books, id, units, at)
    for _, order in ipairs(books.orders) do
        local due = order.itemId == id and self:MerchantOrderDue(order)
        local take = due and min(units - B.askedSince(id, order.click, books.closed), order.units - order.arrived) or 0
        if take > 0 then
            order.arrived, order.click.movedAt, books.cameAt = order.arrived + take, at, at
            B.heard()
            B.book(self, books, id, take, order, true)
            units = units - take
        end
    end
    return units
end

-- `units` more of the item are in the bags: bought back, of an order of our own, or bought by any other
-- hand, which waits for the purse to say so.
function B.arrived(self, books, id, units, at)
    local back = min(units, books.back[id] or 0)
    if back > 0 then
        books.back[id], units = books.back[id] - back, units - back
        B.heard()
    end
    local known = back + units
    units = B.toOrders(self, books, id, units, at)
    known = known - units
    B.notTheirs(self, id, known)
    if units < 1 then return end
    B.heard()
    local asked = B.came(id, units, at)
    if books.sells[id] ~= nil and not books.closed then
        books.waiting[#books.waiting + 1] = { id = id, units = units, sells = books.sells[id], at = at, asked = asked }
    end
end

-- What the bags gained between two readings of his goods, and of what our presses ordered before him, by
-- item: a stack that only moved gained nothing. While another hand is owed something, all they gained.
function B.arrivals(self, books, was, bags, at)
    local gained, wanted, any = {}, setmetatable({}, { __index = books.sells }), B.owed()[1] ~= nil
    for _, order in ipairs(books.orders) do wanted[order.itemId] = true end
    for key, held in pairs(bags.byKey) do
        if any or wanted[held.id] ~= nil then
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
function B.boughtBack(self, books, entry)
    B.heard()
    for i, other in ipairs(B.others) do
        if other.back then
            table.remove(B.others, i)
            break
        end
    end
    local id = tonumber(entry.itemId or entry.linkId)
    if id == nil then return end
    local units = max(1, tonumber(entry.qty) or 1)
    local whole = units
    for i = #books.waiting, 1, -1 do
        local held = books.waiting[i]
        local take = held.id == id and min(held.units, units) or 0
        held.units, units = held.units - take, units - take
        if held.units == 0 then table.remove(books.waiting, i) end
    end
    B.notTheirs(self, id, whole - units)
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

-- What all that waits costs, an item's units in one sum, here and as they are booked: the parts of a lot round
-- otherwise.
function B.asked(books)
    local units, sells, copper = {}, {}, 0
    for _, held in ipairs(books.waiting) do
        units[held.id], sells[held.id] = (units[held.id] or 0) + held.units, held.sells
    end
    for id, sum in pairs(units) do copper = copper + B.costOf(sells[id], sum) end
    return copper
end

-- The goods that wait are bought, from the `first` to the `last` of them.
function B.prove(self, books, first, last)
    local paid, byId = {}, {}
    for _ = first, last do
        local held = table.remove(books.waiting, first)
        local same = byId[held.id]
        if same ~= nil then
            same.units, same.sells = same.units + held.units, held.sells
        else
            byId[held.id], paid[#paid + 1] = held, held
        end
    end
    for _, held in ipairs(paid) do B.book(self, books, held.id, held.units, held.sells) end
end

-- Which of the goods that wait are paid for, the first and the last of them: all, once `paid` is what they cost; else
-- the oldest whose exact price has left the purse since one of its last readings. The whole sum can be short for a
-- while: the gold for a repair or for what our press brought is still to go, or greys were sold that no entry names.
-- What nobody was heard to ask for may have come from elsewhere, and any gold may be its price: only the sum proves it.
function B.paidFor(books, paid)
    local waiting, all = books.waiting, B.asked(books)
    if all > 0 and paid >= all then return 1, #waiting end
    for i = #books.loose, 1, -1 do
        for first = 1, #waiting do
            local left, last = paid - books.loose[i].copper, first
            while left > 0 and waiting[last] ~= nil and waiting[last].asked do
                left, last = left - B.costOf(waiting[last].sells, waiting[last].units), last + 1
            end
            if left == 0 and last > first then return first, last - 1 end
        end
    end
    return 1, 0
end

-- What waited longer than the grace belongs to nothing here: the goods came from elsewhere, and the
-- gold went elsewhere.
function B.expire(books, at)
    for i = #books.waiting, 1, -1 do
        if at - books.waiting[i].at > B.GRACE then table.remove(books.waiting, i) end
    end
    local loose = books.loose
    while loose[2] ~= nil and at - loose[2].at > B.GRACE do table.remove(loose, 1) end
    if loose[2] == nil and at - loose[1].at > B.GRACE then
        books.other, loose[1].copper = books.other + loose[1].copper, 0
    end
end

function B.settle(self, books, was, bags, removed)
    local at = B.now()
    B.learn(books)
    B.expire(books, at)
    for _, entry in ipairs(removed or {}) do B.boughtBack(self, books, entry) end
    if was ~= bags then B.arrivals(self, books, was, bags, at) end
    local paid, cost, loose = B.unexplained(books), books.cost, books.loose
    if paid == nil then return end
    B.prove(self, books, B.paidFor(books, paid))
    paid = paid - (books.cost - cost)
    if paid ~= loose[#loose].copper then loose[#loose + 1] = { copper = paid, at = at } end
end

-- The books moved: MerchantBuy.lua weighs what its last press says of this game.
function B.tell(self)
    if callable(self.MerchantBuySettled) then self:MerchantBuySettled() end
end

--- One reading of the visit's: what arrived between the bags `was` and `bags`, the sales the player
--- bought back since (`removed`, the buyback list's entries), and what the purse now proves. Called
--- after the visit has recorded what it sold.
function BBB:MerchantBooksSettle(visit, was, bags, removed)
    if visit.books == nil then return end
    B.settle(self, visit.books, was, bags, removed)
    B.tell(self)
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
    if visit.books ~= nil then B.prove(self, visit.books, 1, #visit.books.waiting) end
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
            local copper = floor((row.total - row.entered) * units / (row.units - row.booked) + 0.5)
            row.booked, row.entered = row.booked + units, row.entered + copper
            local held = books.visit.bags.byKey["i:" .. id]
            books.enter(self, "vendor_purchase_observed", id, row.name or held ~= nil and held.name or nil, units, copper)
        end
    end
end

--- The visit is over: one ledger row an item, written by `enter`.
function BBB:MerchantBooksClose(visit, enter)
    local books = visit.books
    if books == nil then return end
    local waiting = books.waiting
    books.closed, books.enter, books.waiting = true, enter, {}
    for _, held in ipairs(waiting) do
        if held.asked then B.toOrders(self, books, held.id, held.units, held.at) end
    end
    B.enterAll(self, books)
end

-- How many purchases of `click` have not come.
function B.missing(click)
    local n = 0
    for _, order in ipairs(click.orders) do n = n + ceil((order.units - order.arrived) / order.each) end
    return n
end

-- Whether the game has refused as many purchases of `click` as are missing. One word of it is about one
-- purchase and names none, so with fewer the others may still come; and it may be about what another hand asked for
-- from ten seconds before the click on, or was still owed then.
function B.refused(click)
    return click.denied == huge or click.denied >= B.missing(click)
        and max(B.handAt, B.backAt) < click.at - B.ORDER_SECONDS
end

-- What other hands are still owed: nothing any more once the game has refused as many as are left, or been silent for ten
-- seconds.
function B.owed()
    if B.othersDenied >= #B.others or B.now() - max(B.handAt, B.backAt) > B.ORDER_SECONDS then
        B.others, B.othersDenied = {}, 0
    end
    return B.others
end

-- Another hand's `units` of the item are in the bags: off what it is owed, oldest first. With none of that asked for they
-- are a sale's bought back, where one is on its way. Answers whether any was asked for.
function B.came(id, units, at)
    local still, left, back = {}, units, false
    for _, other in ipairs(B.owed()) do
        local take = other.itemId == id and min(left, other.units) or 0
        other.units, left, back = other.units - take, left - take, back or other.back == true
        if other.back or other.units > 0 then still[#still + 1] = other end
    end
    B.others = still
    if back and left == units then B.backAt = at else B.handAt = at end
    return left < units
end

-- The game answered a request. It answers them in their order, one after another, and whose this one was is not sure, so
-- all that is due may have been waiting behind it.
function B.heard()
    for _, other in ipairs(B.owed()) do B[other.back and "backAt" or "handAt"] = B.now() end
    for _, order in ipairs(B.last ~= nil and B.last.orders or {}) do
        if BBB:MerchantOrderDue(order) then order.click.heardAt = B.now() end
    end
end

--- Whether more of `order` (MerchantOrdered's) may still arrive, and for how many seconds if the game says
--- nothing more: the one clock of every wait for a purchase of ours.
function BBB:MerchantOrderDue(order)
    if order.arrived >= order.units then return false, 0 end
    local click = order.click
    local till = B.refused(click) and max(click.movedAt or 0, click.refusedAt) + B.TRAIL
        or click.heardAt + B.ORDER_SECONDS
    return till > B.now(), till - B.now()
end

--- Whether goods our own presses ordered are still on their way.
function BBB:MerchantOrderOwed()
    for _, order in ipairs(B.last ~= nil and B.last.orders or {}) do
        if self:MerchantOrderDue(order) then return true end
    end
    return false
end

--- Whether the game may still answer a purchase made at a merchant, by our presses or by another hand, so that its red
--- words are worth hearing, and the bags worth reading after he closed.
function BBB:MerchantAnswersDue() return self:MerchantOrderOwed() or B.owed()[1] ~= nil end

--- The bags of a visit already closed, read again for what our own press ordered there: one more row
--- once all of it is in, or at the next merchant or the session's end for a part.
function BBB:MerchantBooksLate(visit, was, bags)
    local books = visit.books
    if books == nil or books ~= B.last then return end
    B.arrivals(self, books, was, bags, B.now())
    if not self:MerchantOrderOwed() then B.enterAll(self, books) end
    B.tell(self)
end

--- The session ends with goods of ours on their way: they are in the bags at the next login, so they
--- come off the lists now, or the next visit would sell them again. Of a click the game refused in part nobody
--- says which part, so it all does; one refused whole, and with it all that another hand was owed, stays on them. The
--- ledger hears nothing of either.
function BBB:MerchantBooksLogout()
    B.enterAll(self, B.last)
    local coming = {}
    for _, order in ipairs(B.last ~= nil and B.last.orders or {}) do
        if self:MerchantOrderDue(order) and order.click.denied < B.missing(order.click) + #B.owed() - B.othersDenied then
            coming[#coming + 1] = order
        end
    end
    for _, order in ipairs(coming) do
        local units = order.units - order.arrived
        order.arrived = order.units
        B.credit(self, order.itemId, units, order.price / order.lot)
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

--- Our own press is about to buy `units` of the item at the open merchant, at `price` for `lot` of them (his own
--- where none is given): they need no other proof than to arrive. Answers the order, whose `arrived` counts them;
--- `each`, what one purchase of it brings, is the press's to set. `beside`: another order of the same click, whose
--- `click` it shares; `click.asking` is true while the press makes its calls. Nil with no merchant open.
function BBB:MerchantOrdered(itemId, units, beside, price, lot)
    local visit = self:MerchantVisitNow()
    if visit == nil then return nil end
    local books, sells = B.last, B.last.sells[itemId] or {}
    local click = beside ~= nil and beside.click or { orders = {}, at = B.now(), heardAt = B.now(), denied = 0 }
    local order = { itemId = itemId, units = units, each = units, arrived = 0, visit = visit, click = click,
        price = price or sells.price or 0, lot = lot or sells.lot or 1, name = sells.name }
    -- The gold for what came a moment ago may still be to go.
    if click.at - (books.cameAt or -huge) > B.ORDER_SECONDS then books.even = B.drift(books) end
    click.orders[#click.orders + 1], books.orders[#books.orders + 1] = order, order
    return order
end

--- The open merchant was asked for `count` units, or a lot, of his row `index` by a call of the game's
--- (VendorHistory.lua hears each): by another hand than our press's, unless that is making its calls right now.
function BBB:MerchantAskedFor(index, count)
    local last = B.last ~= nil and B.last.orders[#B.last.orders] or nil
    if last ~= nil and last.click.asking then return end
    local asked = { units = 1 }
    for _, row in ipairs(callable(self.MerchantRows) and self:MerchantRows() or {}) do
        if row.index == index then
            asked = { itemId = row.itemId, units = count or row.lot, price = row.price, lot = row.lot }
        end
    end
    B.owe(self, asked)
end

--- What he was just asked for was asked by a press of a website's task.
function BBB:MerchantTaskAsked()
    local asked = B.others[#B.others]
    if asked ~= nil then asked.task = true end
end

--- He was asked to give a sale back.
function BBB:MerchantAskedBack() B.owe(self, { back = true, units = 0 }) end

function B.owe(self, asked)
    asked.each = asked.units
    -- A word of this very moment is the client's own about this request, said inside the call: it goes with it.
    if B.othersDeniedAt ~= B.now() then B.owed() end
    table.insert(B.others, asked)
    asked.at = B.now()
    B[asked.back and "backAt" or "handAt"] = asked.at
    if callable(self.MerchantBuyHears) then self:MerchantBuyHears() end
end

--- Whether no other hand asked a merchant for goods or got some, or was still owed an answer, from ten seconds before
--- the click that made `order` on: then what has come of that click, and what the game has said of it, is its own.
function BBB:MerchantClickAlone(order) return B.handAt < order.click.at - B.ORDER_SECONDS end

--- The game said in red that it refuses a purchase, by a text of its own for that or, with `maybe`, by one it has
--- for other things too. It names no goods and answers in their order, so the oldest click with a purchase missing
--- that no word was about takes it (`told`), else what another hand asked for. Whether it ends the wait is
--- asked as that is (B.refused): a word that the client says itself comes before the call it is about is heard of.
function BBB:MerchantOrderRefused(maybe)
    for _, order in ipairs(B.last ~= nil and B.last.orders or {}) do
        local click = order.click
        if self:MerchantOrderDue(order) and click.denied < B.missing(click) then
            click.told, click.toldAt = true, B.now()
            B.heard()
            if not maybe then click.denied, click.refusedAt = click.denied + 1, B.now() end
            return
        end
    end
    B.heard()
    if not maybe then B.othersDenied, B.othersDeniedAt = B.othersDenied + 1, B.now() end
end

--- The client blocked our press: what is missing of the click that made `order` was never asked for.
function BBB:MerchantOrderBlocked(order)
    order.click.denied, order.click.refusedAt = huge, B.now()
end

-- The copper gone since he opened that nothing on record explains, given up for good or not.
function B.drift(books)
    local paid = B.unexplained(books)
    return paid ~= nil and paid + books.other or nil
end

--- Whether as much has gone from the purse at `visit`, closed or not, as what came for our presses cost, with not
--- a copper more or less. False where the purse cannot be read or another merchant has opened since.
function BBB:MerchantPaidUp(visit)
    local books = visit.books
    return books ~= nil and books == B.last and books.even ~= nil and B.drift(books) == books.even
end

-- `fn(order, units, seconds)` for each order of ours that was made at a merchant before the open one and may
-- still arrive, and for what another hand asked for: the units still out, and for how long if the game says nothing more.
function B.eachComing(self, fn)
    for _, order in ipairs(B.last ~= nil and B.last.orders or {}) do
        local due, left = self:MerchantOrderDue(order)
        if due and order.visit ~= B.last.visit then fn(order, order.units - order.arrived, left) end
    end
    for _, other in ipairs(B.owed()) do
        if other.itemId ~= nil then fn(other, other.units, max(B.handAt, B.backAt) + B.ORDER_SECONDS - B.now()) end
    end
end

-- Whether goods may be for the need others are on their way for: the same, or what crafts take in their place.
function B.standsFor(self, a, b)
    if a == b or not callable(self.CraftStandsFor) then return a == b end
    local ok, stands = pcall(self.CraftStandsFor, self, a, b)
    return ok and stands == true
end

--- How many units of the item are not to buy now because our own presses ordered them at a merchant before the open
--- one, or another hand at any, and for how many seconds at most: those of the item, and all of it where what is on its
--- way may be for the same need (BBB:CraftStandsFor).
function BBB:MerchantStillComing(itemId)
    local units, seconds = 0, 0
    B.eachComing(self, function(order, out, left)
        if B.standsFor(self, order.itemId, itemId) then
            units, seconds = units + (order.itemId == itemId and out or huge), max(seconds, left)
        end
    end)
    return units, seconds
end

--- What those orders have still to take of the purse and the bags, `{ { itemId, units, copper, each } }`, and for how
--- many seconds at most.
function BBB:MerchantPromised()
    local out, seconds = {}, 0
    B.eachComing(self, function(order, units, left)
        out[#out + 1] = { itemId = order.itemId, units = units, copper = B.costOf(order, units), each = order.each }
        seconds = max(seconds, left)
    end)
    return out, seconds
end

--- How many units of the item another hand bought here that are in the bags while the purse has still to speak for
--- them, and for how many seconds at most: they are off no list yet.
function BBB:MerchantUnpaid(itemId)
    local units, seconds = 0, 0
    for _, held in ipairs(self:MerchantVisitNow() ~= nil and B.last.waiting or {}) do
        local left = held.at + B.GRACE - B.now()
        if held.id == itemId and left >= 0 then units, seconds = units + held.units, max(seconds, left) end
    end
    return units, seconds
end

--- How many of the item this character bought at the merchant open now, by whatever hand, those the
--- purse has still to speak for included.
function BBB:MerchantBoughtHere(itemId)
    if self:MerchantVisitNow() == nil then return 0 end
    local row = B.last.here[itemId]
    local units = row ~= nil and row.units or 0
    for _, held in ipairs(B.last.waiting) do
        if held.id == itemId then units = units + held.units end
    end
    return units
end

--- A purchase that books `units` of the item in the ledger itself (a task of the website's): they are
--- left out of the visit's rows. Answers how many of them the last visit booked as it closed, those our own
--- press ordered aside, which the caller leaves out instead.
function BBB:MerchantBooksClaim(itemId, units)
    local books = B.last
    if books == nil then return 0 end
    local row = books.here[itemId]
    if books.closed then
        local had = row ~= nil and min(units, row.units - row.ordered - (books.theirs[itemId] or 0)
            - (row.claimed or 0)) or 0
        if had > 0 then row.claimed = (row.claimed or 0) + had end
        return max(0, had)
    end
    books.theirs[itemId] = (books.theirs[itemId] or 0) + units
    return 0
end
