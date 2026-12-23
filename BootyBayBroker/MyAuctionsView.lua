-- MyAuctionsView.lua — Retail and WoW Forever: the My auctions section, the character
-- playing's listings as the addon last read them at the auction house, shown anywhere, with
-- that read's age, what became of each since, how long it still runs, and the sale gold on its
-- way to the mailbox (SaleNotices.lua). Under them a line for each other character of the
-- player's with auctions, which a click opens to them; no sum or count here takes them in. The
-- rows are Undercuts.lua's (BBB:OwnAuctionRows, OtherAuctionRows): no query, no price accessor,
-- and no press that acts on an auction, since a cancel or a post stays at the house, one
-- confirmed press at a time.

local _, BBB = ...
local UI = BBB.UI
if type(UI) ~= "table" then return end

local label = BBB.LocaleLabel
local SECTION_ID = "myauctions"

-- `rows` the player's own auctions, `others` a list for each other character, `open` those whose
-- line stands open, by key, and `lines` what the list draws: an auction, or a character's line
-- (`{ who = <its list> }`).
local V = { rows = {}, others = {}, open = {}, lines = {}, bands = {}, active = false }

local function callable(value) return type(value) == "function" end

local function call(object, method, ...)
    if type(object) ~= "table" or not callable(object[method]) then return nil end
    local ok, result = pcall(object[method], object, ...)
    if not ok then return nil end
    return result
end

local TEXT = {
    notReadTitle = function() return label("MYAUC_EMPTY_TITLE", "No auctions read yet") end,
    notRead = function()
        return label("MYAUC_EMPTY", "Visit an auctioneer and your listings show here.")
    end,
    noneTitle = function() return label("MYAUC_NONE_TITLE", "Nothing listed") end,
    none = function()
        return label("MYAUC_NONE", "As of your last visit to the auction house.")
    end,
    read = function(age) return BBB.FormatLabel("MYAUC_READ", "Read %s", age) end,
    partial = function() return label("UI_DASH_AUC_PARTIAL", "part of the list") end,
    goldIn = function(span) return BBB.FormatLabel("MYAUC_GOLD_IN", "gold in %s", span) end,
    whoRead = function(age) return BBB.FormatLabel("UI_DASH_AUC_READ", "read %s", age) end,
    whoUndercut = function(count) return BBB.FormatLabel("MYAUC_WHO_UNDERCUT", "%d undercut", count) end,
    whoEnded = function(count) return BBB.FormatLabel("MYAUC_WHO_ENDED", "%d ended", count) end,
    undercut = function(count)
        if count == 1 then
            return BBB.FormatLabel("MYAUC_BADGE_ONE", "%d auction is undercut", count)
        end
        return BBB.FormatLabel("MYAUC_BADGE", "%d auctions are undercut", count)
    end,
}

-- What became of a listing, `{ tone, word }`, in the Auctioning tab's own words.
V.STATUS = {
    undercut = { "warn", function() return label("AUC_OWNED_UNDERCUT", "Undercut") end },
    lowest = { "ok", function() return label("AUC_OWNED_LOWEST", "Lowest") end },
    left = { "muted", function() return label("AUC_CANCEL_SKIPPED", "Left alone") end },
    bid = { "muted", function() return label("AUC_VERDICT_HAS_BID", "Has a bid") end },
    some = { "ok", function() return label("MYAUC_SOME_SOLD", "Some sold") end },
    sold = { "ok", function() return label("AUC_OWNED_SOLD", "Sold") end },
    ended = { "muted", function() return label("MYAUC_ENDED", "Ended") end },
}
V.NONE = { "muted", function() return "—" end }

-- The client's four time bands, shortest first, in the Auctioning tab's own words.
local function edgeHours()
    local fn = BBB.AuctionLongBandEdgeHours
    if not callable(fn) then return 12 end
    local ok, hours = pcall(fn)
    return (ok and tonumber(hours)) or 12
end

