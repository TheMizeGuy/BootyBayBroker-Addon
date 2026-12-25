-- SaleNotices.lua, for Retail and WoW Forever: the chat line for a sale of the player's own
-- auction, and the sale gold still on its way to the mailbox. The game's message names the item and
-- mostly the auction's number, never how many of a stack went or at what price. The price comes
-- from the player's listings as last read whole; where that leaves two answers, nothing is said.

local _, BBB = ...

-- Seconds between a sale and its mail, an estimate that no client has confirmed yet.
BBB.SALE_MAIL_DELAY_SECONDS = BBB.SALE_MAIL_DELAY_SECONDS or 3600

local N = {
    GROUPS_MAX = 100,
    COMING_MAX = 60,
    NAME_BYTES = 80,
    -- The longest a listing runs: an older record holds no live listing.
    LISTING_SECONDS = 48 * 3600,
    -- How long an auction mail is kept, by which its `daysLeft` gives the time it arrived.
    MAIL_KEEP_DAYS = 30,
    -- Seconds a mail may seem to arrive before its sale and still be that sale's.
    MAIL_SLACK = 300,
    MAILS_MAX = 100,
    -- Whole reads at the house that a sale the message could not settle waits for.
    PENDING_READS = 2,
    LINE_CHARS = 100,
    -- The packed record's version, and the one before it, which had no auction numbers.
    VERSION = "2", UNNUMBERED = "1",
    LEFT_MAX = 200,
    INT_MAX = 2147483647,
    COPPER_MAX = 2 ^ 53 - 1,
    watchers = {},
    model = nil, coming = {}, turn = {}, unsure = {}, pending = {},
    -- Auctions that left since the last whole read, by number: "sold", "ended" or "cancelled". A
    -- stack that sold in part is marked `N.SOME` on its group and stands.
    left = {}, SOME = "some",
    -- Sales at the house named by number, until a whole read says how many went: `{ name, id, qty,
    -- unit, reads }`.
    counting = {},
    -- Why the record may differ from the list: a change it could not place (`doubt`), and auctions
    -- put up since the last whole read, by number (`unread`).
    doubt = false, unread = {},
    key = nil, houseOpen = false, mailOpen = false, moved = false, flushArmed = false,
    -- This visit's reads at the house: the sold rows of the last read by auction number (nil before
    -- the first), rows seen before their message (`fresh`, by name), and messages without a number
    -- since that read (`heard`, by name).
    soldSeen = nil, fresh = {}, heard = {},
    -- Invoices that already settled a sale this session, so that reading the mail again settles no
    -- other: `{ name, qty, arrived }`.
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

-- `cut` is in basis points. Rounded up, so that the net is never overstated.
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
-- prices), "unpriced". `listing` is the record's auction it was, where that is certain, and `cut`
-- its house's, the highest where it may be any of several. A listing of several units answers one
-- unit and `upTo`, the most that can have gone.
function N.match(model, name, unsure, number)
    if model == nil then return nil, "model" end
    if number ~= nil then
        for i, group in ipairs(model.groups) do
            if group.ids ~= nil and group.ids[number] then
                if group.unit <= 0 then return nil, "unpriced" end
                return { name = group.name, id = group.id, qty = 1, unit = group.unit, index = i,
                    upTo = group.qty > 1 and group.qty or nil, auction = number, listing = number,
                    cut = group.cut }
            end
        end
    end
    if model.stale or model.unnamed then return nil, "model" end
    if unsure ~= nil and unsure[name] then return nil, "unsure" end
    local hit, listings, cut = nil, 0, nil
    for i, group in ipairs(model.groups) do
        local single = number ~= nil and group.ids ~= nil and group.qty == 1
        if group.name == name and group.n > 0 and not single then
            local held = hit ~= nil and model.groups[hit] or nil
            if held ~= nil and held.unit ~= group.unit then return nil, "ambiguous" end
            if held == nil or group.qty > held.qty then hit = i end
            listings = listings + group.n
            local theirs = group.cut or model.cut
            if theirs ~= nil and (cut == nil or theirs > cut) then cut = theirs end
        end
    end
    if hit == nil then return nil, "unmatched" end
    local group = model.groups[hit]
    if group.unit <= 0 then return nil, "unpriced" end
    local only = nil
    if listings == 1 and group.ids ~= nil then only = next(group.ids) end
    local stack = group.qty > 1
    return { name = name, id = group.id, qty = 1, unit = group.unit, index = hit,
        upTo = stack and group.qty or nil, auction = number or only, listing = only, cut = cut }
