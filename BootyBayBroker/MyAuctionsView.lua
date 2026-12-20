-- MyAuctionsView.lua — Retail and WoW Forever: the My auctions section, the character
-- playing's listings as the addon last read them at the auction house, shown anywhere, with
-- that read's age, and the sale gold on its way to the mailbox (SaleNotices.lua). It reads the
-- Dashboard's own reading (BBB:DashboardOwnListings): no query, no price accessor, and no press
-- of any kind, since a cancel or a post stays at the house, one confirmed press at a time.

local _, BBB = ...
local UI = BBB.UI
if type(UI) ~= "table" then return end

local label = BBB.LocaleLabel
local SECTION_ID = "myauctions"

local V = { rows = {}, active = false }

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
}

-- The words for a listing's time left as the read found it: Auctioning's own.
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

-- Where each band ends, in seconds: a listing read in it has at most that long left then.
function V.bandEnd(band)
    if band == 1 then return 30 * 60 elseif band == 2 then return 2 * 3600
    elseif band == 3 then return edgeHours() * 3600 elseif band == 4 then return 48 * 3600 end
    return nil
end

-- A listing's time left: the band's words as read, and once the read is a minute old the
-- most it can have left now.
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

-- The widest of the words the column draws: the bands', and the most left
-- in its longest spelling (two units of hours and minutes, or of days and hours).
local function widestTimeWord(measure)
    local best, widest = nil, -1
    local words = {}
    for _, seconds in ipairs({ 23 * 3600 + 59 * 60, 47 * 3600 + 59 * 60 }) do
        local span = BBB.AgeSpanText(seconds, { units = 2 })
        if span ~= nil then words[#words + 1] = BBB.FormatLabel("MYAUC_TIME_UP_TO", "up to %s", span) end
    end
    for _, word in ipairs(V.TIME_LEFT) do
        local ok, text = pcall(word)
        if ok and type(text) == "string" then words[#words + 1] = text end
    end
    for _, text in ipairs(words) do
        local width = measure(text)
        if width > widest then best, widest = text, width end
    end
    return best
end

-- Item, count, each, total and time left; the item takes what the others leave, and the time
-- left, then the price each, go first on a narrow window.
V.COLUMNS = {
    { key = "item", cell = "item", titleId = "ITEM", flex = true, min = 112, sortable = false },
    { key = "qty", cell = "num", titleId = "QTY", width = 40, priority = 2, justify = "RIGHT",
      sortable = false },
    { key = "each", cell = "money", titleKey = "UI_LEDGER_COL_UNIT", titleFallback = "Unit price",
      priority = 3, sortable = false },
    { key = "total", cell = "money", titleKey = "AUC_COL_TOTAL", titleFallback = "Total",
      priority = 1, sortable = false },
    { key = "timeLeft", cell = "text", titleId = "TIME_LEFT", width = 70, priority = 4,
      sortable = false, lead = true, sample = widestTimeWord },
}

-- The end of a name its cell keeps whole when the name is cut (the item cell's tail): its
-- words from the first space past its middle, where two names of one kind differ ("Lesser
-- Bracers| of the Bear", "Formula: Enchant Bracer| - Minor Stamina"). nil where it has none.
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

-- The widest name the list draws, so its icon gives way before a listing's name is cut.
V.COLUMNS[1].want = function(measure)
    local best, widest = nil, -1
    for _, row in ipairs(V.rows) do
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

-- The rows in the reading's own order, ending soonest first, then by name.
local function rowsOf(reading)
    local rows = {}
    V.bands = {}
    for _, row in ipairs(reading and reading.rows or {}) do
        local id, qty, total = tonumber(row[1]), tonumber(row[2]), tonumber(row[3])
        if id and qty and qty > 0 then
            local band = tonumber(row[4]) or 0
            V.bands[band] = true
            local name = UI.ItemName(id)
            rows[#rows + 1] = { itemId = id, qty = qty, total = total or 0,
                each = total and math.floor(total / qty) or 0, band = band,
                name = name, tail = V.nameTail(name) }
        end
    end
    table.sort(rows, function(a, b)
        local ab, bb = a.band > 0 and a.band or 9, b.band > 0 and b.band or 9
        if ab ~= bb then return ab < bb end
        local an, bn = a.name or "", b.name or ""
        if an ~= bn then return an < bn end
        return a.itemId < b.itemId
    end)
    return rows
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
            self.cache:Set(i, "qty", tostring(row.qty))
        end
    end
    function provider:bind(row, i)
        local record, cells = self.rows[i], row.cells
        if record == nil or cells == nil then return end
        local item, name = cells.item, self.cache:Get(i, "item")
        if item ~= nil and name ~= nil and callable(item.BindItem) then
            item:BindItem(record.itemId, name, nil, nil, record.tail)
        elseif item ~= nil then
            item:SetItem(record.itemId, nil, name)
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
        if cells.timeLeft then
            writeText(cells.timeLeft, V.timeLeftText(record.band, V.elapsed))
        end
    end
    return provider
end

-- The header's right-hand fact: when the list was read, and whether it was the whole list.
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

-- The line under the title while sale gold is on its way: the minimap button's own words.
local function comingText()
    local coming = V.coming
    if type(coming) ~= "table" or not callable(BBB.FormatMoneyIcons) then return nil end
    local money = BBB:FormatMoneyIcons(coming.copper)
    local due = BBB:SaleNoticesDueText(coming)
    if money == nil or due == nil then return nil end
    return BBB.FormatLabel("UI_LAUNCHER_COMING", "Gold on the way: %s, next %s", money, due)
end

local function listingEnded(now)
    if not V.reading or not callable(BBB.OwnedAuctionEnded) then return false end
    for band in pairs(V.bands) do
        if BBB.OwnedAuctionEnded(band, V.reading.at, now) then return true end
    end
    return false
end

-- The read's age, the upper bounds and the next delivery can all change without
-- a game event. Reuse the rows until a listing has certainly ended.
local function paintClock(now)
    V.elapsed = (V.reading and V.reading.at and now) and math.max(0, now - V.reading.at) or nil
    V.coming = call(BBB, "SaleNoticesComing")
    local header = V.header
    if header ~= nil then
        if header.meta then header.meta:SetResolver(metaText) end
        if header.hint then header.hint:SetResolver(comingText) end
        call(header, "Layout")
    end
    if not now or not V.active then return end
    local delay = V.elapsed and (60 - V.elapsed % 60) or nil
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
    if #V.rows > 0 then call(V.list, "Refresh") end
    call(V.stack, "Reflow")
end

function V.paint()
    if V.container == nil then return false end
    local ok, reading = false, nil
    if callable(BBB.DashboardOwnListings) then ok, reading = pcall(BBB.DashboardOwnListings, BBB) end
    V.reading = ok and type(reading) == "table" and reading or nil
    V.rows = rowsOf(V.reading)
    paintClock(call(BBB, "ServerNow"))
    if V.list ~= nil and V.provider ~= nil then
        V.provider:Fill(V.rows)
        pcall(V.list.SetProvider, V.list, V.provider)
    end
    call(V.stack, "Reflow")
    V.paints = (V.paints or 0) + 1
    return true
end

-- A change under the open section, read on the next frame so the Dashboard's own reading of
-- the same answer lands first.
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
    stack:Add(header, { measure = true })
    V.provider = makeProvider()
    local list = UI.List(host, {
        stateFill = true,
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

if callable(UI.RegisterSection) then pcall(UI.RegisterSection, SECTION_ID, entry) end
if callable(BBB.SaleNoticesWatch) then BBB:SaleNoticesWatch(V.later) end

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
    local rows = {}
    for i, row in ipairs(V.rows) do
        rows[i] = { itemId = row.itemId, qty = row.qty, each = row.each, total = row.total,
            band = row.band }
    end
    return { active = V.active, paints = V.paints or 0, rows = rows,
        readAt = V.reading and V.reading.at or nil, partial = V.reading and V.reading.partial or nil }
end