V.TIME_LEFT = {
    function() return label("AUC_TIME_SHORT", "under 30 min") end,
    function() return label("AUC_TIME_MEDIUM", "30 min – 2 h") end,
    function() return BBB.FormatLabel("AUC_TIME_LONG", "2 – %d h", edgeHours()) end,
    function() return BBB.FormatLabel("AUC_TIME_VERY_LONG", "over %d h", edgeHours()) end,
}

-- The most seconds a listing read in the band can have left.
function V.bandEnd(band)
    if band == 1 then return 30 * 60 elseif band == 2 then return 2 * 3600
    elseif band == 3 then return edgeHours() * 3600 elseif band == 4 then return 48 * 3600 end
    return nil
end

-- A sold listing says when its gold is due, with "~" before an estimate. One whose end the read did
-- not keep says its time band.
function V.timeText(row, now)
    if row.status == "ended" then return "—" end
    if row.due ~= nil then
        local span = now and BBB.AgeSpanText(math.ceil((row.due - now) / 60) * 60)
        if span == nil then return label("SALE_DUE_NOW", "any moment") end
        return TEXT.goldIn((row.exact and "" or "~") .. span)
    end
    if row.endsAt ~= nil then
        return (now and callable(BBB.AuctionTimeLeftText) and BBB.AuctionTimeLeftText(row.endsAt, now))
            or "—"
    end
    return V.timeLeftText(tonumber(row.band) or 0, now and row.readAt and math.max(0, now - row.readAt))
end

-- A band gives only an upper bound, so once the read is a minute old this says "up to".
function V.timeLeftText(band, elapsed)
    local word = V.TIME_LEFT[band]
    if word == nil then return "—" end
    if elapsed == nil or elapsed < 60 then return word() end
    local left = V.bandEnd(band) - elapsed
    if left <= 0 then return "—" end
    local unit = left > 86400 and 3600 or 60
    local span = BBB.AgeSpanText(math.ceil(left / unit) * unit, { units = 2 })
    if span == nil then return "—" end
    return BBB.FormatLabel("MYAUC_TIME_UP_TO", "up to %s", span)
end