end

-- Units of `name` at each unit price, and whether any listing has no usable price.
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

-- What a whole read says of `name` against the record before it: the sale, "wait" where nothing has
-- gone yet, or nil where more than one answer fits.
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

-- Characters a player sees in the line, without the colour, icon and link codes.
function N.visible(line)
    line = tostring(line):gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")
    line = line:gsub("|T.-|t", "#"):gsub("|H.-|h", ""):gsub("|h", ""):gsub("||", "|")
    local _, count = line:gsub("[^\128-\191]", "")
    return count
end

-- `name` cut to `chars` whole characters, with an ellipsis.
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

-- One line for all sales of one turn, never over LINE_CHARS: the item's name is shortened first.
-- With a stack among several sales it gives only their count, because a sum would be a guess.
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
-- auctions' numbers, "." between them and "s" after one part of which sold, then its house's cut
-- where that is not the record's, which a reader that predates it leaves. The client's %d casts
-- through 32 bits, so copper, stamps and numbers go through %.0f.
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
            groups[#groups + 1] = ("%s,%d,%d,%.0f,%d,%d,%s%s"):format(escape(group.name),
                group.id or 0, group.qty, group.unit, group.n, group.told or 0,
                table.concat(ids, "."), group.cut and "," .. group.cut or "")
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

-- A group's auction numbers, or nil where the cell holds none.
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

-- Reads this version of the packed record and the one before it; anything unreadable answers nil,
-- {}, {}.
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
                        ids = storedNumbers(f[7]), cut = whole(tonumber(f[8]), 0, 9999) }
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

-- Loads the record of the character now playing, once per character.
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

-- Drop what is due by now: its mail should be in the mailbox. Answers whether anything went.
local function expire(at)
    if at == nil then return false end
    local gone = false
    for i = #N.coming, 1, -1 do
        if N.coming[i].due <= at then
            table.remove(N.coming, i)
            gone = true
        end
    end
    return gone
end

-- The record a sale heard now is settled against: none past the longest listing. It is kept all the
-- same, for what became of the list the Dashboard holds until the next read (SaleNoticesStanding).
local function running()
    local at = now()
    if N.model ~= nil and at ~= nil and at - N.model.at > N.LISTING_SECONDS then return nil end
    return N.model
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

-- A settled sale: gold on the way, and unless `quiet` a part of this turn's one line. The record's
-- cut stands for a sale with none of its own.
local function book(sale, quiet)
    local at = now()
    if at == nil then return end
    local cut = sale.cut or N.model and N.model.cut or 500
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

-- The item's name in a notification, without colour codes, link and brackets.
function N.named(message)
    message = text(message)
    if message == nil then return nil end
    local name = message:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")
        :gsub("|H.-|h%[?(.-)%]?|h", "%1")
    name = name:gsub("^%s+", ""):gsub("%s+$", "")
    if name == "" or #name > N.NAME_BYTES then return nil end
    return name
end

local function notifications()
    local enum = rawget(_G, "Enum")
    local names = type(enum) == "table" and enum.AuctionHouseNotification or nil
    return type(names) == "table" and names or nil
end

-- "sold", "expired" or nil, by the names in the client's enum, never by its numbers.
local function notified(kind)
    local names = notifications()
    kind = BBB.PlainValue(kind)
    if names == nil or kind == nil then return nil end
    if names.AuctionSold ~= nil and kind == names.AuctionSold then return "sold" end
    if names.AuctionExpired ~= nil and kind == names.AuctionExpired then return "expired" end
    return nil
end

local function groupOf(number, model)
    model = model or N.model
    for i, group in ipairs(model ~= nil and number ~= nil and model.groups or {}) do
        if group.ids ~= nil and group.ids[number] then return i end
    end
    return nil
