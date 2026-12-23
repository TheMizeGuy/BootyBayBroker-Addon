-- SaleNotices.lua — Retail and WoW Forever: a sale of one of the player's own auctions, said in
-- one chat line with what the game's own line lacks (how many sold and at what price), and the
-- sale gold still on its way to the mailbox, for the Dashboard and the minimap button's hover.
--
-- THE LINE GUESSES NOTHING. The game's sold message names the item, and mostly the auction's
-- number, never how many of a stack went. The price comes from the player's own listings as the
-- addon last read them whole at the auction house: the message's own auction where the record
-- holds its number, whatever moved since, else the item's, where every listing of that name asks
-- one price each. One unit sold is one unit; of a stack the line says "up to", once an auction,
-- and no sum; at the house the next whole read says how many went. Anything else (no listing of
-- the name, two prices and no number, a listing that carries a bid, which can end on it at a
-- price no row states, a list this visit has not read whole since a post, cancel or expiry, a
-- read with a name unknown) prints nothing. The net is what the sale brings after the house's
-- cut, the cut the posting rules assume read at the house the list was read at, rounded so it
-- never overstates; the deposit is in no record the list holds, so it is left out.
--
-- Gold on the way is each such sale's net until its mail is due (a sold row's own countdown
-- where the house showed one, else BBB.SALE_MAIL_DELAY_SECONDS after the sale, an estimate) or
-- a mailbox read holds its invoice; a stack counts one unit of itself, and the sum wears a plus,
-- until the house or the mail gives the number. The listing record, what is on the way and what
-- left since the read ride the Dashboard's per-character snapshot (Dashboard.lua, part `S`), so
-- a reload keeps them. Reads no price, moves no money, takes no mail, uploads nothing.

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
    -- The packed record's form, and the one before it, which kept no auction numbers.
    VERSION = "2", UNNUMBERED = "1",
    LEFT_MAX = 200,
    INT_MAX = 2147483647,
    COPPER_MAX = 2 ^ 53 - 1,
    watchers = {},
    model = nil, coming = {}, turn = {}, unsure = {}, pending = {},
    -- The auctions of the last whole read that left since, by number: "sold", "ended" or
    -- "cancelled". A stack part of which sold is marked on its group (`N.SOME`) and stands.
    left = {}, SOME = "some",
    -- The sales a message named by number at the house, until a whole read says how many went at
    -- what price: `{ name, id, qty, unit, reads }`, `qty` and `unit` where the record knows them.
    counting = {},
    -- Why the record is short of the list (N.restate): a change it could not place, and the
    -- auctions put up since the last whole read that it does not hold, by number.
    doubt = false, unread = {},
    key = nil, houseOpen = false, mailOpen = false, moved = false, flushArmed = false,
    -- This visit's reads at the house: the sold rows the last read held, by auction number (nil
    -- before the visit's first read), those a read saw before their message (`fresh`, by
    -- name), and the messages without a number heard since a read (`heard`, by name).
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

-- The sale a message settles against `model`, or nil and why. By the auction's `number` where a
-- listing of the record holds it: its price stands whatever moved since. Else by `name`, where
-- every listing of it asks one price (a number a standing record does not hold is a part the
-- house split off a stack, never one of its single listings): "model" (no whole record),
-- "unsure" (an expiry of this name the record could not place), "unmatched", "ambiguous" (two
-- prices), "unpriced". `listing` is the record's auction it was, where that is certain. A
-- listing of several units answers one unit and `upTo`, the most that can have gone, `said`
-- where the stack was already told of.
function N.match(model, name, unsure, number)
    if model == nil then return nil, "model" end
    if number ~= nil then
        for i, group in ipairs(model.groups) do
            local mark = group.ids ~= nil and group.ids[number] or nil
            if mark then
                if group.unit <= 0 then return nil, "unpriced" end
                return { name = group.name, id = group.id, qty = 1, unit = group.unit, index = i,
                    upTo = group.qty > 1 and group.qty or nil, auction = number, listing = number,
                    said = mark == N.SOME or nil }
            end
        end
    end
    if model.stale or model.unnamed then return nil, "model" end
    if unsure ~= nil and unsure[name] then return nil, "unsure" end
    local hit, listings = nil, 0
    for i, group in ipairs(model.groups) do
        local single = number ~= nil and group.ids ~= nil and group.qty == 1
        if group.name == name and group.n > 0 and not single then
            local held = hit ~= nil and model.groups[hit] or nil
            if held ~= nil and held.unit ~= group.unit then return nil, "ambiguous" end
            if held == nil or group.qty > held.qty then hit = i end
            listings = listings + group.n
        end
    end
    if hit == nil then return nil, "unmatched" end
    local group = model.groups[hit]
    if group.unit <= 0 then return nil, "unpriced" end
    local only = nil
    if listings == 1 and group.ids ~= nil then only = next(group.ids) end
    local stack = group.qty > 1
    return { name = name, id = group.id, qty = 1, unit = group.unit, index = hit,
        upTo = stack and group.qty or nil, auction = number or only, listing = only,
        said = stack and ((only ~= nil and group.ids[only] == N.SOME)
            or (group.told or 0) >= listings) or nil }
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

