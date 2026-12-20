-- SaleNotices.lua — Retail and WoW Forever: a sale of one of the player's own auctions, said in
-- one chat line with what the game's own line lacks (how many sold and at what price), and the
-- sale gold still on its way to the mailbox, for the Dashboard and the minimap button's hover.
--
-- THE LINE GUESSES NOTHING. The game's sold message names the item alone, so the line takes
-- its count and price from the player's own listings as the addon last read them whole at the
-- auction house, and only where that record leaves one answer: every listing of that name is
-- one unit at one price. A listing of several units can sell in part, so away from the house
-- its sale says nothing; at the house the next whole read of the list says how many went, and
-- a fall at one price, with nothing cancelled or expired meanwhile, is that sale; a read that
-- came before the message names the sale by its own sold row, and a fall holding such a row
-- says only the rest. Anything else (no listing of the name, two prices, a listing that
-- carries a bid, which can end on it at a price no row states, a list this visit has not read
-- whole since a post, cancel or expiry, a read with a name unknown) prints nothing. The net is
-- what the sale brings after the house's cut, the cut the posting rules assume read at the
-- house the list was read at, rounded so it never overstates; the deposit is in no record the
-- list holds, so it is left out.
--
-- Gold on the way is each such sale's net until its mail is due (a sold row's own countdown
-- where the house showed one, else BBB.SALE_MAIL_DELAY_SECONDS after the sale, an estimate) or
-- a mailbox read holds its invoice. The listing record and what is on the way ride the
-- Dashboard's per-character snapshot (Dashboard.lua, part `S`), so a reload keeps them. Reads
-- no price, moves no money, takes no mail, uploads nothing.

local _, BBB = ...

-- An estimate, owed a reading on each client: the server's delay between a sale and its mail.
BBB.SALE_MAIL_DELAY_SECONDS = BBB.SALE_MAIL_DELAY_SECONDS or 3600