-- Sizes the time column: the longest time left and the longest wait for a sale's gold.
local function widestTimeWord(measure)
    local best, widest = nil, -1
    local words = {}
    for _, seconds in ipairs({ 23 * 3600 + 59 * 60, 47 * 3600 }) do
        words[#words + 1] = BBB.AgeSpanText(seconds, { units = 2 })
    end
    words[#words + 1] = TEXT.goldIn("~" .. (BBB.AgeSpanText(59 * 60) or "59 m"))
    for _, text in ipairs(words) do
        local width = measure(text)
        if width > widest then best, widest = text, width end
    end
    return best
end

local function widestStatus(measure)
    local best, widest = nil, -1
    for _, status in pairs(V.STATUS) do
        local text = status[2]()
        if measure(text) > widest then best, widest = text, measure(text) end
    end
    return best
end

-- On a narrow window the unit price goes first, then the time left.
V.COLUMNS = {
    { key = "item", cell = "item", titleId = "ITEM", flex = true, min = 112, sortable = false },
    { key = "qty", cell = "num", titleId = "QTY", width = 40, priority = 2, justify = "RIGHT",
      sortable = false },
    { key = "each", cell = "money", titleKey = "UI_LEDGER_COL_UNIT", titleFallback = "Unit price",
      priority = 4, sortable = false },
    { key = "total", cell = "money", titleKey = "AUC_COL_TOTAL", titleFallback = "Total",
      priority = 1, sortable = false },
    { key = "timeLeft", cell = "text", titleId = "TIME_LEFT", width = 70, priority = 3,
      sortable = false, lead = true, sample = widestTimeWord },
    { key = "status", cell = "badge", titleId = "STATUS", width = 60, priority = 1,
      sortable = false, sample = widestStatus },
}

-- The end that a cut name keeps, where two names of one kind differ: "Lesser Bracers| of the Bear",
-- "Formula: Enchant Bracer| - Minor Stamina".
function V.nameTail(name)
    if type(name) ~= "string" then return nil end
    local chars = 0
    for i = 1, #name do
        local byte = name:byte(i)
        if byte < 0x80 or byte > 0xBF then chars = chars + 1 end
    end
    local seen = 0
    for i = 1, #name - 1 do
        local byte = name:byte(i)
        if byte < 0x80 or byte > 0xBF then
            seen = seen + 1
            if byte == 32 and seen * 2 > chars then return name:sub(i) end
        end
    end
    return nil
end

-- The icon gives way to this width before a listing's name is cut.
V.COLUMNS[1].want = function(measure)
    local best, widest = nil, -1
    for _, row in ipairs(V.lines) do
        if type(row.name) == "string" and measure(row.name) > widest then
            best, widest = row.name, measure(row.name)
        end
    end
    return best
end

local function writeText(region, text)
    if type(region) ~= "table" or not callable(region.SetResolver) then return end
    region._myAucText = text
    if region._myAucFn == nil then
        local owner = region
        region._myAucFn = function() return owner._myAucText end
    end
    pcall(region.SetResolver, region, region._myAucFn)
end

-- A read's rows in their own order (Undercuts.lua), each under the version's whole name. The time
-- bands of those whose end it did not keep join `V.bands`, but for another character's that has ended:
-- that one stays listed, and its band has nothing more to say.
local function rowsOf(reading)
    local rows = {}
    for _, row in ipairs(reading and reading.rows or {}) do
        -- Its own list's: on WoW Forever each house has one.
        local readAt = row.readAt or reading.at
        if row.endsAt == nil and row.due == nil and not (reading.key and row.status == "ended") then
            local band = tonumber(row.band) or 0
            V.bands[band .. "@" .. tostring(readAt)] = { band, readAt }
        end
        local name, _, tail = nil, nil, nil
        local version = (tonumber(row.itemSuffix) or 0) > 0
        if version and callable(BBB.ItemVersionName) then
            local ok, whole, _, ends = pcall(BBB.ItemVersionName, BBB, row.itemId, row.itemSuffix)
            if ok then name, tail = whole, ends end
        end
        -- A version's name waits for its item to load, and that paints the page: the cell alone would draw
        -- the item's own name.
        name = name or row.name or UI.ItemName(row.itemId, version and V.later or nil)
        rows[#rows + 1] = { itemId = row.itemId, qty = row.count, total = row.total,
            each = row.unitCopper, band = row.band, endsAt = row.endsAt, due = row.due,
            exact = row.exact, net = row.net, leaves = row.leaves, status = row.status, sold = row.sold,
            say = row.say, name = name, readAt = readAt,
            link = version and row.link or nil,
            tail = tail or V.nameTail(name) }
    end
    return rows
end

-- ── The player's other characters ───────────────────────────────────────────

-- When `row` next leaves the words it has: once it runs out, and once an ended one is listed no more.
local function turnsAt(row)
    return row.due or row.leaves or (row.status ~= "ended" and row.endsAt) or nil
end

-- Their lists, each with its rows as the page draws them and the first moment one of them turns.
local function othersOf(own)
    local out = {}
    for _, list in ipairs(callable(BBB.OtherAuctionRows) and call(BBB, "OtherAuctionRows", own) or {}) do
        local who = { key = list.key, name = BBB.SafeEcho(list.name, 128), at = list.at, partial = list.partial,
            undercut = list.undercut, ended = list.ended, rows = rowsOf(list) }
        for _, row in ipairs(who.rows) do
            local at = turnsAt(row)
            if at ~= nil then who.turns = math.min(who.turns or at, at) end
        end
        out[#out + 1] = who
    end
    return out
end

-- What the list draws: the player's own, then a line a character, its auctions under one that is open.
local function layLines()
    V.lines = {}
    for _, row in ipairs(V.rows) do V.lines[#V.lines + 1] = row end
    for _, who in ipairs(V.others) do
        V.lines[#V.lines + 1] = { who = who }
        for _, row in ipairs(V.open[who.key] and who.rows or {}) do V.lines[#V.lines + 1] = row end
    end
end

-- What a character's line says after its name: "read 9 h ago · 4 undercut · 2 ended".
local function whoWords(who, now)
    local age = now and BBB.AgeAgoText(math.max(0, now - who.at)) or nil
    local parts = { age and TEXT.whoRead(age) or nil }
    if who.partial then parts[#parts + 1] = TEXT.partial() end
    if who.undercut > 0 then parts[#parts + 1] = TEXT.whoUndercut(who.undercut) end
    if who.ended > 0 then parts[#parts + 1] = TEXT.whoEnded(who.ended) end
    return table.concat(parts, BBB.JoinSeparator())
end

-- How wide `region` draws its words, a face's slack past their measure included.
local function drawnWidth(region)
    local width = UI.TextWidth(region, 0)
    return width + (callable(UI.SectionTextSlack) and UI.SectionTextSlack(width) or 0)
end

-- One pooled row as a character's line, or as an auction's again (`who` nil): the mark that opens it
-- where an item has its icon, the name where an item has its own, and the rest of the line after it.
-- The name gives way to that, down to WHO_NAME_MIN; the row's hover says what is cut (`who.cut` the
-- name, `who.short` the rest).
local WHO_MARK, WHO_GAP, WHO_NAME_MIN = 14, 4, 56

local function paintWho(row, who)
    if who == nil then
        if row.whoName ~= nil then
            call(row.whoMark, "Hide")
            call(row.whoName, "Hide")
            call(row.whoFacts, "Hide")
        end
        return
    end
    local item = row.cells.item
    if row.whoName == nil then
        row.whoMark = UI.Glyph(row, "chevronRight", { size = WHO_MARK, token = "text.mid",
            point = { "LEFT", item, "LEFT", 0, 0 } })
        row.whoName = UI.Label(row, { font = "body", color = "text.hi" })
        row.whoFacts = UI.Label(row, { font = "body", color = "text.mid",
            point = { { "LEFT", row.whoName, "RIGHT", WHO_GAP, 0 },
                { "RIGHT", row, "RIGHT", -(UI.LIST_RIGHT_GUTTER or 8), 0 } } })
    end
    local name, facts = row.whoName, row.whoFacts
    local inset = math.max(call(item, "NameInset") or 0, WHO_MARK + WHO_GAP)
    call(name, "ClearAllPoints")
    call(name, "SetPoint", "LEFT", item, "LEFT", inset, 0)
    writeText(name, who.name)
    writeText(facts, (BBB.JoinSeparator():gsub("^%s+", "")) .. whoWords(who, V.now))
    UI.SetGlyph(row.whoMark, V.open[who.key] and "chevronDown" or "chevronRight")
    local room = (call(V.list, "LaidWidth") or 0) - (UI.LIST_LEFT_GUTTER or 8) - (UI.LIST_RIGHT_GUTTER or 8)
        - (UI.SCROLLBAR_WIDTH or 13) - inset - WHO_GAP
    local whole, rest = drawnWidth(name), drawnWidth(facts)
    local wide = math.min(whole, math.max(room - rest, WHO_NAME_MIN))
    call(name, "SetWidth", math.max(1, wide))
    who.cut, who.short = whole > wide or nil, rest > room - wide or nil
    call(row.whoMark, "Show")
    call(name, "Show")
    call(facts, "Show")
end

-- An auction's cells say nothing on a character's line.
local function emptyCells(cells)
    if cells.item ~= nil then cells.item:SetItem(nil, nil, " ", true) end
    for _, key in ipairs({ "qty", "each", "total", "timeLeft" }) do writeText(cells[key], "") end
    if cells.status ~= nil then
        call(cells.status, "SetState", "muted")
        call(cells.status.glyph, "SetAlpha", 0)
        call(cells.status.glyphMark, "SetAlpha", 0)
    end
end

local function makeProvider()
    local provider = { columns = V.COLUMNS, cache = UI.RowCache(V.COLUMNS), rows = {} }
    function provider:count() return #self.rows end
    function provider:idFor(i) return i end
    function provider:idIsStable() return true end
    function provider:Fill(rows)
        self.rows = rows
        self.cache:InvalidateAll()
        for i, row in ipairs(rows) do
            if row.name then self.cache:Set(i, "item", row.name) end
            if row.qty then self.cache:Set(i, "qty", tostring(row.qty)) end
        end
    end
    function provider:bind(row, i)
        local record, cells = self.rows[i], row.cells
        if record == nil or cells == nil then return end
        paintWho(row, record.who)
        if record.who ~= nil then return emptyCells(cells) end
        local item, name = cells.item, self.cache:Get(i, "item")
        if item ~= nil and name ~= nil and callable(item.BindItem) then
            item:BindItem(record.itemId, name, nil, record.link, record.tail)
        elseif item ~= nil then
            item:SetItem(record.itemId, nil, name)
            call(item, "SetExactLink", record.link)
        end
        if cells.qty then cells.qty:SetNumber(record.qty) end
        for _, key in ipairs({ "each", "total" }) do
            local cell = cells[key]
            if cell ~= nil then
                if record[key] > 0 then
                    if callable(cell.BindCopper) then cell:BindCopper(record[key]) else cell:SetCopper(record[key]) end
                else
                    writeText(cell, "—")
                end
            end
        end
        if cells.timeLeft then writeText(cells.timeLeft, V.timeText(record, V.now)) end
        if cells.status and callable(cells.status.SetState) then
            local status = V.STATUS[record.status]
            local shown = status or V.NONE
            -- "Lowest" by held prices was not checked at the auction house, so it takes the quiet
            -- tone.
            local quiet = record.status == "lowest" and record.say ~= nil and record.say.held
            cells.status:SetState(quiet and "muted" or shown[1], shown[2])
            for _, mark in pairs({ a = cells.status.glyph, b = cells.status.glyphMark }) do
                call(mark, "SetAlpha", status ~= nil and 1 or 0)
            end
        end
    end
    -- Where the Time left column is away, what its cell would say. Then what the Status rests on: the
    -- figure under the name of where it is from, and its age, but for a min buyout the item tooltip over
    -- the row already says; before them that some of an undercut stack sold. For a sold one what it
    -- brings, in the Dashboard's own word: the row shows its price.
    function provider:hoverLines(_, i, write)
        local record = self.rows[i]
        if record ~= nil and record.who ~= nil then
            local who = record.who
            if who.cut or who.short then write:Head(who.name) end
            if who.short then write:Text(whoWords(who, V.now)) end
            return
        end
        if record ~= nil and call(V.list, "ColumnShown", "timeLeft") == false then
            local time = V.timeText(record, V.now)
            if record.due ~= nil then
                write:Text(UI.OpenOnCapital(time))
            elseif time ~= "—" then
                write:Pair(UI.ColumnLabel("TIME_LEFT"), time)
            end
        end
        if record ~= nil and record.net ~= nil and callable(BBB.FormatMoneyIcons) then
            write:Pair(label("UI_DASH_COMING_TOTAL", "After the cut"), BBB:FormatMoneyIcons(record.net))
        end
        local say = record ~= nil and record.say or nil
        if say == nil then return end
        if record.sold and record.status ~= "some" then write:Text(V.STATUS.some[2]()) end
        if say.held and not say.peer and V.tooltipSays() then return end
        local coins = say.lowestCopper ~= nil and callable(BBB.FormatMoneyIcons)
            and BBB:FormatMoneyIcons(say.lowestCopper) or nil
        if type(coins) ~= "string" then return end
        write:Pair(say.held and label("SHOP_LOWEST_BUYOUT", "Min buyout")
            or label("AUC_COL_LOWEST", "Lowest"), coins)
        local age = say.age()
        if type(age) == "string" then write:Age(age) end
    end
    return provider
end

-- Whether the item tooltip over a row already shows the held min buyout and its age.
function V.tooltipSays()
    local ok, on = pcall(BBB.ProfileTable, BBB, "tooltip")
    if not ok or type(on) ~= "table" or not on.enabled or on.buyout == false then return false end
    if callable(BBB.TooltipKeepsBuyout) and call(BBB, "TooltipKeepsBuyout") == true then return true end
    return not callable(BBB.TooltipKeyHeld) or call(BBB, "TooltipKeyHeld") == true
end

local function metaText()
    local reading = V.reading
    if reading == nil then return nil end
    local age = reading.at and BBB:AgeSinceText(reading.at) or nil
    local out = age and TEXT.read(age) or nil
    if reading.partial then
        out = out and (out .. BBB.JoinSeparator() .. TEXT.partial()) or TEXT.partial()
    end
    return out
end

local function comingText()
    local coming = V.coming
    if type(coming) ~= "table" or not callable(BBB.FormatMoneyIcons) then return nil end
    local money = BBB:SaleNoticesMoney(coming)
    local due = BBB:SaleNoticesDueText(coming)
    if money == nil or due == nil then return nil end
    return BBB.FormatLabel("UI_LAUNCHER_COMING", "Gold on the way: %s, next %s", money, due)
end

-- What every auction still up asks for together, by the Dashboard's own name for it; with none of
-- the player's own over other characters' lines, the list's empty state in its own title.
local function totalText()
    if #V.rows == 0 and #V.others > 0 then
        return V.reading ~= nil and TEXT.noneTitle() or TEXT.notReadTitle()
    end
    local asked = 0
    for _, row in ipairs(V.rows) do
        if row.status ~= "sold" and row.status ~= "ended" then asked = asked + row.total end
    end
    local sum = asked > 0 and callable(BBB.FormatMoneyIcons) and BBB:FormatMoneyIcons(asked) or nil
    if type(sum) ~= "string" then return nil end
    return label("UI_DASH_AUCTIONS_ASKED", "Total buyout") .. " " .. sum
end

-- How wide `text` draws in that line's face.
local function lineWidth(text)
    writeText(V.probe, text)
    return drawnWidth(V.probe)
end

-- The gold on its way, with the total at the row's right end where both fit, else on the next line.
-- Where the gold alone overfills the row, the total is left out.
local function paintLine(width)
    local header = V.header
    if header == nil or header.hint == nil then return end
    V.room = tonumber(width) or V.room
    local gold, total, right = comingText(), totalText(), nil
    if gold ~= nil and total ~= nil and header.total ~= nil and V.probe ~= nil and V.room ~= nil then
        local own = lineWidth(gold)
        if own + 16 + lineWidth(total) <= V.room then
            total, right = nil, total
        elseif own > V.room then
            total = nil
        end
    end
    writeText(header.hint, gold ~= nil and total ~= nil and gold .. "\n" .. total or gold or total)
    if header.total ~= nil then
        writeText(header.total, right)
        call(header.total, right ~= nil and "Show" or "Hide")
    end
end

-- Also true once a sale's gold is due, or an ended listing is to leave the page.
local function listingEnded(now)
    for _, row in ipairs(V.rows) do
        local over = turnsAt(row)
        if over ~= nil and over <= now then return true end
    end
    for _, who in ipairs(V.others) do
        if who.turns ~= nil and who.turns <= now then return true end
    end
    if not callable(BBB.OwnedAuctionEnded) then return false end
    for _, read in pairs(V.bands) do
        if BBB.OwnedAuctionEnded(read[1], read[2], now) then return true end
    end
    return false
end

-- These times change without a game event. The rows are kept until a listing has certainly ended.
local function paintClock(now)
    V.now = now
    V.elapsed = (V.reading and V.reading.at and now) and math.max(0, now - V.reading.at) or nil
    V.coming = call(BBB, "SaleNoticesComing")
    local header = V.header
    if header ~= nil then
        if header.meta then header.meta:SetResolver(metaText) end
        paintLine()
        call(header, "Layout")
    end
    if not now or not V.active then return end
    local delay = V.elapsed and (60 - V.elapsed % 60) or nil
    local function wake(at)
        if at ~= nil and at > now then delay = math.min(delay or at - now, at - now) end
    end
    for _, row in ipairs(V.lines) do
        if row.who ~= nil then
            -- A character's line turns with its age, and as one of its auctions ends.
            wake(call(BBB, "ScanAgeChangesAt", row.who.at))
            wake(row.who.turns)
        else
            -- The next minute the row's own time turns.
            local ends = row.due or (row.status ~= "ended" and row.endsAt) or nil
            if ends ~= nil and ends > now then delay = math.min(delay or 60, (ends - now - 1) % 60 + 1) end
        end
    end
    local left = V.coming and V.coming.nextDue and V.coming.nextDue - now
    if left and left > 0 then delay = math.min(delay or 60, left, left % 60 + 1) end
    if not delay then return end
    -- The last second of a time band is inclusive.
    if listingEnded(now + 1) then delay = 1 end
    local due = now + delay
    if V.tickAt and V.tickAt <= due and V.tickAt > now then return end
    V.tickAt = due
    if not BBB.ClientAfter(delay, function()
        if V.tickAt ~= due then return end
        V.tickAt = nil
        if not V.active or not call(V.container, "IsVisible") then return end
        local current = call(BBB, "ServerNow")
        if not current or current <= now then return end
        V.tick(current)
    end) then V.tickAt = nil end
end

function V.tick(now)
    if listingEnded(now) then return V.paint() end
    paintClock(now)
    if #V.lines > 0 then call(V.list, "Refresh") end
    call(V.stack, "Reflow")
end

local function fillList()
    if V.list == nil or V.provider == nil then return end
    V.provider:Fill(V.lines)
    pcall(V.list.SetProvider, V.list, V.provider)
end

-- A click on a character's line opens its auctions under it, scrolled into sight as far as the line
-- itself stays there; a second one folds them.
local function onRow(_, index)
    local who = V.lines[index] and V.lines[index].who
    if who == nil then return end
    V.open[who.key] = not V.open[who.key] or nil
    layLines()
    paintClock(call(BBB, "ServerNow"))
    fillList()
    local whole = tonumber(call(V.list, "VisibleRows")) or 0
    if V.open[who.key] and whole > 0 then
        call(V.list, "RevealId", math.min(index + #who.rows, index + whole - 1))
    end
end

function V.paint()
    if V.container == nil then return false end
    local ok, reading = false, nil
    if callable(BBB.OwnAuctionRows) then ok, reading = pcall(BBB.OwnAuctionRows, BBB) end
    V.reading = ok and type(reading) == "table" and reading or nil
    V.bands = {}
    V.rows, V.others = rowsOf(V.reading), othersOf(V.reading)
    layLines()
    paintClock(call(BBB, "ServerNow"))
    fillList()
    call(V.stack, "Reflow")
    V.paints = (V.paints or 0) + 1
    return true
end

-- On the next frame, so that the Dashboard reads the same answer first.
function V.later()
    if not V.active or V.queued then return end
    V.queued = true
    local function run()
        V.queued = false
        if V.active then V.paint() end
    end
    if not BBB.ClientAfter(0, run) then run() end
end

local function build(container)
    V.container = container
    if not (callable(UI.Stack) and callable(UI.SectionHeader) and callable(UI.List)
        and callable(UI.RowCache)) then
        return true
    end
    local stack = UI.Stack(container, { gap = "sm",
        point = { { "TOPLEFT", container, "TOPLEFT", 0, 0 },
            { "BOTTOMRIGHT", container, "BOTTOMRIGHT", 0, 0 } } })
    if stack == nil then return true end
    V.stack, container.stack = stack, stack
    local host = stack:Host()
    local header = UI.SectionHeader(host, {
        titleResolver = function() return UI.SectionLabel(SECTION_ID) end,
    })
    if header == nil then return true end
    V.header, container.header = header, header
    header.total = header.hint ~= nil and UI.Label(header, { font = "body", color = "text.mid",
        justify = "RIGHT", point = { "TOPRIGHT", header.hint, "TOPRIGHT", 0, 0 } }) or nil
    V.probe = UI.Label(header, { font = "body" })
    for _, region in ipairs({ header.total, V.probe }) do
        call(region, "SetWordWrap", false)
        call(region, "Hide")
    end
    -- The stack hands the header its width before it measures it, so the line is laid out for that
    -- width.
    local take = header.SetTextWidth
    function header:SetTextWidth(width)
        if width ~= V.room then paintLine(width) end
        return take(self, width)
    end
    stack:Add(header, { measure = true })
    V.provider = makeProvider()
    local list = UI.List(host, {
        stateFill = true, selectionMode = "none", onRowPress = onRow,
        emptyState = {
            titleResolver = function()
                if V.reading ~= nil then return TEXT.noneTitle() end
                return TEXT.notReadTitle()
            end,
            becauseResolver = function()
                if V.reading ~= nil then return TEXT.none() end
                return TEXT.notRead()
            end,
        },
    })
    if list == nil then return true end
    V.list, container.list = list, list
    stack:Add(list, { fill = true })
    call(container, "HookScript", "OnShow", function() if V.active then V.paint() end end)
    return true
end

local entry = {}
entry.build = function(container) return build(container) end
entry.activate = function()
    V.active = true
    return V.paint()
end
entry.refresh = function() return V.paint() end
entry.deactivate = function()
    V.active = false
    return true
end
-- How many auctions Cancel next would take, the count the Undercuts tab carries.
entry.badge = function()
    local count = call(BBB, "UndercutHeldCount") or 0
    if count < 1 then return nil end
    return "warn", count
end
entry.badgeText = function()
    local count = call(BBB, "UndercutHeldCount") or 0
    return count > 0 and TEXT.undercut(count) or nil
end

if callable(UI.RegisterSection) then pcall(UI.RegisterSection, SECTION_ID, entry) end
if callable(BBB.SaleNoticesWatch) then
    BBB:SaleNoticesWatch(function()
        V.later()
        call(BBB, "UndercutsChanged")
    end)
end
if callable(BBB.UndercutsWatch) then
    BBB:UndercutsWatch(function()
        V.later()
        if callable(UI.RefreshSectionBadge) then pcall(UI.RefreshSectionBadge, SECTION_ID) end
    end, function()
        local window = callable(UI.WindowFrame) and UI.WindowFrame() or nil
        return window ~= nil and window:IsShown() == true
    end)
end

do
    local create = rawget(_G, "CreateFrame")
    local ok, frame = false, nil
    if callable(create) then ok, frame = pcall(create, "Frame") end
    if ok and type(frame) == "table" and callable(frame.SetScript) and callable(frame.RegisterEvent) then
        frame:SetScript("OnEvent", function() V.later() end)
        pcall(frame.RegisterEvent, frame, "OWNED_AUCTIONS_UPDATED")
    end
end

BBB._seams.MyAuctionsViewState = function()
    local function shown(from)
        local rows = {}
        for i, row in ipairs(from) do
            rows[i] = { itemId = row.itemId, qty = row.qty, each = row.each, total = row.total,
                band = row.band, name = row.name, status = row.status,
                time = V.timeText(row, V.now) }
        end
        return rows
    end
    local others = {}
    for i, who in ipairs(V.others) do
        others[i] = { key = who.key, name = who.name, open = V.open[who.key] == true, rows = shown(who.rows) }
    end
    return { active = V.active, paints = V.paints or 0, rows = shown(V.rows), others = others,
        readAt = V.reading and V.reading.at or nil, partial = V.reading and V.reading.partial or nil }
end
