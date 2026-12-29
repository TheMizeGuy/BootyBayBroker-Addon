-- GoldSources.lua — Retail and WoW Forever (`_Mainline.toc` alone lists it): where the change on the
-- Dashboard's Change tile came from, for that tile's hover (UI/ViewDashboard.lua). What was traded at
-- the auction house and at merchants the Ledger holds. This file books the rest it can name for the
-- character playing, by hour and by day: quest rewards and looted coin, and gold mailed and traded.
-- The book is a note in the character's Dashboard snapshot, where another character's page reads it.
--
-- The tile counts the purse and what the mailbox was last read to hold (Mail.lua's sweep), so at the
-- mailbox whatever moves the two together is gold mailed, and gold taken out of a letter is none. What
-- a sale's letter brought is in there too: the Ledger says how much (`house`), and the sum takes it off.
-- The Ledger's own figures are written into the note with the rest, for the other characters' pages.
local _, BBB = ...

local S = {
    VERSION = "1", HOUR = 3600, DAY = 86400, SAFE = 2 ^ 53,
    -- How far back each scale is kept: a week and the day its first balance may be from, and a month.
    HOURS = 194, DAYS = 31,
    -- How long after a mailbox or a trade closed its gold may still move.
    SETTLE = 5,
    COLUMNS = { "quests", "mail", "net", "house", "merchants" },
    -- Other characters' notes as read, each kept while its text is the same.
    parsed = {},
}

local function callable(value) return type(value) == "function" end

local function ask(name, ...)
    local fn = BBB[name]
    if not callable(fn) then return nil end
    local ok, a, b = pcall(fn, BBB, ...)
    if ok then return a, b end
    return nil
end

-- A whole number the client or a saved file gave, sign and all, or nil.
function S.whole(value)
    value = tonumber((BBB.PlainValue(value)))
    if value == nil or value ~= value or value >= S.SAFE or value <= -S.SAFE then return nil end
    return value < 0 and -math.floor(-value) or math.floor(value)
end

function S.client(name)
    return S.whole((BBB.ClientCall(rawget(_G, name))))
end

-- Whether something that closed at `at` may still have gold on its way.
function S.lately(at)
    return (S.client("GetTime") or 0) - at <= S.SETTLE
end

local function dayOf(at)
    local ok, day = pcall(BBB.LocalDayIndex, at)
    return ok and type(day) == "number" and day or math.floor(at / S.DAY)
end

-- The hour ("h") or the player's own day ("d") an instant falls in, as the gold history counts them.
function S.bucket(scale, at)
    return scale == "d" and dayOf(at) or math.floor(at / S.HOUR)
end

-- ── The book and its note ───────────────────────────────────────────────────

function S.zeros()
    local out = {}
    for _, column in ipairs(S.COLUMNS) do out[column] = 0 end
    return out
end

function S.cell(held, scale, index)
    local cell = held[scale][index]
    if cell == nil then
        cell = S.zeros()
        held[scale][index] = cell
    end
    return cell
end

-- "1;<since>;<mail>;<at>:<gold>:<sales>;<amount>.<amount>;<h or d><index>:<one of each COLUMNS>;...": when
-- the book began; how much of the mailbox is in it, empty before its first whole reading; when that one
-- was, the gold it found and what of it sales had brought; the outbid gold lying there; and a cell for
-- each hour and day with anything in it. Nil for a text of any other shape.
function S.unpack(text)
    if type(text) ~= "string" then return nil end
    local version, since, mail, first, refunds, rest =
        text:match("^(%w+);(%d+);(%d*);([%d:]*);([%d%.]*)(.*)$")
    if version ~= S.VERSION then return nil end
    local held = { since = S.whole(since) or 0, mail = S.whole(mail), refunds = {}, h = {}, d = {} }
    local at, gold, sales = first:match("^(%d+):(%d+):(%d+)$")
    if at ~= nil then
        held.first = { at = S.whole(at) or 0, gold = S.whole(gold) or 0, sales = S.whole(sales) or 0 }
    end
    for amount in refunds:gmatch("%d+") do
        amount = tonumber(amount)
        held.refunds[amount] = (held.refunds[amount] or 0) + 1
    end
    for scale, index, columns in rest:gmatch(";([hd])(%d+):([%d,%-]+)") do
        local cell, i = S.cell(held, scale, tonumber(index)), 0
        for amount in columns:gmatch("%-?%d+") do
            i = i + 1
            if S.COLUMNS[i] ~= nil then cell[S.COLUMNS[i]] = S.whole(amount) or 0 end
        end
    end
    return held
end

function S.pack(held)
    local refunds, out = {}, {}
    for amount, count in pairs(held.refunds) do
        for _ = 1, count do refunds[#refunds + 1] = ("%.0f"):format(amount) end
    end
    table.sort(refunds)
    for _, scale in ipairs({ "h", "d" }) do
        local order = {}
        for index in pairs(held[scale]) do order[#order + 1] = index end
        table.sort(order)
        for _, index in ipairs(order) do
            local columns, any = {}, false
            for i, column in ipairs(S.COLUMNS) do
                local copper = held[scale][index][column]
                columns[i], any = ("%.0f"):format(copper), any or copper ~= 0
            end
            if any then out[#out + 1] = (";%s%.0f:%s"):format(scale, index, table.concat(columns, ",")) end
        end
    end
    local first = held.first
    first = first and ("%.0f:%.0f:%.0f"):format(first.at, first.gold, first.sales) or ""
    return ("%s;%.0f;%s;%s;%s"):format(S.VERSION, held.since, held.mail and ("%.0f"):format(held.mail) or "",
        first, table.concat(refunds, ".")) .. table.concat(out)
end

-- This character's book, from its note at first use, and the server's time; nil while the client can
-- name neither.
function S.book()
    local key, now = ask("GetCharacterKey"), S.whole((ask("ServerNow")))
    if type(key) ~= "string" or now == nil or now <= 0 then return nil end
    if S.held == nil or S.held.key ~= key then
        local held = S.unpack((ask("DashboardNote", key, "gold")))
        if held == nil then
            held = { since = now, refunds = {}, h = {}, d = {} }
            local mail, partial = ask("DashboardMailGold")
            if not partial then held.mail = S.whole(mail) end
        end
        held.key = key
        S.held, S.visit, S.trade = held, nil, nil
    end
    return S.held, now
end

-- Another character's book as its note has it, or nil.
function S.kept(key)
    local text = ask("DashboardNote", key, "gold")
    local kept = S.parsed[key]
    if kept == nil or kept.text ~= text then
        kept = { text = text, book = S.unpack(text) }
        S.parsed[key] = kept
    end
    return kept.book
end

-- `copper` more in `column`, now.
function S.add(column, copper)
    copper = S.whole(copper)
    if copper == nil or copper == 0 then return end
    local held, now = S.book()
    if held == nil then return end
    for _, scale in ipairs({ "h", "d" }) do
        local cell = S.cell(held, scale, S.bucket(scale, now))
        cell[column] = cell[column] + copper
    end
end

-- ── What is heard ───────────────────────────────────────────────────────────

-- The purse moved: by the trade just made, at the open mailbox, or by a letter taken as that closed.
function S.moved()
    local now, was = S.client("GetMoney"), S.purse
    -- Without an answer the last balance stands, so that the next one still shows the whole move.
    if now == nil then return end
    S.purse = now
    if was == nil or now == was then return end
    local by, trade, visit = now - was, S.trade, S.visit
    if trade ~= nil and trade.due == by and (trade.closed == nil or S.lately(trade.closed)) then
        S.trade = nil
        return S.add("mail", by)
    end
    if visit == nil then return end
    if visit.closed == nil then return S.add("mail", by) end
    if visit.seen[by] and S.lately(visit.closed) then
        S.add("mail", by)
        S.settleSoon()
    end
end

-- No list shows that the gold of a letter taken as the mailbox closed is gone from it. Mail.lua takes it off the
-- stored reading, which the tile counts, once the purse has it; so does the book.
function S.settle()
    local held, mail, partial = S.book(), ask("DashboardMailGold")
    mail = S.whole(mail)
    if held == nil or held.mail == nil or partial or mail == nil or mail >= held.mail then return end
    S.add("mail", mail - held.mail)
    held.mail = mail
end

-- On the next frame, once Mail.lua has heard the same event.
function S.settleSoon()
    if not BBB.ClientAfter(0, S.settle) then S.settle() end
end

-- What the trade moves is what stood as either side last accepted: any change to the window clears both,
-- and it may empty before the purse moves.
function S.accepted(player, target)
    if S.trade == nil or (S.whole(player) ~= 1 and S.whole(target) ~= 1) then return end
    local mine, theirs = S.client("GetPlayerTradeMoney"), S.client("GetTargetTradeMoney")
    S.trade.due = mine ~= nil and theirs ~= nil and theirs - mine or nil
end

-- What a letter with gold from the auction house is about: "sale", or "returned" for one that brings a bid back.
-- Nil for anybody else's.
local function houseKind(letter)
    if letter.canReply then return nil end
    for _, kind in ipairs({ "sale", "returned" }) do
        if ask("MailHistoryAuctionItem", letter.subject, kind) ~= nil then return kind end
    end
    -- The client's words for an item it has not loaded stand where the subject names one: a sale has an invoice.
    local subject = BBB.PlainValue(letter.subject)
    if subject == nil or subject ~= BBB.PlainValue(rawget(_G, "RETRIEVING_DATA")) then return nil end
    if not callable(BBB.ReadInboxInvoice) then return "returned" end
    local invoice, fault = BBB.ReadInboxInvoice(letter.index)
    return (invoice ~= nil or fault == "unreadable") and "sale" or "returned"
end

-- The mailbox holds `letters`, of `total` the character has.
function S.account(letters, total)
    local held, now = S.book()
    if held == nil then return end
    local gold, sales, refunds = 0, 0, {}
    for _, letter in ipairs(letters) do
        local money = letter.cod == 0 and S.whole(letter.money) or 0
        if money > 0 then
            gold = gold + money
            if S.visit ~= nil then S.visit.seen[money] = true end
            local kind = houseKind(letter)
            if kind == "sale" then
                sales = sales + money
            elseif kind == "returned" then
                refunds[money] = (refunds[money] or 0) + 1
            end
        end
    end
    -- A list that misses letters is no reading of the mailbox, to the tile either.
    local cut = total ~= nil and total > #letters
    -- A bid that comes back is no gold mailed: it left as a bid, which nothing books either. One that a cut
    -- list does not show may still lie there.
    for money, count in pairs(refunds) do
        local known = held.refunds[money] or 0
        if held.mail ~= nil and count > known then S.add("mail", (known - count) * money) end
        if cut then held.refunds[money] = math.max(known, count) end
    end
    if cut then return end
    held.refunds = refunds
    if held.mail ~= nil then
        S.add("mail", gold - held.mail)
    else
        -- The first reading brings the mailbox into the tile's sum: nothing it holds is a change but
        -- what the player's own characters had on its way.
        held.first = { at = now, gold = gold, sales = sales }
        local sent = ask("MailOnWayLetters", ask("DashboardNote", held.key, "onWay"), now, now)
        for _, letter in ipairs(type(sent) == "table" and sent or {}) do
            if letter.read ~= nil and letter.read >= (S.visit ~= nil and S.visit.at or now) then
                S.add("mail", letter.copper)
            end
        end
    end
    held.mail = gold
end

--- The letters the open mailbox holds, as Mail.lua's sweep reads them and the stored mail gold follows them, and
--- how many the character has.
function BBB:GoldSourcesObserveInbox(letters, total)
    if type(letters) == "table" then S.account(letters, S.whole(total)) end
end

-- The balance the next move is counted from.
function S.base() S.purse = S.client("GetMoney") or S.purse end

local HANDLERS = {
    PLAYER_ENTERING_WORLD = function()
        -- A 0 may be read here before the balance has come, so it waits for a window it can move at.
        S.purse, S.visit, S.trade = S.client("GetMoney"), nil, nil
        if S.purse == 0 then S.purse = nil end
        S.book()
    end,
    PLAYER_MONEY = function() S.moved() end,
    MAIL_SHOW = function()
        S.base()
        local _, now = S.book()
        S.visit = { at = now, seen = {} }
    end,
    MAIL_CLOSED = function()
        local visit = S.visit
        if visit == nil or visit.closed ~= nil then return end
        visit.closed = S.client("GetTime") or 0
        if next(visit.seen) ~= nil then S.settleSoon() end
    end,
    TRADE_SHOW = function()
        S.base()
        S.trade = {}
    end,
    TRADE_ACCEPT_UPDATE = function(player, target) S.accepted(player, target) end,
    TRADE_CLOSED = function()
        if S.trade ~= nil and S.trade.closed == nil then S.trade.closed = S.client("GetTime") or 0 end
    end,
    QUEST_TURNED_IN = function(_, _, money) S.add("quests", money) end,
}

-- ── What the Ledger holds ───────────────────────────────────────────────────

-- The column a row of the Ledger fills, or nil: what a merchant moved, or what a sale's letter brought.
function S.columnOf(row)
    if row.kind == "vendor_sale_observed" or row.kind == "vendor_purchase_observed" then return "merchants" end
    if (row.kind == "sale_invoice_observed" or row.kind == "sale_invoice_recovered") and not row.buyer then
        return "house"
    end
    return nil
end

-- One row of the Ledger into `cell`: its net, and that again in the column it is of. A sale's letter was
-- booked at the mailbox only from `since` on, when the book began.
function S.enter(cell, row, since)
    local net = (tonumber(row.sale) or 0) - (tonumber(row.purchase) or 0) - (tonumber(row.cost) or 0)
    local column = S.columnOf(row)
    cell.net = cell.net + net
    if column == "merchants" or column == "house" and row.at >= since then cell[column] = cell[column] + net end
end

--- This character's book as the text its Dashboard snapshot keeps, what lies past every range left out,
--- or nil where the client cannot name it.
function BBB:GoldSourcesNote()
    local held, now = S.book()
    if held == nil then return nil end
    local first = { h = S.bucket("h", now) - S.HOURS, d = S.bucket("d", now) - S.DAYS }
    for scale, oldest in pairs(first) do
        for index, cell in pairs(held[scale]) do
            cell.net, cell.house, cell.merchants = 0, 0, 0
            if index < oldest then held[scale][index] = nil end
        end
    end
    local summary = ask("LedgerSummary", { since = now - (S.DAYS + 1) * S.DAY, living = true })
    for _, row in ipairs(type(summary) == "table" and type(summary.rows) == "table" and summary.rows or {}) do
        local at = S.whole(row.at)
        for scale, oldest in pairs(at ~= nil and first or {}) do
            local index = S.bucket(scale, at)
            if index >= oldest then S.enter(S.cell(held, scale, index), row, held.since) end
        end
    end
    -- And what a full Ledger gave up of them.
    for scale, oldest in pairs(first) do
        for _, row in ipairs(ask("LedgerGone", scale == "d" and "day" or "hour") or {}) do
            if row.index >= oldest then S.enter(S.cell(held, scale, row.index), row, held.since) end
        end
    end
    return S.pack(held)
end

--- What the first whole reading of the mailbox of the character stored under `key` found there, and when;
--- nil where this file did not see it.
function BBB:GoldSourcesFound(key)
    local book = S.book()
    if book == nil or book.key ~= key then book = S.kept(key) end
    local first = book ~= nil and book.first or nil
    if first == nil then return nil end
    return first.gold, first.at
end

--- What the Ledger holds of the change `moved` (the gold block's: each counted character's own change and
--- the bucket it is counted from), added up while Dashboard.lua's ledgerBlock walks its rows: `parts`, by
--- character. `from`: how far back the character playing is asked for, where that is before the range.
function BBB:GoldSourcesTally(range, moved)
    local after, parts, held = {}, {}, S.book()
    for _, lane in ipairs(type(moved) == "table" and moved or {}) do
        if lane.key ~= nil then after[lane.key] = lane.since end
    end
    local from = held ~= nil and range.scale ~= "day" and after[held.key] or nil
    local tally = { parts = parts, from = from ~= nil and (from + 1) * S.HOUR or nil }
    local function part(key, index)
        if after[key] == nil or index <= after[key] or index > range.last then return nil end
        parts[key] = parts[key] or S.zeros()
        return parts[key]
    end
    -- One row of the Ledger, the character playing's.
    function tally.row(key, index, row)
        local cell = part(key, index)
        if cell ~= nil then S.enter(cell, row, held ~= nil and held.since or math.huge) end
    end
    -- One hour or day of another character's summary, and one of the rows it kept.
    function tally.cell(key, index, sums)
        local cell = part(key, index)
        if cell ~= nil then cell.net = cell.net + (sums.s or 0) - (sums.b or 0) - (sums.f or 0) end
    end
    function tally.kept(key, index, row)
        local cell = S.columnOf(row) == "merchants" and part(key, index) or nil
        if cell ~= nil then cell.merchants = cell.merchants + (row.signedNet or 0) end
    end
    return tally
end

-- ── The sum ─────────────────────────────────────────────────────────────────

--- Where the change the Dashboard's `model` shows came from: `{ { id, copper }, ... }`, `id` one of
--- "auctions", "merchants", "quests", "mail" and "other", the largest first and what nothing explains
--- last, each one something and all of them together that change. Then when the booking began, where that
--- is after the change's start. Nil where the model holds no change.
function BBB:GoldSources(model)
    local gold, range = model.gold, model.range
    if type(gold) ~= "table" or type(gold.change) ~= "number" or type(gold.moved) ~= "table" then return nil end
    local parts = type(model.ledger) == "table" and model.ledger.sources or {}
    local scale, own = range.scale == "day" and "d" or "h", S.book()
    local sums, since = { auctions = 0, merchants = 0, quests = 0, mail = 0 }, nil
    for _, lane in ipairs(gold.moved) do
        local function counted(index) return index > lane.since and index <= range.last end
        local mine = own ~= nil and own.key == lane.key
        local book = own
        if not mine then book = S.kept(lane.key) end
        local got = S.zeros()
        for index, cell in pairs(book ~= nil and book[scale] or {}) do
            if counted(index) then
                for column, copper in pairs(cell) do got[column] = got[column] + copper end
            end
        end
        -- The character playing by the Ledger as it stands, another by its own note where it has one.
        local traded = got
        if mine or book == nil then traded = parts[lane.key] or S.zeros() end
        -- Sale gold the first reading of the mailbox found there is the Ledger's, and no change.
        local first = book ~= nil and book.first or nil
        local found = first ~= nil and traded.house ~= 0 and counted(S.bucket(scale, first.at)) and first.sales or 0
        sums.merchants = sums.merchants + traded.merchants
        sums.auctions = sums.auctions + traded.net - traded.merchants - found
        sums.quests = sums.quests + got.quests
        -- And letters between the player's own characters, as the tile counts them on their way.
        sums.mail = sums.mail + got.mail - traded.house + found + (lane.letters or 0)
        -- A character not played since this file began has no book: the one playing says when that was.
        local began = book ~= nil and book.since or own ~= nil and own.since or nil
        if lane.change ~= 0 and began ~= nil and counted(S.bucket(scale, began))
            and (since == nil or began > since) then
            since = began
        end
    end
    local out, other = {}, gold.change
    for id, copper in pairs(sums) do
        other = other - copper
        if copper ~= 0 then out[#out + 1] = { id = id, copper = copper } end
    end
    table.sort(out, function(a, b)
        local x, y = math.abs(a.copper), math.abs(b.copper)
        if x ~= y then return x > y end
        return a.id < b.id
    end)
    if other ~= 0 then out[#out + 1] = { id = "other", copper = other } end
    return out, since
end

-- ── The wiring ──────────────────────────────────────────────────────────────

local create = rawget(_G, "CreateFrame")
if callable(create) then
    local ok, frame = pcall(create, "Frame")
    if ok and type(frame) == "table" and callable(frame.RegisterEvent) and callable(frame.SetScript) then
        for event in pairs(HANDLERS) do pcall(frame.RegisterEvent, frame, event) end
        pcall(frame.SetScript, frame, "OnEvent", function(_, event, ...) pcall(HANDLERS[event], ...) end)
    end
end
ask("LootSessionListen", function(kind, copper)
    if kind == "coin" then S.add("quests", copper) end
end)