local N = {
    GROUPS_MAX = 100,
    COMING_MAX = 60,
    NAME_BYTES = 80,
    -- The longest a listing runs: a record older than this holds no live listing.
    LISTING_SECONDS = 48 * 3600,
    -- How long an auction mail keeps, by which a mail's daysLeft dates its arrival.
    MAIL_KEEP_DAYS = 30,
    -- How early a mail may seem to arrive before its sale and still be that sale's.
    MAIL_SLACK = 300,
    MAILS_MAX = 100,
    -- The whole reads at the house a sale the message could not settle waits for.
    PENDING_READS = 2,
    LINE_CHARS = 100,
    VERSION = "1",
    INT_MAX = 2147483647,
    COPPER_MAX = 2 ^ 53 - 1,
    watchers = {},
    model = nil, coming = {}, turn = {}, unsure = {}, pending = {},
    key = nil, houseOpen = false, mailOpen = false, moved = false, flushArmed = false,
    -- This visit's reads at the house: the sold rows' auction ids the last read held (nil
    -- before the visit's first read), the sold rows a read saw before their message
    -- (`fresh`, by name), and the messages heard since a read (`heard`, by name).
    soldSeen = nil, fresh = {}, heard = {},
    -- The seller invoices that took a sale off the way this session, so a mail read again
    -- takes none: `{ name, qty, arrived }`.
    used = {},
}

local function callable(value) return type(value) == "function" end

local function whole(value, low, high)
    value = BBB.PlainValue(value)
    if type(value) ~= "number" or value ~= value or value % 1 ~= 0 then return nil end
    if (low and value < low) or (high and value > high) then return nil end
    return value
end

local function text(value)
    value = BBB.PlainValue(value)
    if type(value) ~= "string" or value == "" then return nil end
    return value
end

local function ask(name, ...)
    local fn = BBB[name]
    if not callable(fn) then return nil end
    local ok, a, b = pcall(fn, BBB, ...)
    if not ok then return nil end
    return a, b
end

local function now()
    local at = whole(ask("ServerNow"), 1, N.INT_MAX)
    return at
end

-- ── Pure rules ──────────────────────────────────────────────────────────────

-- The house's share of `gross` at `cut` basis points, rounded up so a net never overstates.
function N.cutOf(gross, cut)
    return math.ceil(gross * cut / 10000)
end

function N.netOf(gross, cut)
    local net = gross - N.cutOf(gross, cut)
    return net > 0 and net or 0
end

-- The one sale the message settles for `name` against `model`, or nil and why: "model" (no
-- whole record), "unsure" (an expiry of this name the record could not place), "unmatched",
-- "ambiguous" (two kinds of listing), "partial" (a listing of several units), "unpriced".
function N.match(model, name, unsure)
    if model == nil or model.stale or model.unnamed then return nil, "model" end
    if unsure ~= nil and unsure[name] then return nil, "unsure" end
    local hit = nil
    for i, group in ipairs(model.groups) do
        if group.name == name and group.n > 0 then
            if hit ~= nil then return nil, "ambiguous" end
            hit = i
        end
    end
    if hit == nil then return nil, "unmatched" end
    local group = model.groups[hit]
    if group.qty ~= 1 then return nil, "partial" end
    if group.unit <= 0 then return nil, "unpriced" end
    return { name = name, id = group.id, qty = 1, unit = group.unit, index = hit }
end

-- Units of `name` at each unit price in `model`'s groups, and whether any is bid-only.
local function unitsAt(model, name)
    local out, bid = {}, false
    for _, group in ipairs(model and model.groups or {}) do
        if group.name == name and group.n > 0 then
            if group.unit <= 0 then bid = true end
            out[group.unit] = (out[group.unit] or 0) + group.qty * group.n
        end
    end
    return out, bid
end

-- What a whole read says of `name` against the record before it: the sale, the word "wait"
-- (nothing of it fell yet), or nil where it left more than one answer.
function N.settle(before, after, name)
    local was, wasBid = unitsAt(before, name)
    local is, isBid = unitsAt(after, name)
    if wasBid or isBid then return nil end
    local fell, units = nil, 0
    for unit, held in pairs(was) do
        local left = is[unit] or 0
        if left > held then return nil end
        if left < held then
            if fell ~= nil then return nil end
            fell, units = unit, held - left
        end
    end
    for unit, left in pairs(is) do
        if (was[unit] or 0) < left then return nil end
    end
    if fell == nil then return "wait" end
    local id = nil
    for _, group in ipairs(before.groups) do
        if group.name == name and group.unit == fell then id = group.id end
    end
    return { name = name, id = id, qty = units, unit = fell }
end

-- ── The line ────────────────────────────────────────────────────────────────

-- The characters a player reads in a chat line, as the chat budget counts them.
function N.visible(line)
    line = tostring(line):gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")
    line = line:gsub("|T.-|t", "#"):gsub("|H.-|h", ""):gsub("|h", ""):gsub("||", "|")
    local _, count = line:gsub("[^\128-\191]", "")
    return count
end

-- `name` cut to `chars` characters, an ellipsis in place of the rest, on a character's edge.
local function clip(name, chars)
    if chars < 1 then return "…" end
    local out, count = {}, 0
    for char in name:gmatch("[%z\1-\127\194-\244][\128-\191]*") do
        if count >= chars then
            return table.concat(out) .. "…"
        end
        out[#out + 1] = char
        count = count + 1
    end
    return table.concat(out)
end

local function money(copper)
    local formatted = ask("FormatChatMoney", copper)
    return type(formatted) == "string" and formatted or tostring(copper)
end

-- The one line for every sale `sales` holds, sold in one turn: one kind at one price reads
-- "Sold 3 Silk Cloth at 17s each, 48s after the cut", anything more its count and net.
-- Never over LINE_CHARS: the item's name gives way first.
function BBB.SaleLineText(sales)
    if type(sales) ~= "table" or #sales == 0 then return nil end
    local first, units, net, same = sales[1], 0, 0, true
    for _, sale in ipairs(sales) do
        units, net = units + sale.qty, net + sale.net
        if sale.name ~= first.name or sale.unit ~= first.unit then same = false end
    end
    if not same then
        return BBB.FormatLabel("SALE_LINE_MANY", "Sold %d auctions, %s after the cut", #sales,
            money(net))
    end
    local function build(name)
        return BBB.FormatLabel("SALE_LINE_ONE", "Sold %d %s at %s each, %s after the cut", units,
            name, money(first.unit), money(net))
    end
    local line = build(first.name)
    local over = N.visible(line) - N.LINE_CHARS
    if over > 0 then
        local _, chars = first.name:gsub("[^\128-\191]", "")
        line = build(clip(first.name, chars - over - 1))
    end
    return line
end

-- ── The record ──────────────────────────────────────────────────────────────

local function escape(value)
    return (value:gsub("[%%,;~|:]", function(c) return ("%%%02X"):format(c:byte()) end))
end

local function unescape(value)
    return (value:gsub("%%(%x%x)", function(hex) return string.char(tonumber(hex, 16)) end))
end

-- The packed form the Dashboard keeps: "1~<at>,<cut>,<flags>;<group>;...~<entry>;...". The
-- client's %d casts through 32 bits, so copper and stamps go through %.0f.
function N.pack(model, coming)
    local head, groups, entries = "", {}, {}
    if model ~= nil then
        head = ("%.0f,%d,%s%s"):format(model.at, model.cut, model.stale and "s" or "",
            model.unnamed and "u" or "")
        for i, group in ipairs(model.groups) do
            if i > N.GROUPS_MAX then break end
            groups[#groups + 1] = ("%s,%d,%d,%.0f,%d"):format(escape(group.name), group.id or 0,
                group.qty, group.unit, group.n)
        end
    end
    for _, entry in ipairs(coming or {}) do
        entries[#entries + 1] = ("%s,%d,%d,%.0f,%.0f,%.0f,%s"):format(escape(entry.name),
            entry.id or 0, entry.qty, entry.net, entry.at, entry.due, entry.exact and "1" or "0")
    end
    if model == nil and #entries == 0 then return nil end
    local modelPart = head
    if #groups > 0 then modelPart = modelPart .. ";" .. table.concat(groups, ";") end
    return N.VERSION .. "~" .. modelPart .. "~" .. table.concat(entries, ";")
end

local function split(line, sep)
    local out, from = {}, 1
    while true do
        local at = line:find(sep, from, true)
        if not at then
            out[#out + 1] = line:sub(from)
            return out
        end
        out[#out + 1] = line:sub(from, at - 1)
        from = at + 1
    end
end

local function storedName(value)
    local name = type(value) == "string" and unescape(value) or nil
    if name == nil or name == "" or #name > N.NAME_BYTES then return nil end
    return name
end

-- The record and the entries a packed string holds; nil, {} for anything unreadable.
function N.unpack(packed)
    if type(packed) ~= "string" then return nil, {} end
    local parts = split(packed, "~")
    if parts[1] ~= N.VERSION or #parts ~= 3 then return nil, {} end
    local model = nil
    local cells = parts[2] ~= "" and split(parts[2], ";") or {}
    if #cells > 0 then
        local head = split(cells[1], ",")
        local at, cut = whole(tonumber(head[1]), 1, N.INT_MAX), whole(tonumber(head[2]), 0, 9999)
        if at and cut then
            local flags = head[3] or ""
            model = { at = at, cut = cut, stale = flags:find("s", 1, true) ~= nil or nil,
                unnamed = flags:find("u", 1, true) ~= nil or nil, groups = {} }
            for i = 2, #cells do
                local f = split(cells[i], ",")
                local name = storedName(f[1])
                local id = whole(tonumber(f[2]), 0, N.INT_MAX)
                local qty, unit = whole(tonumber(f[3]), 1, N.INT_MAX), whole(tonumber(f[4]), 0, N.COPPER_MAX)
                local n = whole(tonumber(f[5]), 1, N.INT_MAX)
                if name and id and qty and unit and n and #model.groups < N.GROUPS_MAX then
                    model.groups[#model.groups + 1] = { name = name, id = id > 0 and id or nil,
                        qty = qty, unit = unit, n = n }
                end
            end
        end
    end
    local coming = {}
    for _, cell in ipairs(parts[3] ~= "" and split(parts[3], ";") or {}) do
        local f = split(cell, ",")
        local name = storedName(f[1])
        local id = whole(tonumber(f[2]), 0, N.INT_MAX)
        local qty, net = whole(tonumber(f[3]), 1, N.INT_MAX), whole(tonumber(f[4]), 0, N.COPPER_MAX)
        local at, due = whole(tonumber(f[5]), 1, N.INT_MAX), whole(tonumber(f[6]), 1, N.INT_MAX)
        if name and id and qty and net and at and due and #coming < N.COMING_MAX then
            coming[#coming + 1] = { name = name, id = id > 0 and id or nil, qty = qty, net = net,
                at = at, due = due, exact = f[7] == "1" or nil }
        end
    end
    return model, coming
end

-- This character's record, read back from the Dashboard's snapshot once a character.
local function claim()
    local key = ask("GetCharacterKey")
    if type(key) ~= "string" or key == "" then return nil end
    if N.key == key then return true end
    N.key = key
    N.model, N.coming, N.turn, N.unsure, N.pending = nil, {}, {}, {}, {}
    N.soldSeen, N.fresh, N.heard, N.used = nil, {}, {}, {}
    local packed = ask("DashboardStoredSales")
    N.model, N.coming = N.unpack(packed)
    return true
end

local function notify()
    for i = 1, #N.watchers do pcall(N.watchers[i]) end
    if callable(BBB.NotifyDashboardItems) then pcall(BBB.NotifyDashboardItems, BBB) end
end

-- Drop what is due by now (its mail should be in the mailbox) and a record past the longest
-- listing. Answers whether anything went.
local function expire(at)
    if at == nil then return false end
    local gone = false
    for i = #N.coming, 1, -1 do
        if N.coming[i].due <= at then
            table.remove(N.coming, i)
            gone = true
        end
    end
    if N.model ~= nil and at - N.model.at > N.LISTING_SECONDS then N.model = nil end
    return gone
end

-- ── Hearing a sale ──────────────────────────────────────────────────────────

local function linesOn()
    local on = ask("Preference", "chat.sales")
    return on ~= false
end

local function flush()
    N.flushArmed = false
    local sales = N.turn
    N.turn = {}
    if #sales == 0 or not linesOn() or not callable(BBB.Print) then return end
    local line = BBB.SaleLineText(sales)
    if line ~= nil then pcall(BBB.Print, BBB, line) end
end

-- A settled sale: gold on the way, and a part of this turn's one line.
local function book(sale)
    local at = now()
    if at == nil then return end
    local cut = N.model and N.model.cut or 500
    sale.net = N.netOf(sale.qty * sale.unit, cut)
    N.coming[#N.coming + 1] = { name = sale.name, id = sale.id, qty = sale.qty, net = sale.net,
        at = at, due = at + math.max(0, BBB.StoredBound(BBB.SALE_MAIL_DELAY_SECONDS, 3600)) }
    while #N.coming > N.COMING_MAX do table.remove(N.coming, 1) end
    N.turn[#N.turn + 1] = sale
    if not N.flushArmed then
        N.flushArmed = true
        if not BBB.ClientAfter(0, flush) then flush() end
    end
    notify()
end

-- The item a notification's text names, colour, link wrapper and brackets aside.
function N.named(message)
    message = text(message)
    if message == nil then return nil end
    local name = message:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")
        :gsub("|H.-|h%[?(.-)%]?|h", "%1")
    name = name:gsub("^%s+", ""):gsub("%s+$", "")
    if name == "" or #name > N.NAME_BYTES then return nil end
    return name
end

-- The client's Enum.AuctionHouseNotification, or nil.
local function notifications()
    local enum = rawget(_G, "Enum")
    local names = type(enum) == "table" and enum.AuctionHouseNotification or nil
    return type(names) == "table" and names or nil
end

-- A notification's kind by the client's own enum names, never its numbers: "sold",
-- "expired" or nil.
local function notified(kind)
    local names = notifications()
    kind = BBB.PlainValue(kind)
    if names == nil or kind == nil then return nil end
    if names.AuctionSold ~= nil and kind == names.AuctionSold then return "sold" end
    if names.AuctionExpired ~= nil and kind == names.AuctionExpired then return "expired" end
    return nil
end

local function heardSold(name)
    if not claim() then return end
    if expire(now()) then notify() end
    -- A read at the house that came before this message already holds its sale as a sold
    -- row, and the listing is off the record: the row says the sale where every such row of
    -- the name is alike, and nothing is said where they differ.
    local fresh = N.houseOpen and N.fresh[name] or nil
    if fresh ~= nil then
        local row = table.remove(fresh, 1)
        for i = 1, #fresh do
            if fresh[i].qty ~= row.qty or fresh[i].unit ~= row.unit then fresh.mixed = true end
        end
        if #fresh == 0 then N.fresh[name] = nil end
        if not fresh.mixed and row.unit > 0 then
            book({ name = name, id = row.id, qty = row.qty, unit = row.unit })
        end
        return
    end
    if N.houseOpen and N.soldSeen ~= nil then N.heard[name] = (N.heard[name] or 0) + 1 end
    local sale, why = N.match(N.model, name, N.unsure)
    if sale ~= nil then
        local group = N.model.groups[sale.index]
        group.n = group.n - 1
        book(sale)
        return
    end
    -- At the house a listing of several units waits for the next whole read.
    if N.houseOpen and (why == "partial" or why == "ambiguous") then
        local held = N.pending[name] or {}
        held.count, held.reads = (held.count or 0) + 1, N.PENDING_READS
        N.pending[name] = held
    end
end

-- An expiry takes one listing of its name off the record where every one of them is alike;
-- otherwise the record cannot say which went, and the name says nothing until the next read.
local function heardExpired(name)
    if not claim() or N.model == nil then return end
    local hit = nil
    for i, group in ipairs(N.model.groups) do
        if group.name == name and group.n > 0 then
            if hit ~= nil then
                N.unsure[name] = true
                return
            end
            hit = i
        end
    end
    if hit == nil then return end
    local group = N.model.groups[hit]
    if group.qty == 1 then
        group.n = group.n - 1
    else
        N.unsure[name] = true
    end
    if N.houseOpen then N.moved = true end
end

-- A listing that left or came at the house this visit: the counts a sale is read off moved,
-- and the record stands again only once the house's list is read whole after it.
local function heardMoved()
    if not N.houseOpen then return end
    N.moved = true
    if claim() and N.model ~= nil then N.model.stale = true end
end

-- ── Reading the list at the house ───────────────────────────────────────────

local function itemName(id)
    local ns = rawget(_G, "C_Item")
    local readers = { type(ns) == "table" and ns.GetItemNameByID or nil,
        type(ns) == "table" and ns.GetItemInfo or nil, rawget(_G, "GetItemInfo") }
    -- Not ipairs: a client without the first reader leaves a hole it would stop at.
    for i = 1, 3 do
        local fn = readers[i]
        if callable(fn) then
            local ok, name = pcall(fn, id)
            name = ok and text(name) or nil
            if name ~= nil then return name end
        end
    end
    return nil
end

-- A row's name as the sold message spells it: the link's own (a variant's whole name), else
-- the item's.
local function rowName(row, id)
    local link = text(row.itemLink)
    local name = link and link:match("|h%[(.-)%]|h") or nil
    if name == nil or name == "" then name = itemName(id) end
    if name == nil or #name > N.NAME_BYTES then return nil end
    return name
end

-- The client's own answer, read whole: not assembling, not contradicted by its own events.
local function readWhole()
    if not callable(BBB.ReadModernOwnedList) then return nil end
    local ns = rawget(_G, "C_AuctionHouse")
    local full = type(ns) == "table" and ns.HasFullOwnedAuctionResults or nil
    if callable(full) then
        local ok, answer = pcall(full)
        if ok and BBB.PlainValue(answer) == false then return nil end
    end
    local state = ask("OwnedAuctionsState")
    if type(state) == "table" and state.expecting == true then return nil end
    local ok, list, _, complete = pcall(BBB.ReadModernOwnedList, 500)
    if not ok or type(list) ~= "table" or complete ~= true then return nil end
    return list
end

-- A record from the rows: listings alike by name, units and unit price grouped, and the sold
-- rows with their mail countdowns.
local function recordOf(list, at)
    local cut = whole(ask("AHPostVendorCutBps"), 0, 9999) or 500
    local model = { at = at, cut = cut, groups = {} }
    local byKey, sold = {}, {}
    for _, row in ipairs(list) do
        local key = type(row) == "table" and BBB.PlainValue(row.itemKey) or nil
        local id = type(key) == "table" and whole(key.itemID, 1, N.INT_MAX) or nil
        local qty = whole(row.quantity, 1, N.INT_MAX)
        local status = whole(row.status)
        local name = id and rowName(row, id) or nil
        if id and qty and name == nil then model.unnamed = true end
        if id and qty and name then
            -- A listing that carries a bid can end on it, so it is priced at nothing; a sold
            -- row's bidder is its buyer.
            local unit = whole(row.buyoutAmount, 0, N.COPPER_MAX) or 0
            if whole(row.bidAmount, 1) ~= nil
                or (status ~= 1 and BBB.PlainValue(row.bidder) ~= nil) then
                unit = 0
            end
            if status == 1 then
                sold[#sold + 1] = { name = name, id = id, qty = qty, unit = unit,
                    auction = whole(row.auctionID, 1, N.COPPER_MAX),
                    seconds = whole(row.timeLeftSeconds, 0, N.INT_MAX) }
            else
                local groupKey = name .. "\0" .. qty .. "\0" .. unit
                local group = byKey[groupKey]
                if group == nil then
                    if #model.groups >= N.GROUPS_MAX then
                        model.unnamed = true
                    else
                        group = { name = name, id = id, qty = qty, unit = unit, n = 0 }
                        byKey[groupKey] = group
                        model.groups[#model.groups + 1] = group
                    end
                end
                if group ~= nil then group.n = group.n + 1 end
            end
        end
    end
    return model, sold
end

-- A sold row's countdown makes its sale's arrival exact, where exactly one sale on its way
-- has its name and count.
local function timeSold(sold, at)
    local changed = false
    for _, row in ipairs(sold) do
        if row.seconds ~= nil then
            local hit, many = nil, false
            for _, entry in ipairs(N.coming) do
                if not entry.exact and entry.name == row.name and entry.qty == row.qty then
                    if hit ~= nil then many = true end
                    hit = entry
                end
            end
            if hit ~= nil and not many then
                hit.due, hit.exact, changed = at + row.seconds, true, true
            end
        end
    end
    return changed
end

-- The sold rows this read holds that the visit's last read did not: each is a sale a message
-- heard since then names, else one this read saw before its message (N.fresh). The visit's
-- first read only marks what it holds as seen.
local function heardSoldRows(sold)
    local seen = {}
    for _, row in ipairs(sold) do
        if row.auction ~= nil then
            seen[row.auction] = true
            if N.soldSeen ~= nil and not N.soldSeen[row.auction] then
                -- Every sold row a waiting sale's fall holds, and those its own message says.
                local held = N.pending[row.name]
                if held ~= nil then
                    held.sold = (held.sold or 0) + row.qty
                    if held.unit ~= nil and held.unit ~= row.unit then held.mixed = true end
                    held.unit = row.unit
                end
                local heard = N.heard[row.name] or 0
                if heard > 0 then
                    N.heard[row.name] = heard > 1 and heard - 1 or nil
                else
                    if held ~= nil then held.unheard = (held.unheard or 0) + row.qty end
                    local fresh = N.fresh[row.name] or {}
                    N.fresh[row.name] = fresh
                    fresh[#fresh + 1] = row
                end
            end
        end
    end
    if N.soldSeen == nil then N.heard = {} end
    N.soldSeen = seen
end

local function heardList()
    if not N.houseOpen or not claim() then return end
    local at = now()
    local list = at and readWhole() or nil
    if list == nil then return end
    local before = N.model
    local model, sold = recordOf(list, at)
    local changed = timeSold(sold, at)
    heardSoldRows(sold)
    if before ~= nil and not before.stale and not before.unnamed and not model.unnamed
        and not N.moved then
        for name, held in pairs(N.pending) do
            local sale = N.settle(before, model, name)
            if sale == "wait" and held.reads > 1 then
                held.reads = held.reads - 1
            else
                N.pending[name] = nil
                -- Only a fall of exactly the sold rows read since, at its one price, and less
                -- those their own messages say, so each sold unit is booked once.
                if type(sale) == "table" and not N.unsure[name] and not held.mixed
                    and held.unit == sale.unit and held.sold == sale.qty then
                    sale.qty = sale.qty - (held.unheard or 0)
                    if sale.qty > 0 then book(sale) end
                end
            end
        end
    else
        N.pending = {}
    end
    N.model, N.unsure, N.moved = model, {}, false
    if changed then notify() end
end

-- ── Mail ────────────────────────────────────────────────────────────────────

-- Seller invoices in the inbox: each takes one sale on its way of its name and count that
-- was sold before its mail arrived (the mail's daysLeft dates it), once: a mail that already
-- took one (its name, count and arrival, N.used) takes none when the inbox is read again.
local function heardInbox()
    if not N.mailOpen or #N.coming == 0 or not callable(BBB.ReadInboxInvoice) then return end
    local at = now()
    if at == nil then return end
    local count = whole(BBB.ClientCall(rawget(_G, "GetInboxNumItems")), 0) or 0
    local changed, matched = false, {}
    for index = 1, math.min(count, N.MAILS_MAX) do
        local invoice = BBB.ReadInboxInvoice(index)
        if type(invoice) == "table" and text(invoice.invoiceType) == "seller" then
            local name, qty = text(invoice.itemName), whole(invoice.count, 1)
            local ok, _, _, _, _, _, _, days = BBB.ClientCallAll(rawget(_G, "GetInboxHeaderInfo"), index)
            days = ok and tonumber(BBB.PlainValue(days)) or nil
            local arrived = days and (at - (N.MAIL_KEEP_DAYS - days) * 86400) or nil
            if name and qty and arrived then
                local known = false
                for i, used in ipairs(N.used) do
                    if not matched[i] and used.name == name and used.qty == qty
                        and math.abs(used.arrived - arrived) <= N.MAIL_SLACK then
                        matched[i], known = true, true
                        break
                    end
                end
                for i, entry in ipairs(known and {} or N.coming) do
                    if entry.name == name and entry.qty == qty and arrived + N.MAIL_SLACK >= entry.at then
                        table.remove(N.coming, i)
                        N.used[#N.used + 1] = { name = name, qty = qty, arrived = arrived }
                        matched[#N.used], changed = true, true
                        break
                    end
                end
            end
        end
    end
    while #N.used > N.MAILS_MAX do table.remove(N.used, 1) end
    if changed then notify() end
end

-- ── Public ──────────────────────────────────────────────────────────────────

--- Sale gold on its way to this character's mailbox: `{ copper, count, nextDue, nextExact,
--- entries }`, or nil where nothing is. `entries` are copies, oldest sale first.
function BBB:SaleNoticesComing()
    if not claim() then return nil end
    local at = now()
    if expire(at) then notify() end
    if #N.coming == 0 then return nil end
    local out = { copper = 0, count = #N.coming, entries = {} }
    for _, entry in ipairs(N.coming) do
        out.copper = out.copper + entry.net
        if out.nextDue == nil or entry.due < out.nextDue then
            out.nextDue, out.nextExact = entry.due, entry.exact == true
        end
        out.entries[#out.entries + 1] = { name = entry.name, id = entry.id, qty = entry.qty,
            net = entry.net, at = entry.at, due = entry.due, exact = entry.exact == true }
    end
    out.now = at
    return out
end

--- When the next of them should reach the mailbox, in words: "in 12 m", "in about 12 m" for an
--- estimate, "any moment" inside a minute; nil without one.
function BBB:SaleNoticesDueText(coming)
    coming = coming or self:SaleNoticesComing()
    if type(coming) ~= "table" or coming.nextDue == nil or coming.now == nil then return nil end
    local span = BBB.AgeSpanText(coming.nextDue - coming.now)
    if span == nil then return BBB.LocaleLabel("SALE_DUE_NOW", "any moment") end
    if coming.nextExact then return BBB.FormatLabel("SALE_DUE_IN", "in %s", span) end
    return BBB.FormatLabel("SALE_DUE_ABOUT", "in about %s", span)
end

--- `fn()` after what is on its way changes.
function BBB:SaleNoticesWatch(fn)
    if not callable(fn) then return false end
    for i = 1, #N.watchers do
        if rawequal(N.watchers[i], fn) then return true end
    end
    N.watchers[#N.watchers + 1] = fn
    return true
end

--- The record and what is on its way, packed for the Dashboard's snapshot, or nil.
function BBB:SaleNoticesPacked()
    if not claim() then return nil end
    expire(now())
    return N.pack(N.model, N.coming)
end

BBB._seams.SaleNotices = function()
    return { match = N.match, settle = N.settle, pack = N.pack, unpack = N.unpack,
        netOf = N.netOf, cutOf = N.cutOf, visible = N.visible, named = N.named,
        LINE_CHARS = N.LINE_CHARS, GROUPS_MAX = N.GROUPS_MAX, COMING_MAX = N.COMING_MAX }
end

-- ── The switch ──────────────────────────────────────────────────────────────

-- Kept in the profile's chat section, it stands under the Sections tab's Alerts heading: a row
-- on General scrolls that tab at the shipped window.
if callable(BBB.RegisterPreference) then
    BBB:RegisterPreference({
        id = "chat.sales", page = "sections", group = "alerts", kind = "toggle", default = true,
        offered = function()
            local names = notifications()
            return names ~= nil and names.AuctionSold ~= nil
        end,
        read = function(self)
            local section = self:ProfileTable("chat")
            if not section then return nil end
            return section.sales ~= false
        end,
        write = function(self, on)
            local section = self:ProfileTable("chat")
            if not section then return false end
            section.sales = on and true or false
            return true
        end,
        label = function() return BBB.LocaleLabel("PREF_CHAT_SALES_LABEL", "Sales") end,
        text = function()
            return BBB.LocaleLabel("PREF_CHAT_SALES", "Say in chat what each auction sold for")
        end,
        hint = function()
            return BBB.LocaleLabel("PREF_CHAT_SALES_HINT",
                "Only when the addon can tell how many sold and at what price.")
        end,
    })
end

-- ── Events ──────────────────────────────────────────────────────────────────

do
    local handlers = {
        -- The one source of a sale or an expiry: the game prints its own line from this event
        -- through the chat frame, which raises no chat event.
        AUCTION_HOUSE_SHOW_FORMATTED_NOTIFICATION = function(kind, message)
            local heard = notified(kind)
            local name = heard and N.named(message) or nil
            if name == nil then return end
            if heard == "sold" then return heardSold(name) end
            return heardExpired(name)
        end,
        OWNED_AUCTIONS_UPDATED = heardList,
        AUCTION_HOUSE_SHOW = function()
            N.houseOpen, N.pending, N.moved = true, {}, false
            N.soldSeen, N.fresh, N.heard = nil, {}, {}
            -- A visit can post or cancel: the record stands only once this visit reads it whole.
            if claim() and N.model ~= nil then N.model.stale = true end
        end,
        AUCTION_HOUSE_CLOSED = function()
            N.houseOpen, N.pending = false, {}
            N.soldSeen, N.fresh, N.heard = nil, {}, {}
        end,
        AUCTION_CANCELED = heardMoved,
        AUCTION_HOUSE_AUCTIONS_EXPIRED = heardMoved,
        AUCTION_HOUSE_AUCTION_CREATED = heardMoved,
        AUCTION_MULTISELL_START = heardMoved,
        MAIL_SHOW = function() N.mailOpen = true end,
        MAIL_INBOX_UPDATE = heardInbox,
        MAIL_CLOSED = function() N.mailOpen = false end,
        PLAYER_ENTERING_WORLD = function() N.mailOpen, N.houseOpen = false, false end,
    }
    local create = rawget(_G, "CreateFrame")
    local ok, frame = false, nil
    if callable(create) then ok, frame = pcall(create, "Frame") end
    if ok and type(frame) == "table" and callable(frame.SetScript) and callable(frame.RegisterEvent) then
        frame:SetScript("OnEvent", function(_, event, ...)
            local handler = handlers[event]
            if handler ~= nil then pcall(handler, ...) end
        end)
        for event in pairs(handlers) do pcall(frame.RegisterEvent, frame, event) end
    end
end