-- The one line for every sale `sales` holds, sold in one turn: one unit reads "Sold Silk Cloth
-- for 17s, 16s after the cut", more of one kind at one price "Sold 3 Silk Cloth at 17s each, 48s
-- after the cut", part of a stack "Sold up to 20 Silk Cloth at 17s each", anything more its
-- count and net, the count alone with a stack among them. Never over LINE_CHARS: the item's
-- name gives way first.
function BBB.SaleLineText(sales)
    if type(sales) ~= "table" or #sales == 0 then return nil end
    local first, units, net, same, stack = sales[1], 0, 0, true, false
    for _, sale in ipairs(sales) do
        units, net = units + sale.qty, net + sale.net
        if sale.name ~= first.name or sale.unit ~= first.unit then same = false end
        if sale.upTo ~= nil then stack = true end
    end
    if stack and #sales > 1 then
        return BBB.FormatLabel("SALE_LINE_COUNT", "Sold %d auctions", #sales)
    end
    if not same then
        return BBB.FormatLabel("SALE_LINE_MANY", "Sold %d auctions, %s after the cut", #sales,
            money(net))
    end
    local function build(name)
        if stack then
            return BBB.FormatLabel("SALE_LINE_UP_TO", "Sold up to %d %s at %s each", first.upTo,
                name, money(first.unit))
        elseif units == 1 then
            return BBB.FormatLabel("SALE_LINE_SINGLE", "Sold %s for %s, %s after the cut", name,
                money(first.unit), money(net))
        end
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

-- The packed form the Dashboard keeps:
-- "2~<at>,<cut>,<flags>;<group>;...~<entry>;...~<number>,<why>;...". A group ends with its
-- auctions' numbers, "." between them and "s" after one part of which sold. The client's %d
-- casts through 32 bits, so copper, stamps and numbers go through %.0f.
function N.pack(model, coming, left)
    local head, groups, entries, gone = "", {}, {}, {}
    if model ~= nil then
        head = ("%.0f,%d,%s%s"):format(model.at, model.cut, model.stale and "s" or "",
            model.unnamed and "u" or "")
        for i, group in ipairs(model.groups) do
            if i > N.GROUPS_MAX then break end
            local ids = {}
            for number, mark in pairs(group.ids or {}) do
                ids[#ids + 1] = ("%.0f"):format(number) .. (mark == N.SOME and "s" or "")
            end
            table.sort(ids)
            groups[#groups + 1] = ("%s,%d,%d,%.0f,%d,%d,%s"):format(escape(group.name),
                group.id or 0, group.qty, group.unit, group.n, group.told or 0,
                table.concat(ids, "."))
        end
        for number, why in pairs(left or {}) do
            if #gone < N.LEFT_MAX then
                gone[#gone + 1] = ("%.0f,%s"):format(number, why:sub(1, 1))
            end
        end
        table.sort(gone)
    end
    for _, entry in ipairs(coming or {}) do
        entries[#entries + 1] = ("%s,%d,%d,%.0f,%.0f,%.0f,%s,%.0f,%.0f,%s"):format(
            escape(entry.name), entry.id or 0, entry.qty, entry.net, entry.at, entry.due,
            entry.exact and "1" or "0", entry.unit or 0, entry.auction or 0,
            entry.some and "1" or "0")
    end
    if model == nil and #entries == 0 then return nil end
    local modelPart = head
    if #groups > 0 then modelPart = modelPart .. ";" .. table.concat(groups, ";") end
    return table.concat({ N.VERSION, modelPart, table.concat(entries, ";"),
        table.concat(gone, ";") }, "~")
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

N.WHY = { s = "sold", e = "ended", c = "cancelled" }

-- A group's auctions as its cell packs them, or nil where the cell holds none.
local function storedNumbers(cell)
    if cell == nil or cell == "" then return nil end
    local out, any = {}, false
    for _, part in ipairs(split(cell, ".")) do
        local digits, mark = part:match("^(%d+)(s?)$")
        local number = digits and whole(tonumber(digits), 1, N.COPPER_MAX) or nil
        if number ~= nil then
            out[number], any = mark == "s" and N.SOME or true, true
        end
    end
    return any and out or nil
end

-- The record, the entries and what left since that a packed string holds, in this form or the
-- one before it; nil, {}, {} for anything unreadable.
function N.unpack(packed)
    if type(packed) ~= "string" then return nil, {}, {} end
    local parts = split(packed, "~")
    if not ((parts[1] == N.VERSION and #parts == 4) or (parts[1] == N.UNNUMBERED and #parts == 3)) then
        return nil, {}, {}
    end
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
                local n = whole(tonumber(f[5]), 0, N.INT_MAX)
                if name and id and qty and unit and n and #model.groups < N.GROUPS_MAX then
                    model.groups[#model.groups + 1] = { name = name, id = id > 0 and id or nil,
                        qty = qty, unit = unit, n = n, told = whole(tonumber(f[6]), 1) or nil,
                        ids = storedNumbers(f[7]) }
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
                at = at, due = due, exact = f[7] == "1" or nil,
                unit = whole(tonumber(f[8]), 1, N.COPPER_MAX),
                auction = whole(tonumber(f[9]), 1, N.COPPER_MAX), some = f[10] == "1" or nil }
        end
    end
    local left = {}
    for _, cell in ipairs((parts[4] or "") ~= "" and split(parts[4], ";") or {}) do
        local f = split(cell, ",")
        local number = whole(tonumber(f[1]), 1, N.COPPER_MAX)
        if number ~= nil and N.WHY[f[2]] ~= nil then left[number] = N.WHY[f[2]] end
    end
    return model, coming, left
end

-- This character's record, read back from the Dashboard's snapshot once a character.
local function claim()
    local key = ask("GetCharacterKey")
    if type(key) ~= "string" or key == "" then return nil end
    if N.key == key then return true end
    N.key = key
    N.model, N.coming, N.turn, N.unsure, N.pending = nil, {}, {}, {}, {}
    N.soldSeen, N.fresh, N.heard, N.used = nil, {}, {}, {}
    N.counting, N.unread = {}, {}
    local packed = ask("DashboardStoredSales")
    N.model, N.coming, N.left = N.unpack(packed)
    N.doubt = N.model ~= nil and N.model.stale == true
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
    if N.model ~= nil and at - N.model.at > N.LISTING_SECONDS then N.model, N.left = nil, {} end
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

-- The sale on its way that auction `number` made, or nil.
local function onItsWay(number)
    for _, entry in ipairs(number ~= nil and N.coming or {}) do
        if entry.auction == number then return entry end
    end
    return nil
end

-- A settled sale: gold on the way, and unless `quiet` a part of this turn's one line.
local function book(sale, quiet)
    local at = now()
    if at == nil then return end
    local cut = N.model and N.model.cut or 500
    sale.net = N.netOf(sale.qty * sale.unit, cut)
    N.coming[#N.coming + 1] = { name = sale.name, id = sale.id, qty = sale.qty, net = sale.net,
        at = at, due = at + math.max(0, BBB.StoredBound(BBB.SALE_MAIL_DELAY_SECONDS, 3600)),
        unit = sale.unit, auction = sale.auction, some = sale.upTo ~= nil or nil }
    while #N.coming > N.COMING_MAX do table.remove(N.coming, 1) end
    if not quiet then
        N.turn[#N.turn + 1] = sale
        if not N.flushArmed then
            N.flushArmed = true
            if not BBB.ClientAfter(0, flush) then flush() end
        end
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

-- The group of the record that holds auction `number`, or nil.
local function groupOf(number)
    for i, group in ipairs(N.model ~= nil and number ~= nil and N.model.groups or {}) do
        if group.ids ~= nil and group.ids[number] then return i end
    end
    return nil
end

-- Auction `number` as the stored list holds it (Dashboard.lua DashboardOwnListings), or nil.
local function storedRow(number)
    local reading = number ~= nil and ask("DashboardOwnListings") or nil
    for _, row in ipairs(type(reading) == "table" and reading.rows or {}) do
        if row[7] == number then return row end
    end
    return nil
end

-- The group of an auction the client just named, `name` as it spells it where it does, or nil. The
-- stored list can hold one this record does not: the list it is on came in as the house had shut, or
-- cut short. It joins the record from there, priced as a read prices it (recordOf).
local function groupNamed(number, name)
    local own = groupOf(number)
    if own ~= nil or number == nil or N.model == nil or N.left[number] ~= nil then return own end
    local row = storedRow(number)
    local id = row and whole(row[1], 1, N.INT_MAX)
    local qty = row and whole(row[2], 1, N.INT_MAX)
    if not id or not qty then return nil end
    local suffix = whole(row[6], 1, N.INT_MAX)
    name = name or (suffix and ask("ItemVersionName", id, suffix)) or N.itemName(id)
    if name == nil or #name > N.NAME_BYTES then return nil end
    local bid = type(row[8]) == "string" and row[8]:find("b", 1, true) ~= nil
    N.place(N.model, name, id, qty, bid and 0 or math.floor((tonumber(row[3]) or 0) / qty), number)
    N.unread[number] = nil
    N.restate()
    return groupOf(number)
end

-- Take one listing off the record's group `index`: the auction itself where it is known. A price read
-- before now may be that listing's own, so it judges none of the others, as after a cancel of ours.
local function takeOff(index, number, why)
    local group, row = N.model.groups[index], storedRow(number)
    ask("AHPostNoteCancelled", group.id, row and row[6])
    group.n = math.max(0, group.n - 1)
    if number ~= nil then
        if group.ids ~= nil then group.ids[number] = nil end
        N.left[number] = why
    end
end

-- A stack's sale told of as one unit, how many went unknown: the stack stands, marked in `model`
-- (the record's own by default).
local function bookSome(sale, model)
    local alike = nil
    for _, group in ipairs(not sale.said and (model or N.model or { groups = {} }).groups or {}) do
        if sale.listing ~= nil and group.ids ~= nil and group.ids[sale.listing] then
            group.ids[sale.listing] = N.SOME
        elseif sale.listing == nil and group.name == sale.name and group.unit == sale.unit
            and group.qty == sale.upTo then
            alike = group
        end
    end
    if alike ~= nil then alike.told = (alike.told or 0) + 1 end
    -- Another buyer of a stack already told of adds no line, and its own gold where the message
    -- names a sale of its own.
    if not sale.said then
        book(sale)
    elseif sale.auction ~= nil and onItsWay(sale.auction) == nil then
        book(sale, true)
    end
end

-- A read at the house that came before the message already holds its sale as a sold row, and the
-- listing is off the record: the row says the sale, by the message's number, else where every
-- such row of the name is alike; nothing is said where they differ. Answers whether one did.
local function heardAfterRead(name, number)
    if not N.houseOpen or N.soldSeen == nil then return false end
    local fresh = N.fresh[name] or {}
    if number ~= nil then
        local row = N.soldSeen[number]
        if row == nil then return false end
        for i = #fresh, 1, -1 do
            if fresh[i] == row then table.remove(fresh, i) end
        end
        if row.unit > 0 and onItsWay(number) == nil then
            book({ name = row.name, id = row.id, qty = row.qty, unit = row.unit, auction = number })
        end
        return true
    end
    local row = table.remove(fresh, 1)
    if row == nil then return false end
    for i = 1, #fresh do
        if fresh[i].qty ~= row.qty or fresh[i].unit ~= row.unit then fresh.mixed = true end
    end
    if not fresh.mixed and row.unit > 0 then
        book({ name = name, id = row.id, qty = row.qty, unit = row.unit, auction = row.auction })
    end
    if #fresh == 0 then N.fresh[name] = nil end
    return true
end

local function heardSold(name, number)
    if not claim() then return end
    if expire(now()) then notify() end
    if heardAfterRead(name, number) then return end
    if N.houseOpen and N.soldSeen ~= nil and number == nil then
        N.heard[name] = (N.heard[name] or 0) + 1
    end
    groupNamed(number, name)
    local sale, why = N.match(N.model, name, N.unsure, number)
    if sale ~= nil and sale.upTo == nil then
        takeOff(sale.index, sale.listing, "sold")
        return book(sale)
    end
    -- One that carried a bid ended at a price no row states: it is off the list, and no more is said.
    if why == "unpriced" then
        local own = groupOf(number)
        if own == nil then return end
        takeOff(own, number, "sold")
        return notify()
    end
    if not N.houseOpen then
        if sale ~= nil then bookSome(sale) end
        return
    end
    -- At the house the next whole read says how many went: by the sale's number, else by what the
    -- name lost.
    if number ~= nil then
        N.counting[number] = sale or { name = name }
        N.counting[number].reads = N.PENDING_READS
    elseif sale ~= nil or why == "ambiguous" then
        local held = N.pending[name] or {}
        held.count, held.reads = (held.count or 0) + 1, N.PENDING_READS
        N.pending[name] = held
    end
end

-- Whether the record is short of the list the player has up now.
function N.restate()
    if N.model == nil then return end
    N.model.stale = (N.doubt or next(N.unread) ~= nil) and true or nil
end

-- An expiry takes its own auction off the record by its number; one that names none takes a
-- listing of its name where every one of them is alike and single, else the record cannot say
-- which went, and the name says nothing until the next read.
local function heardExpired(name, number)
    if not claim() or N.model == nil then return end
    local own = groupNamed(number, name)
    if own ~= nil then
        takeOff(own, number, "ended")
        return notify()
    end
    local hit = nil
    for i, group in ipairs(N.model.groups) do
        if group.name == name and group.n > 0 and not (number ~= nil and group.ids ~= nil) then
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
        takeOff(hit, group.n == 1 and group.ids ~= nil and next(group.ids) or nil, "ended")
        notify()
    else
        N.unsure[name] = true
    end
    if N.houseOpen then N.moved = true end
end

-- A change to the list at the house that the record cannot place: the counts a sale is read off
-- moved, and the record stands again only once the house's list is read whole after it.
local function heardMoved()
    if not N.houseOpen then return end
    N.moved, N.doubt = true, true
    if claim() then N.restate() end
end

-- An auction that left the list at the house, by its number where the record holds it.
local function heardLeft(why)
    return function(number)
        if not N.houseOpen then return end
        number = whole(number, 1, N.COPPER_MAX)
        local own = claim() and groupNamed(number) or nil
        if own ~= nil then
            takeOff(own, number, why)
            return notify()
        end
        if number ~= nil and N.left[number] ~= nil then return end
        heardMoved()
    end
end

-- An auction put up at the house: unknown until the list is read again, but for one of our own
-- posts, which is written into the record as it is made (OwnAuctionCreated).
local function heardCreated(number)
    if not N.houseOpen then return end
    number = whole(number, 1, N.COPPER_MAX)
    if number == nil then return heardMoved() end
    if not claim() or groupOf(number) ~= nil then return end
    N.unread[number] = true
    N.restate()
end

--- One of the player's own posts is up as auction `number`: `{ itemId, suffix, name, count,
--- unitCopper, duration }`. My auctions, the Dashboard and the sale lines hold it from now on,
--- so one posted just before leaving the house is there without another read of the list.
function BBB:OwnAuctionCreated(number, post)
    number = whole(number, 1, N.COPPER_MAX)
    local id = type(post) == "table" and whole(post.itemId, 1, N.INT_MAX) or nil
    local count, unit = id and whole(post.count, 1, N.INT_MAX), id and whole(post.unitCopper, 1, N.COPPER_MAX)
    if number == nil or not count or not unit or not claim() then return false end
    local suffix = whole(post.suffix, 1, N.INT_MAX) or 0
    local at = now()
    local _, hours = ask("AHPostDuration", post.duration)
    local endsAt = at and tonumber(hours) and at + hours * 3600 or nil
    ask("DashboardOwnPost", { itemId = id, count = count, total = unit * count, endsAt = endsAt,
        suffix = suffix, auctionId = number })
    local name = (suffix > 0 and ask("ItemVersionName", id, suffix)) or text(post.name)
        or N.itemName(id)
    if N.model ~= nil and name ~= nil and #name <= N.NAME_BYTES and groupOf(number) == nil then
        N.place(N.model, name, id, count, unit, number)
        N.unread[number] = nil
        N.restate()
    end
    notify()
    return true
end

-- ── Reading the list at the house ───────────────────────────────────────────

function N.itemName(id)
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
    if name == nil or name == "" then name = N.itemName(id) end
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

-- One listing into `model`, beside those alike by name, units and unit price.
function N.place(model, name, id, qty, unit, number)
    local hit = nil
    for _, group in ipairs(model.groups) do
        if group.name == name and group.qty == qty and group.unit == unit then hit = group break end
    end
    if hit == nil then
        if #model.groups >= N.GROUPS_MAX then
            model.unnamed = true
            return
        end
        hit = { name = name, id = id, qty = qty, unit = unit, n = 0 }
        model.groups[#model.groups + 1] = hit
    end
    hit.n = hit.n + 1
    if number ~= nil then
        hit.ids = hit.ids or {}
        hit.ids[number] = true
    end
end

-- A record from the rows, and the sold rows with their mail countdowns, one a number: a stack
-- several buyers took parts of is one sale of their sum.
local function recordOf(list, at)
    local cut = whole(ask("AHPostVendorCutBps"), 0, 9999) or 500
    local model = { at = at, cut = cut, groups = {} }
    local sold, byNumber = {}, {}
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
            local number = whole(row.auctionID, 1, N.COPPER_MAX)
            if status == 1 then
                local seconds = whole(row.timeLeftSeconds, 0, N.INT_MAX)
                local same = number ~= nil and byNumber[number] or nil
                if same ~= nil then
                    same.qty = same.qty + qty
                    if seconds ~= nil and (same.seconds == nil or seconds < same.seconds) then
                        same.seconds = seconds
                    end
                else
                    local entry = { name = name, id = id, qty = qty, unit = unit, auction = number,
                        seconds = seconds }
                    sold[#sold + 1] = entry
                    if number ~= nil then byNumber[number] = entry end
                end
            else
                N.place(model, name, id, qty, unit, number)
            end
        end
    end
    return model, sold
end

-- A sold row makes its own sale exact, by the auction's number, else where exactly one sale on
-- its way has its name and count: when its gold is due, and for a stack how many units went.
local function timeSold(sold, at, cut)
    local changed = false
    for _, row in ipairs(sold) do
        local own, hit, many = false, nil, false
        for _, entry in ipairs(N.coming) do
            if row.auction ~= nil and entry.auction == row.auction then
                own, hit = true, entry
                break
            elseif row.seconds ~= nil and not entry.exact and entry.auction == nil
                and entry.name == row.name and entry.qty == row.qty then
                if hit ~= nil then many = true end
                hit = entry
            end
        end
        if own and (hit.some or row.qty > hit.qty) and (hit.unit or 0) > 0 then
            hit.qty, hit.some = row.qty, nil
            hit.net, changed = N.netOf(row.qty * hit.unit, cut), true
        end
        if hit ~= nil and (own or not many) and row.seconds ~= nil and not hit.exact then
            hit.due, hit.exact, changed = at + row.seconds, true, true
        end
    end
    return changed
end

-- The sales a message named by number at the house: how many went, by the sold row of its number
-- over what is already counted of it, else by what the listing lost. One no whole read answers
-- is told of as away from the house.
local function countSold(model, sold)
    local counted = {}
    for number, held in pairs(N.counting) do
        local row, up, went = nil, nil, nil
        for _, each in ipairs(sold) do if each.auction == number then row = each end end
        for _, group in ipairs(model.groups) do
            if group.ids ~= nil and group.ids[number] then up = group end
        end
        if row ~= nil then
            local before, way = N.soldSeen ~= nil and N.soldSeen[number] or nil, onItsWay(number)
            went = row.qty - math.max(before ~= nil and before.qty or 0, way ~= nil and way.qty or 0)
            counted[number] = true
        elseif up ~= nil and held.upTo ~= nil and up.qty < held.upTo then
            went = held.upTo - up.qty
        end
        held.reads = held.reads - 1
        if went ~= nil then
            N.counting[number] = nil
            local unit = row ~= nil and row.unit or held.unit
            if went > 0 and unit > 0 then
                book({ name = row ~= nil and row.name or held.name, id = row ~= nil and row.id or held.id,
                    qty = went, unit = unit, auction = number })
            end
        elseif held.reads < 1 then
            N.counting[number] = nil
            if held.upTo ~= nil then bookSome(held, model) end
        end
    end
    return counted
end

-- The sold rows this read holds that the visit's last read did not: each is a sale already on
-- its way or counted now (`counted`), or one a message without a number heard since then names,
-- else one this read saw before its message (N.fresh). The visit's first read only marks what
-- it holds as seen.
local function heardSoldRows(sold, counted)
    local seen = {}
    for _, row in ipairs(sold) do
        local number = row.auction
        if number ~= nil then
            seen[number] = row
            local heard = N.heard[row.name] or 0
            if N.soldSeen ~= nil and not N.soldSeen[number] and onItsWay(number) ~= nil then
                if heard > 0 and not counted[number] then N.heard[row.name] = heard - 1 end
            elseif N.soldSeen ~= nil and not N.soldSeen[number] and not counted[number] then
                -- Every sold row a waiting sale's fall holds, and those its own message says.
                local held = N.pending[row.name]
                if held ~= nil then
                    held.sold = (held.sold or 0) + row.qty
                    if held.unit ~= nil and held.unit ~= row.unit then held.mixed = true end
                    held.unit = row.unit
                end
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
    local changed = timeSold(sold, at, model.cut)
    heardSoldRows(sold, countSold(model, sold))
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
    N.left, N.unread, N.doubt = {}, {}, false
    if changed then notify() end
end

-- ── Mail ────────────────────────────────────────────────────────────────────

-- Seller invoices in the inbox: each takes one sale on its way of its name, count and price each
-- that was sold before its mail arrived (the mail's daysLeft dates it), else a stack's whose
-- count is not known yet, once: a mail that already took one (its name, count and arrival,
-- N.used) takes none when the inbox is read again.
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
                local paid, hit = whole(invoice.bid, 1, N.COPPER_MAX), nil
                for i, entry in ipairs(known and {} or N.coming) do
                    if entry.name == name and arrived + N.MAIL_SLACK >= entry.at
                        and (entry.unit == nil or paid == nil or entry.unit * qty == paid
                            or entry.unit == paid) then
                        if entry.qty == qty and not entry.some then
                            hit = i
                            break
                        end
                        if entry.some then hit = hit or i end
                    end
                end
                if hit ~= nil then
                    table.remove(N.coming, hit)
                    N.used[#N.used + 1] = { name = name, qty = qty, arrived = arrived }
                    matched[#N.used], changed = true, true
                end
            end
        end
    end
    while #N.used > N.MAILS_MAX do table.remove(N.used, 1) end
    if changed then notify() end
end

-- ── Public ──────────────────────────────────────────────────────────────────

--- Sale gold on its way to this character's mailbox: `{ copper, count, nextDue, nextExact,
--- entries }`, or nil where nothing is, `more` where a stack among them may bring more than the
--- one unit counted (SaleNoticesMoney writes the plus). `entries` are copies, oldest sale first.
function BBB:SaleNoticesComing()
    if not claim() then return nil end
    local at = now()
    if expire(at) then notify() end
    if #N.coming == 0 then return nil end
    local out = { copper = 0, count = #N.coming, entries = {} }
    for _, entry in ipairs(N.coming) do
        out.copper = out.copper + entry.net
        if entry.some then out.more = true end
        if out.nextDue == nil or entry.due < out.nextDue then
            out.nextDue, out.nextExact = entry.due, entry.exact == true
        end
        out.entries[#out.entries + 1] = { name = entry.name, id = entry.id, qty = entry.qty,
            net = entry.net, at = entry.at, due = entry.due, exact = entry.exact == true,
            unit = entry.unit, auction = entry.auction, some = entry.some }
    end
    out.now = at
    return out
end

--- That gold in money's own words, "86g 56s 87c+" where it may be more: `of` is that answer or one
--- of its entries.
function BBB:SaleNoticesMoney(of)
    local copper = type(of) == "table" and (of.copper or of.net) or nil
    local formatted = copper ~= nil and ask("FormatMoneyIcons", copper) or nil
    if type(formatted) ~= "string" then return nil end
    return (of.more or of.some) and formatted .. "+" or formatted
end

--- What became of each of `rows`, this character's listings as last read (`{ auctionId, endsAt }`),
--- by what the addon heard since: "sold", "ended" or "cancelled" for one that left, "some" for a
--- stack part of which sold, nothing for one still up. A sale that named no number takes one of
--- the listings alike, the last of them to end.
function BBB:SaleNoticesStanding(rows)
    local out = {}
    if not claim() or N.model == nil then return out end
    local groups, alike = {}, {}
    for i, group in ipairs(N.model.groups) do
        for number in pairs(group.ids or {}) do groups[number] = i end
    end
    for _, row in ipairs(rows) do
        local number = row.auctionId
        local i = number ~= nil and groups[number] or nil
        if number ~= nil and N.left[number] ~= nil then
            out[row] = N.left[number]
        elseif i ~= nil then
            if N.model.groups[i].ids[number] == N.SOME then out[row] = "some" end
            alike[i] = alike[i] or {}
            alike[i][#alike[i] + 1] = row
        end
    end
    for i, listed in pairs(alike) do
        local over = #listed - N.model.groups[i].n
        if over > 0 then
            table.sort(listed, function(a, b) return (a.endsAt or 0) > (b.endsAt or 0) end)
            for n = 1, over do out[listed[n]] = "sold" end
        end
    end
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
    return N.pack(N.model, N.coming, N.left)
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
            return BBB.LocaleLabel("PREF_CHAT_SALES", "Say in chat what sold and what came in the mail")
        end,
        hint = function()
            return BBB.LocaleLabel("PREF_CHAT_SALES_HINT",
                "Sales only when the addon can tell the price.")
        end,
    })
end

-- ── Events ──────────────────────────────────────────────────────────────────

do
    local handlers = {
        -- The one source of a sale or an expiry: the game prints its own line from this event
        -- through the chat frame, which raises no chat event.
        AUCTION_HOUSE_SHOW_FORMATTED_NOTIFICATION = function(kind, message, number)
            local heard = notified(kind)
            local name = heard and N.named(message) or nil
            if name == nil then return end
            number = whole(number, 1, N.COPPER_MAX)
            if heard == "sold" then return heardSold(name, number) end
            return heardExpired(name, number)
        end,
        OWNED_AUCTIONS_UPDATED = heardList,
        AUCTION_HOUSE_SHOW = function()
            N.houseOpen, N.pending, N.moved = true, {}, false
            N.soldSeen, N.fresh, N.heard, N.counting = nil, {}, {}, {}
            -- A visit can post or cancel: the record stands only once this visit reads it whole.
            N.doubt = true
            if claim() then N.restate() end
        end,
        AUCTION_HOUSE_CLOSED = function()
            -- A stack still waiting to be counted is told of as away from the house.
            for _, held in pairs(N.counting) do
                if held.upTo ~= nil then bookSome(held) end
            end
            N.houseOpen, N.pending, N.counting = false, {}, {}
            N.soldSeen, N.fresh, N.heard = nil, {}, {}
        end,
        AUCTION_CANCELED = heardLeft("cancelled"),
        AUCTION_HOUSE_AUCTIONS_EXPIRED = heardLeft("ended"),
        AUCTION_HOUSE_AUCTION_CREATED = heardCreated,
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