end

-- The stored list's row for auction `number`, or nil.
local function storedRow(number)
    local reading = number ~= nil and ask("DashboardOwnListings") or nil
    for _, row in ipairs(type(reading) == "table" and reading.rows or {}) do
        if row[7] == number then return row end
    end
    return nil
end

-- What the house an auction stands at keeps of it, the faction's own or another (`elsewhere`), or nil
-- where that is the record's.
local function cutThere(elsewhere)
    local cut = whole(ask("CraftCutBps", elsewhere), 0, 9999)
    if N.model == nil or cut == N.model.cut then return nil end
    return cut
end

-- A listing of `name` the record holds without its number, as the form before this one kept them all.
local function unnumbered(name, qty, unit, cut)
    for _, group in ipairs(N.model.groups) do
        local held = 0
        for _ in pairs(group.ids or {}) do held = held + 1 end
        if group.name == name and group.qty == qty and group.unit == unit and group.cut == cut
            and group.n > held then
            return group
        end
    end
    return nil
end

-- The group of an auction the client just named, `name` as it spells it where it does, or nil. The
-- stored list can hold one this record does not: the list it is on came in as the house had shut, or
-- cut short. It joins the record from there, priced as a read prices it (recordOf) and at its own
-- house's cut.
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
    local flags = type(row[8]) == "string" and row[8] or ""
    local unit = flags:find("b", 1, true) and 0 or math.floor((tonumber(row[3]) or 0) / qty)
    local cut = cutThere(flags:find("n", 1, true) ~= nil)
    local same = unnumbered(name, qty, unit, cut)
    if same ~= nil then
        same.ids = same.ids or {}
        same.ids[number] = true
    else
        N.place(N.model, name, id, qty, unit, number, cut)
    end
    N.unread[number] = nil
    N.restate()
    return groupOf(number)
end

-- Takes one listing off the group. A price read before now may have been that listing's own, so the
-- posting rules are told to forget it, as after a cancel.
local function takeOff(index, number, why)
    local group, row = N.model.groups[index], storedRow(number)
    ask("AHPostNoteCancelled", group.id, row and row[6])
    group.n = math.max(0, group.n - 1)
    if number ~= nil then
        -- What did not sell comes back by mail. Of a stack a sale was heard of nobody says how many do.
        local unsold = why ~= "sold" and N.counting[number] == nil and group.ids ~= nil and group.ids[number] == true
        if unsold then ask("MailOnWayBack", group.id, group.qty) end
        if group.ids ~= nil then group.ids[number] = nil end
        N.left[number] = why
    end
end

-- A stack sold by an unknown number of units: booked as one unit, and marked in `model` (else in
-- the record). A stack has one line. A sale that fits several may be any of them, so there is none
-- once as many were said (`N.SOME` marks and `told`) as are still up: each may have had its own.
local function bookSome(sale, model)
    local lines, up, own, alike = 0, 0, nil, nil
    for _, group in ipairs((model or N.model or { groups = {} }).groups) do
        if group.name == sale.name and group.unit == sale.unit then
            lines = lines + (group.told or 0)
            for number, mark in pairs(group.ids or {}) do
                if mark == N.SOME then lines = lines + 1 end
                if number == sale.listing then own = group.ids end
            end
            -- Only a message without a number can mean a listing of one unit.
            if group.n > 0 and (group.qty > 1 or group.ids == nil or sale.auction == nil) then
                up, alike = up + group.n, group
            end
        end
    end
    local said = up > 0 and lines >= up
    if own ~= nil then
        said = said or own[sale.listing] == N.SOME
        own[sale.listing] = N.SOME
    elseif sale.listing ~= nil then
        -- The stack itself has left the list since.
        said = false
    elseif alike ~= nil and not said then
        alike.told = (alike.told or 0) + 1
    end
    -- Another buyer of the same stack adds no line, and adds gold only where the message names a
    -- sale of its own.
    if not said then
        book(sale)
    elseif sale.auction ~= nil and onItsWay(sale.auction) == nil then
        book(sale, true)
    end
end

-- A read at the house may hold a sale before its message comes. The sold row then tells the sale,
-- by the message's number, else only where every such row of the name is alike. Answers whether a
-- row was found.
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
    local sale, why = N.match(running(), name, N.unsure, number)
    if sale ~= nil and sale.upTo == nil then
        takeOff(sale.index, sale.listing, "sold")
        return book(sale)
    end
    -- A listing with a bid ended at a price that no row states: it leaves the list, and nothing is
    -- said.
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
    -- At the house, the next whole read says how many went: by the sale's number, else by what the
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

-- Marks the record stale while it may differ from the player's list.
function N.restate()
    if N.model == nil then return end
    N.model.stale = (N.doubt or next(N.unread) ~= nil) and true or nil
end

-- An expiry removes its own auction by number. Without a number it removes a listing of that name
-- only where all of them are alike and single; else the name says nothing until the next read.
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

-- A change at the house that the record cannot place, so the record settles nothing until the list
-- is read whole again.
local function heardMoved()
    if not N.houseOpen then return end
    N.moved, N.doubt = true, true
    if claim() then N.restate() end
end

-- An auction that left the list, by its number where the record holds it: the answer to the last cancel
-- can come once the house has shut.
local function heardLeft(why)
    return function(number)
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

-- A new auction is unknown until the list is read again, unless it is a post of ours
-- (OwnAuctionCreated).
local function heardCreated(number)
    if not N.houseOpen then return end
    number = whole(number, 1, N.COPPER_MAX)
    if number == nil then return heardMoved() end
    if not claim() or groupOf(number) ~= nil then return end
    N.unread[number] = true
    N.restate()
end

--- Records the player's own post at once: `{ itemId, suffix, name, count, unitCopper, duration }`.
--- A post made just before leaving the house is then known without another read.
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
        N.place(N.model, name, id, count, unit, number,
            cutThere(ask("OwnListElsewhere") == true))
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
    -- Not ipairs, which would stop at a reader this client lacks.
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

-- The name as the sold message spells it: from the link, which holds a variant's whole name, else
-- the item's.
local function rowName(row, id)
    local link = text(row.itemLink)
    local name = link and link:match("|h%[(.-)%]|h") or nil
    if name == nil or name == "" then name = N.itemName(id) end
    if name == nil or #name > N.NAME_BYTES then return nil end
    return name
end

-- The owned list, or nil unless the client has sent all of it and no newer answer is on its way.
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

-- One listing into `model`, beside those alike by name, units, unit price and house: `cut` is its
-- house's where that is not the record's, `mark` N.SOME for a stack part of which sold.
function N.place(model, name, id, qty, unit, number, cut, mark)
    local hit = nil
    for _, group in ipairs(model.groups) do
        if group.name == name and group.qty == qty and group.unit == unit and group.cut == cut then
            hit = group
            break
        end
    end
    if hit == nil then
        if #model.groups >= N.GROUPS_MAX then
            model.unnamed = true
            return
        end
        hit = { name = name, id = id, qty = qty, unit = unit, n = 0, cut = cut }
        model.groups[#model.groups + 1] = hit
    end
    hit.n = hit.n + 1
    if number ~= nil then
        hit.ids = hit.ids or {}
        hit.ids[number] = mark or true
    end
    return hit
end

-- WoW Forever's faction house and the goblins' send a list each. The auctions of another house than the one
-- `list` was read at, those the stored lists hold beside it (Dashboard.lua), stay in `model` as the record
-- `before` has them, but for one whose time is out: it would put a sale of its name in doubt. Answers what was
-- heard of them since they were read, and the names an expiry left in doubt among them.
function N.keepOthers(before, model, list)
    local sent, groups, left, unsure = {}, {}, {}, {}
    for _, row in ipairs(list) do sent[whole(row.auctionID, 1, N.COPPER_MAX) or 0] = true end
    for _, group in ipairs(before ~= nil and before.groups or {}) do
        for number in pairs(group.ids or {}) do groups[number] = group end
    end
    local elsewhere, named = ask("OwnListElsewhere") == true, ask("IsNeutralAuctionHouse") == true
    local reading = ask("DashboardOwnListings")
    for _, row in ipairs(type(reading) == "table" and reading.rows or {}) do
        local number, flags = row[7], tostring(row[8])
        local away, unnamed = flags:find("n", 1, true) ~= nil, flags:find("u", 1, true) ~= nil
        if number ~= nil and not sent[number] and (away ~= elsewhere or elsewhere and (unnamed or not named)) then
            local group = groups[number]
            left[number] = N.left[number]
            if group ~= nil and not (row[5] ~= nil and row[5] <= model.at) then
                local cut = group.cut or before.cut
                local kept = N.place(model, group.name, group.id, group.qty, group.unit, number,
                    cut ~= model.cut and cut or nil, group.ids[number])
                if kept ~= nil then kept.told = group.told end
                unsure[group.name] = N.unsure[group.name]
            end
        end
    end
    return left, unsure
end

-- The record and the sold rows of one read. A stack that several buyers took parts of has one sold
-- row a buyer, joined here by auction number.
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
            -- A listing with a bid can end at that bid, so it has no price here. A sold row's
            -- bidder is its buyer.
            local unit = whole(row.buyoutAmount, 0, N.COPPER_MAX) or 0
            if whole(row.bidAmount, 1) ~= nil
                or (status ~= 1 and BBB.PlainValue(row.bidder) ~= nil) then
                unit = 0
            elseif BBB.OwnedBuyoutIsTotal(status) then
                -- Normalize each buyer's row before joining quantities. Never round a unit price.
                unit = unit % qty == 0 and math.floor(unit / qty) or 0
            end
            local number = whole(row.auctionID, 1, N.COPPER_MAX)
            if status == 1 then
                local seconds = whole(row.timeLeftSeconds, 0, N.INT_MAX)
                local same = number ~= nil and byNumber[number] or nil
                if same ~= nil then
                    if same.unit ~= unit and BBB.OwnedBuyoutIsTotal(status) then same.unit = 0 end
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

-- A part of a stack sold without a number is booked under the stack's own. Where the list shows that
-- stack smaller and no sold row of its number, the part went under another, which nobody gave, and the
-- stack's own sale is yet to come.
local function disown(model, sold)
    for _, entry in ipairs(N.coming) do
        local was = entry.some and groupOf(entry.auction) or nil
        local is = was and groupOf(entry.auction, model) or nil
        if is ~= nil and model.groups[is].qty < N.model.groups[was].qty then
            local own = false
            for _, row in ipairs(sold) do own = own or row.auction == entry.auction end
            if not own then entry.auction = nil end
        end
    end
end

-- Corrects a sale from its sold row: when its gold is due, and how many units of a stack went.
-- Matched by auction number, else only where exactly one sale has that name and count.
local function timeSold(sold, at, cut)
    local changed = false
    for _, row in ipairs(sold) do
        local own, hit, many = false, nil, false
        for _, entry in ipairs(N.coming) do
            if row.auction ~= nil and entry.auction == row.auction then
                own, hit = true, entry
                break
            elseif row.seconds ~= nil and not entry.exact and entry.auction == nil and not entry.some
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

-- Settles the sales named by number: how many went, from the sold row less what is already counted,
-- else from what the listing lost. One that no read answers is told of as an unknown part of the
-- stack.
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
                    qty = went, unit = unit, auction = number, cut = model.cut })
            end
        elseif held.reads < 1 then
            N.counting[number] = nil
            if held.upTo ~= nil then bookSome(held, model) end
        end
    end
    return counted
end

-- Sorts out the sold rows new since the visit's last read: already booked, counted just now, named
-- by a message without a number, or seen before their message (`N.fresh`). The first read only
-- marks its rows as seen.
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
                -- Adds up the sold rows that belong to a sale still waiting, and those whose own
                -- message is yet to come (`unheard`).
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
    local left, unsure = N.keepOthers(before, model, list)
    disown(model, sold)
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
                -- Only where the listings lost exactly the units of the sold rows, at one price,
                -- and less those whose own message is yet to come, so that no unit is booked twice.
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
    N.model, N.unsure, N.moved = model, unsure, false
    N.left, N.unread, N.doubt = left, {}, false
    if changed then notify() end
end

-- ── Mail ────────────────────────────────────────────────────────────────────

-- Each seller invoice settles one sale of its name, count and price made before the mail arrived,
-- else a stack whose count is not known. An invoice that already settled one (`N.used`) settles
-- none when the inbox is read again.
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

--- Gold on its way to this character's mailbox, or nil. `more` says that a stack among the sales
--- may bring more than the one unit counted.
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

--- With a plus where it may be more, as "86g 56s 87c+". `of` is the answer of SaleNoticesComing or
--- one of its entries.
function BBB:SaleNoticesMoney(of)
    local copper = type(of) == "table" and (of.copper or of.net) or nil
    local formatted = copper ~= nil and ask("FormatMoneyIcons", copper) or nil
    if type(formatted) ~= "string" then return nil end
    return (of.more or of.some) and formatted .. "+" or formatted
end

--- What became of each of `rows`, this character's listings as last read (`{ auctionId, endsAt }`),
--- by what the addon heard since: "sold", "ended" or "cancelled" for one that left, "some" for a
--- stack part of which sold, nothing for one still up. A sale that named no number takes one of
--- the listings alike, the last of them to end. `packed`: another character's record, for its rows.
function BBB:SaleNoticesStanding(rows, packed)
    local out, model, left = {}, nil, nil
    if packed ~= nil then
        local held, _, gone = N.unpack(packed)
        model, left = held, gone
    elseif claim() then
        model, left = N.model, N.left
    end
    if model == nil then return out end
    local groups, alike = {}, {}
    for i, group in ipairs(model.groups) do
        for number in pairs(group.ids or {}) do groups[number] = i end
    end
    for _, row in ipairs(rows) do
        local number = row.auctionId
        local i = number ~= nil and groups[number] or nil
        if number ~= nil and left[number] ~= nil then
            out[row] = left[number]
        elseif i ~= nil then
            if model.groups[i].ids[number] == N.SOME then out[row] = "some" end
            alike[i] = alike[i] or {}
            alike[i][#alike[i] + 1] = row
        end
    end
    for i, listed in pairs(alike) do
        local over = #listed - model.groups[i].n
        if over > 0 then
            table.sort(listed, function(a, b) return (a.endsAt or 0) > (b.endsAt or 0) end)
            for n = 1, over do out[listed[n]] = "sold" end
        end
    end
    return out
end

--- When the next gold should arrive: "in 12 m", "in about 12 m" for an estimate, "any moment" under
--- a minute.
function BBB:SaleNoticesDueText(coming)
    coming = coming or self:SaleNoticesComing()
    if type(coming) ~= "table" or coming.nextDue == nil or coming.now == nil then return nil end
    local span = BBB.AgeSpanText(coming.nextDue - coming.now)
    if span == nil then return BBB.LocaleLabel("SALE_DUE_NOW", "any moment") end
    if coming.nextExact then return BBB.FormatLabel("SALE_DUE_IN", "in %s", span) end
    return BBB.FormatLabel("SALE_DUE_ABOUT", "in about %s", span)
end

--- Calls `fn()` after the gold on its way changes.
function BBB:SaleNoticesWatch(fn)
    if not callable(fn) then return false end
    for i = 1, #N.watchers do
        if rawequal(N.watchers[i], fn) then return true end
    end
    N.watchers[#N.watchers + 1] = fn
    return true
end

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

-- Listed under Alerts on the Sections tab: one more row on General would make that tab scroll at
-- the default window size.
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
        -- The only source of a sale or an expiry: the game prints its own line straight to the chat
        -- frame, which raises no chat event.
        AUCTION_HOUSE_SHOW_FORMATTED_NOTIFICATION = function(kind, message, number)
            local heard = notified(kind)
            -- For every sale, named or not and with or without a line of ours: most of a stack's have none.
            if heard == "sold" then ask("AlertSound", "sale") end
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
            -- A visit can post or cancel, so the record counts only once this visit has read the
            -- list whole.
            N.doubt = true
            if claim() then N.restate() end
        end,
        AUCTION_HOUSE_CLOSED = function()
            -- A stack still waiting to be counted is told of as an unknown part.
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
