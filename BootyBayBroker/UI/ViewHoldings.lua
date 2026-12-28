-- UI/ViewHoldings.lua — the Ledger's Holdings and Bought views on Retail and WoW Forever, two panes
-- UI/ViewLedger.lua shows in the section's place while their chips stand chosen. Holdings lists
-- what Holdings.lua reads of every character of this side, with a search over it and the
-- Dashboard's pick of a character. Bought lists what LedgerHoldings.lua answers: the items this
-- character bought at auction and still holds, their cost and their gain. Neither names a price
-- reader.

local _, BBB = ...

BBB.UI = BBB.UI or {}
local UI = BBB.UI

-- Captured as a FUNCTION: UI files load before the locale table exists.
local label = BBB.LocaleLabel

-- Each view's own state and parts, one table a view: `H` Holdings, `B` Bought.
local H = {
    HEAD_HEIGHT = 22,
    LIST_MIN = 22 + 5 * 20,
    -- The search box takes what the pick leaves of the head row, within these.
    SEARCH_MIN = 120, SEARCH_MAX = 300,
    PICK_MIN = 150, PICK_MAX = 240,
    -- A name a flex column keeps room for.
    NAME_SAMPLE = "Netherweave Cloth",
    -- The most entries a Where cell is tried with, and the most a hover lists.
    ENTRIES = 5, PLACES = 12,
    -- Goods that move together are read once.
    DEBOUNCE = 1,
    qualities = {},
    -- The items whose data came once while a figure waited for it.
    told = {},
    -- Whether the next paint puts the rows in order: "top" also starts it at its top.
    turned = true,
}
local B = {
    TILES = { "invested", "worth", "realised" },
    TILE_PAD = 8,
    LIST_ROWS = 5, LIST_BODY = 96,
    NAME_SAMPLE = "Netherweave Cloth",
}
local T = {}

-- ── Words ───────────────────────────────────────────────────────────────────

function T.holdings() return label("UI_LEDGER_HOLDINGS", "Holdings") end
function T.bought() return label("UI_LEDGER_BOUGHT", "Bought") end
function T.everyone() return label("UI_DASH_SCOPE_ALL", "All characters") end
function T.sum(money) return BBB.FormatLabel("UI_HOLDINGS_SUM", "Worth %s", money) end
function T.each() return label("CRAFT_COL_UNIT", "Each") end
function T.oldest(age) return BBB.FormatLabel("UI_LEDGER_HOLD_OLDEST", "Oldest price: %s", age) end
function T.boundRule()
    return label("UI_DASH_VALUE_BOUND",
        "Bound items count at vendor price, or at their disenchant value where that is known and higher.")
end
function T.bound(count) return BBB.FormatLabel("UI_HOLDINGS_SOULBOUND", "%s soulbound", count) end
function T.anyVersion() return label("UI_HOLDINGS_ANY_VERSION", "The price is for any variant.") end
function T.emptyTitle() return label("UI_LEDGER_HOLD_EMPTY_TITLE", "No holdings yet") end
function T.emptyText()
    return label("UI_HOLDINGS_EMPTY", "Play a character once, and what it holds shows here.")
end

-- A place on a line that already names its character, and the playing one's own.
T.place = {
    bags = function() return label("LOGISTICS_PLACE_BAGS", "bags") end,
    bank = function() return label("LOGISTICS_PLACE_BANK", "bank") end,
    mail = function() return label("LOGISTICS_PLACE_MAIL", "mailbox") end,
    auctions = function() return label("LOGISTICS_PLACE_AUCTIONS", "auctions") end,
}
T.yours = {
    bags = function() return label("UI_HOLDINGS_YOUR_BAGS", "your bags") end,
    bank = function() return label("UI_HOLDINGS_YOUR_BANK", "your bank") end,
    mail = function() return label("UI_HOLDINGS_YOUR_MAILBOX", "your mailbox") end,
    auctions = function() return label("UI_HOLDINGS_YOUR_AUCTIONS", "your auctions") end,
}

-- What a figure is of that is no auction price.
T.basis = {
    vendor = function() return label("BAG_HOVER_VENDOR", "Vendor") end,
    disenchant = function() return label("BAG_HOVER_DISENCHANT", "Disenchant") end,
}

function T.average() return label("UI_LEDGER_COL_AVG_COST", "Avg cost") end
function T.invested() return label("UI_LEDGER_COL_INVESTED", "Invested") end
function T.now() return label("UI_LEDGER_COL_NOW", "Now") end
function T.worthNow() return label("UI_LEDGER_SUM_WORTH", "Worth now") end
function T.realised() return label("UI_LEDGER_SUM_REALISED", "Realised") end
function T.uncosted(n)
    return BBB.FormatLabel("UI_LEDGER_HOLD_UNCOSTED", "Held with no cost on record: %d", n)
end
-- What Invested and Worth now leave out: the rows with a cost and no price, or no gain shown.
function T.leftOut(model)
    local n = model.leftOut
    if model.leftOutGain then
        if n == 1 then
            return BBB.FormatLabel("UI_LEDGER_HOLD_NO_GAIN_ONE", "%d item with no gain shown is left out", n)
        end
        return BBB.FormatLabel("UI_LEDGER_HOLD_NO_GAIN", "%d items with no gain shown are left out", n)
    end
    if n == 1 then
        return BBB.FormatLabel("UI_LEDGER_HOLD_UNPRICED_ONE", "%d item with no price is left out", n)
    end
    return BBB.FormatLabel("UI_LEDGER_HOLD_UNPRICED", "%d items with no price are left out", n)
end
function T.unrecorded(n)
    return BBB.FormatLabel("UI_LEDGER_HOLD_UNRECORDED", "There is no record of where %d of these went.", n)
end
function T.versions() return label("UI_LEDGER_HOLD_VERSIONS", "Each version has its own price.") end
function T.earned()
    return label("UI_LEDGER_HOLD_EARNED", "What you earned by selling goods you bought at auction.")
end
function T.sales(n)
    if n == 1 then return BBB.FormatLabel("UI_LEDGER_SUB_SALES_ONE", "%d sale", n) end
    return BBB.FormatLabel("UI_LEDGER_SUB_SALES_MANY", "%d sales", n)
end
function T.boughtEmptyTitle() return label("UI_STATE_EMPTY_TITLE", "Nothing here yet") end
function T.boughtEmptyText()
    return label("UI_LEDGER_HOLD_EMPTY",
        "Items you bought at auction show here while they are in your bags or bank.")
end
function T.bank() return label("UI_LEDGER_HOLD_BANK", "Bank not counted yet: open it once.") end
function T.boughtMeta(rows)
    if rows == 1 then return BBB.FormatLabel("UI_LEDGER_META_ONE", "%s · %d row", T.bought(), rows) end
    return BBB.FormatLabel("UI_LEDGER_META_MANY", "%s · %d rows", T.bought(), rows)
end
function T.dash() return "—" end

-- ── Small helpers ───────────────────────────────────────────────────────────

local function callable(value) return type(value) == "function" end

local function call(object, method, ...)
    if type(object) ~= "table" or not callable(object[method]) then return false end
    local ok, result = pcall(object[method], object, ...)
    if not ok then return false end
    return true, result
end

local function space(token, fallback)
    local theme = UI.Theme
    if type(theme) ~= "table" or not callable(theme.space) then return fallback end
    local ok, value = pcall(theme.space, token)
    if ok and type(value) == "number" then return value end
    return fallback
end

local function rowHeight(token, fallback)
    local theme = UI.Theme
    if type(theme) ~= "table" or not callable(theme.row) then return fallback end
    local ok, value = pcall(theme.row, token)
    if ok and type(value) == "number" then return value end
    return fallback
end

-- One write a region, through one resolver it keeps, so a paint makes no closure.
local function writeText(region, text)
    if type(region) ~= "table" or not callable(region.SetResolver) then return false end
    region._holdText = text
    if region._holdFn == nil then
        local owner = region
        region._holdFn = function() return owner._holdText end
    end
    return (pcall(region.SetResolver, region, region._holdFn))
end

local function clear(region) return call(region, "SetUntrusted", nil) end

local function textWidth(region)
    if not callable(UI.TextWidth) then return 0 end
    local ok, value = pcall(UI.TextWidth, region, 0)
    if not ok or type(value) ~= "number" or value ~= value or value < 0 then return 0 end
    return value
end

local function textHeight(region, minimum)
    if not callable(UI.TextHeight) then return minimum or 0 end
    local ok, value = pcall(UI.TextHeight, region, minimum)
    if not ok or type(value) ~= "number" or value ~= value then return minimum or 0 end
    return value
end

local function widthOf(frame)
    local ok, width = call(frame, "GetWidth")
    width = ok and BBB.PlainValue(width) or nil
    if type(width) == "number" and width == width and width > 0 then return width end
    return nil
end

local function visible(frame)
    local ok, shown = call(frame, "IsVisible")
    return ok and BBB.PlainValue(shown) == true
end

local function grouped(count)
    local digits = ("%.0f"):format(count)
    return callable(BBB.GroupDigits) and BBB.GroupDigits(digits) or digits
end

-- A lone figure's coins, for a line of words or a hover.
local function money(copper)
    if type(copper) ~= "number" or not callable(BBB.FormatMoneyIcons) then return nil end
    local ok, text = pcall(BBB.FormatMoneyIcons, BBB, copper)
    if not ok or type(text) ~= "string" then return nil end
    return callable(UI.CompactMoney) and UI.CompactMoney(text, nil, true) or text
end

-- How long ago `at` was, in one unit ("3 d ago"), or nil.
local function ago(at)
    local ok, now = pcall(BBB.ServerNow, BBB)
    if not ok or type(now) ~= "number" or type(at) ~= "number" or at > now then return nil end
    return BBB.AgeAgoText(now - at, { units = 1 })
end

local function joined(parts) return table.concat(parts, BBB.JoinSeparator()) end

local function dropped(list, key)
    local ok, shown = call(list, "ColumnShown", key)
    return ok and shown == false
end

local function widgetsReady()
    return callable(UI.Frame) and callable(UI.Stack) and callable(UI.List) and callable(UI.RowCache)
        and callable(UI.Panel) and callable(UI.Label) and callable(UI.MoneyText)
        and callable(UI.TextBlock) and callable(UI.Dropdown)
end

-- ── Holdings: the list ──────────────────────────────────────────────────────

-- Each drops first in a narrow window, then Where; the row's hover says both whatever it drops. Of
-- the room to spare Where takes two parts to a name's one, since it is the longer: four on Retail,
-- whose wider coins leave less of it.
H.COLUMNS = {
    { key = "item", titleId = "ITEM", cell = "item", flex = 1, priority = 1,
        sample = function() return H.most and H.most.version or H.NAME_SAMPLE end, maxWidth = 300 },
    { key = "held", titleKey = "UI_LEDGER_COL_HELD", titleFallback = "Held", cell = "num",
        justify = "RIGHT", sample = function() return grouped(H.most and H.most.held or 0) end, priority = 1 },
    { key = "where", titleKey = "UI_HOLDINGS_COL_WHERE", titleFallback = "Where", cell = "text",
        flex = BBB.Warband and 4 or 2,
        sample = function(measure) return H.longestHolder(measure) end, priority = 2 },
    { key = "each", titleKey = "CRAFT_COL_UNIT", titleFallback = "Each", cell = "money",
        figures = function() return H.most and H.most.each end,
        coinRoom = BBB.Warband and UI.LIST_FIGURES_COIN_ROOM or 1, priority = 3 },
    { key = "worth", titleKey = "UI_HOLDINGS_COL_WORTH", titleFallback = "Worth", cell = "money",
        figures = function() return H.most and H.most.worth end,
        coinRoom = BBB.Warband and UI.LIST_FIGURES_COIN_ROOM or 1, priority = 1 },
}

-- An item's quality, asked of the client as its row is drawn where the item is not loaded yet: goods
-- on another character are named by what the addon saved, which has none.
function H.quality(itemId)
    local held = H.qualities[itemId]
    if held ~= nil then return held end
    local items = rawget(_G, "C_Item")
    local read = type(items) == "table" and items.GetItemQualityByID or nil
    if not callable(read) then return nil end
    local ok, quality = pcall(read, itemId)
    quality = ok and BBB.PlainValue(quality) or nil
    if type(quality) ~= "number" then
        UI.ItemName(itemId, H.dressed)
        return nil
    end
    H.qualities[itemId] = quality
    return quality
end

function H.dressed() call(H.pane.list, "Invalidate") end

-- A search that leaves no row: the kit's own words, but for names still on their way.
H.NO_MATCH = { titleResolver = UI.ListNoMatchTitle, nextResolver = UI.ListNoMatchNext,
    becauseResolver = function() return BBB.Holdings.lateText(H.list) or UI.ListNoMatchText() end,
    action = { captionResolver = UI.ListClearSearchCaption,
        onClick = function() call(H.pane.list, "ClearSearch") end } }

-- Who a holder is on a line of the whole list; the place alone while one character is picked.
function H.holderName(held)
    if held.who.current and H.list.scope == nil then return T.yours[held.place]() end
    if H.list.scope ~= nil then return T.place[held.place]() end
    return BBB.SafeEcho(held.who.called or held.who.name, 64)
end

-- The least a Where cell says of several holders: who has the most, and that there are more.
function H.andMore(name) return name .. " …" end

-- The longest of those a cell may come down to, which the column always holds.
function H.longestHolder(measure)
    local list, longest, most = H.list, "", 0
    local function try(name)
        local text = H.andMore(name)
        local width = measure(text)
        if width > most then longest, most = text, width end
    end
    for _, said in pairs(list ~= nil and list.scope ~= nil and T.place or T.yours) do try(said()) end
    for _, who in ipairs(list ~= nil and list.scope == nil and list.people or {}) do
        if not who.current then try(H.holderName({ who = who })) end
    end
    return longest
end

-- The Where cell: a lone holder by name, its count being Held's. Of several, whole entries, the most
-- first, while the column holds them, and how many the rest hold together; where it holds not even
-- that, who has the most. The hover names every one.
function H.whereText(row)
    local ok, room = call(H.pane.list, "ColumnWidth", "where")
    room = ok and tonumber(room) or nil
    if row.where ~= nil and row.whereRoom == room and row.whereFace == H.face then return row.where end
    local holders, forms, rest = BBB.Holdings.holders(H.list, row), {}, 0
    for i = #holders, 1, -1 do
        if i <= H.ENTRIES then
            local said = {}
            for n = 1, i do said[n] = H.holderName(holders[n]) .. " " .. grouped(holders[n].count) end
            if rest > 0 then said[i + 1] = "+" .. grouped(rest) end
            forms[#forms + 1] = joined(said)
        end
        rest = rest + holders[i].count
    end
    local first = holders[1] ~= nil and H.holderName(holders[1]) or ""
    if #holders > 1 then forms[#forms + 1] = H.andMore(first) else forms = { first } end
    local text = forms[#forms]
    for _, form in ipairs(forms) do
        writeText(H.pane.probe, form)
        if room == nil or textWidth(H.pane.probe) + 2 <= room then
            text = form
            break
        end
    end
    row.where, row.whereRoom, row.whereFace = text, room, H.face
    return text
end

-- What Where sorts by: whoever holds the most, and for one of them the row's own order.
function H.whereFirst(row)
    row.first = row.first or UI.FoldText(H.holderName(row.top))
    return row.first
end

function H.makeProvider()
    local provider = { columns = H.COLUMNS, cache = UI.RowCache(H.COLUMNS), rows = {}, index = {},
        firstSort = { held = "desc", each = "desc", worth = "desc" } }

    function provider:count() return #self.index end
    function provider:idFor(i) return self.index[i] end
    function provider:isLoading() return H.job ~= nil and H.list == nil end

    -- `rows` as the list has them on screen, those it does not show after them.
    function provider:AsTheyStand(rows)
        local place, stood, new, out = {}, {}, {}, {}
        for at, i in ipairs(self.index) do place[self.rows[i].item] = at end
        for _, row in ipairs(rows) do
            local at = place[row.item]
            if at ~= nil then stood[at] = row else new[#new + 1] = row end
        end
        for at = 1, #self.index do out[#out + 1] = stood[at] end
        for _, row in ipairs(new) do out[#out + 1] = row end
        return out
    end

    function provider:Fill(rows)
        self.rows, self.index = rows, {}
        self.cache:InvalidateAll()
        local most = { held = 0 }
        for i, row in ipairs(rows) do
            self.index[i] = i
            self.cache:Set(i, "item", BBB.Holdings.nameOf(row))
            if row.item.retailKey and row.name then
                local size = BBB.LettersWide(row.name)
                if size > (most.length or BBB.LettersWide(H.NAME_SAMPLE)) then
                    most.length, most.version = size, row.name
                end
            end
            for _, key in ipairs({ "held", "each", "worth" }) do
                if row[key] ~= nil and row[key] > (most[key] or 0) then most[key] = row[key] end
            end
        end
        H.most = most
    end

    function provider:bind(row, i)
        local id, cells = self.index[i], row.cells
        local record = id ~= nil and self.rows[id] or nil
        if cells == nil or record == nil then return end
        if cells.item ~= nil then
            cells.item:BindItem(record.itemId, record.name, H.quality(record.itemId), record.link,
                record.item.tail)
        end
        if cells.held ~= nil then cells.held:BindCount(record.held) end
        if cells.where ~= nil then cells.where:SetUntrusted(H.whereText(record), 255) end
        if cells.each ~= nil then cells.each:BindCopper(record.each) end
        if cells.worth ~= nil then cells.worth:BindCopper(record.worth) end
    end

    function provider:sort(key, dir)
        if H.painting == "standing" then return true end
        local rows = self.rows
        return self.cache:SortIndex(self.index, key, dir ~= "desc", key ~= "item" and function(i)
            if key == "where" then return H.whereFirst(rows[i]) end
            return rows[i][key]
        end or nil)
    end

    -- By the chat's own rule (Holdings.lua `finds`), so the two never disagree. A word typed lists its
    -- rows by worth again.
    function provider:setFilter(text)
        if not H.painting and H.list ~= nil and self.rows ~= H.list.rows then self:Fill(H.list.rows) end
        local wanted = type(text) == "string" and text ~= "" and UI.SearchFold(text) or nil
        local function matching(maybe)
            return self.cache:FilterIndex(self.index, #self.rows, "item", text, wanted and function(i)
                return BBB.Holdings.finds(self.rows[i], wanted, maybe) and text or ""
            end)
        end
        local done = matching(false)
        if wanted ~= nil and #self.index == 0 then done = matching(true) end
        if not H.painting then H.paintSum() end
        return done
    end

    function provider:RowAtOrdinal(ordinal) return self.rows[tonumber(ordinal) or 0] end

    -- Under the item's own tooltip: every place it lies in with how old that reading is, then what
    -- one counts at with that price's source and age.
    function provider:hoverLines(id, _, write)
        local record = self.rows[id]
        if record == nil then return end
        H.hoverPlaces(record, write)
        H.hoverPrice(record, write)
    end

    return provider
end

function H.hoverPlaces(row, write)
    local rest = 0
    for i, held in ipairs(BBB.Holdings.holders(H.list, row, true)) do
        if i <= H.PLACES then
            local said = { H.holderName(held) }
            if H.list.scope == nil and not held.who.current then said[2] = T.place[held.place]() end
            -- The playing one's bags are read as they lie.
            if not (held.who.current and held.place == "bags") then said[#said + 1] = ago(held.at) end
            write:Pair(joined(said), grouped(held.count))
        else
            rest = rest + held.count
        end
    end
    if rest > 0 then write:Pair("…", "+" .. grouped(rest)) end
end

function H.hoverPrice(row, write)
    local lead = row.lead
    if lead.unit ~= nil then
        write:Pair(T.each(), money(lead.unit))
        if T.basis[lead.basis] then write:Text(T.basis[lead.basis]()) end
        write:Age(BBB.Holdings.ageOf(lead))
        if lead.anyVersion and callable(BBB.ItemVersionKind)
            and BBB:ItemVersionKind(row.itemId) == "versions" then
            write:Text(T.anyVersion())
        end
    end
    if row.bound > 0 then
        local figure = row.bound < row.held and money(row.boundWorth) or nil
        if figure ~= nil then
            write:Pair(T.bound(grouped(row.bound)), figure)
        else
            write:Text(T.bound(grouped(row.bound)))
        end
    end
end

-- ── Holdings: the sum at the title line's end ───────────────────────────────

-- What the rows listed are worth together, a search's rows alone while one stands, and the copies at
-- the oldest price behind it.
function H.sum()
    local provider = H.pane and H.pane.provider or nil
    if provider == nil or H.list == nil or H.list.worth == nil then return nil end
    if #provider.index == #provider.rows then return H.list.worth, H.list.oldest end
    local sum, oldest = nil, nil
    for _, i in ipairs(provider.index) do
        local row = provider.rows[i]
        if row.worth ~= nil then sum = (sum or 0) + row.worth end
        oldest = BBB.Holdings.older(oldest, row.oldest)
    end
    return sum, oldest
end

function H.sumText()
    local sum = H.sum()
    local figure = sum ~= nil and money(sum) or nil
    return figure and T.sum(figure) or nil
end

-- The sum's hover: the age of the oldest price behind it, and how a bound item counts.
function H.sumTip()
    local lines, _, oldest = {}, H.sum()
    local age = oldest ~= nil and BBB.Holdings.ageOf(oldest) or nil
    if age ~= nil then lines[1] = T.oldest(age) end
    if callable(BBB.HeldCopyRule) and BBB:HeldCopyRule() then lines[#lines + 1] = T.boundRule() end
    return table.concat(lines, "\n")
end

function H.paintSum()
    if not visible(H.pane) then return end
    H.kit.paintMeta()
    call(H.pane.sumHover, H.sum() ~= nil and "Show" or "Hide")
end

-- ── Holdings: reading ───────────────────────────────────────────────────────

-- One read at a time: what moves while one runs is read after it, and only another pick stops it.
function H.read()
    if H.job ~= nil then
        if H.job.options.scope == H.scope then
            H.again = true
            return
        end
        H.job.stopped = true
        H.reprice = H.reprice or H.job.options.reprice
        H.job = nil
    end
    local options = { scope = H.scope, prices = true, mine = true, reprice = H.reprice, model = H.model,
        list = H.list, arrived = H.arrived }
    H.reprice, H.again = nil, nil
    options.done = function(list, fresh)
        options.finished = true
        H.job = nil
        H.landed(list, fresh)
    end
    local job = BBB.Holdings.read(options)
    H.model = job.model
    if options.finished then return end
    H.job = job
    if H.list == nil then call(H.pane.list, "SetProvider", H.pane.provider) end
end

function H.landed(list, fresh)
    -- What was read last of this pick stands while nothing can be.
    if list == nil and H.list ~= nil and H.list.scope == H.scope then list = H.list end
    -- A character the player forgot takes its pick with it.
    if list ~= nil and H.scope ~= nil then
        local here = false
        for _, who in ipairs(list.people) do here = here or who.key == H.scope end
        if not here then
            H.scope, H.turned = nil, "top"
            return H.read()
        end
    end
    if fresh or H.turned or list == nil or list ~= H.list then
        H.list = list
        H.paint()
    end
    if list ~= nil and list.worth ~= nil then
        UI.ArmPriceRetraction(H.pane.list, H.repriced, true)
    else
        UI.StandDownPriceRetraction(H.pane.list)
    end
    H.await(list and list.model.pending or nil)
    if H.again then H.read() end
end

-- The list's state where nothing could be read, which is not an account that holds nothing.
function H.unreadState()
    local model = UI.StateModel("error", "ledger")
    local why = BBB.Holdings.whyUnread()
    if why ~= nil then model.becauseResolver = function() return why end end
    return model
end

-- Wait only for missing item figures and regional stack sizes.
function H.await(pending)
    if (H.pending ~= nil) ~= (pending ~= nil) then
        call(H.pane, pending and "RegisterEvent" or "UnregisterEvent", "GET_ITEM_INFO_RECEIVED")
    end
    H.pending = pending
end

-- The rows are put in order as the view opens, as a pick is made and by a head or a word of the
-- player's. Between those each keeps its place, whatever its figures do.
function H.paint()
    local pane, list = H.pane, H.list
    if H.held == nil or H.held.scope ~= H.scope then H.held = { scope = H.scope } end
    for _, column in ipairs(H.COLUMNS) do column.hold = H.held end
    local rows, turned = list and list.rows or {}, H.turned
    H.painting = turned and "anew" or "standing"
    pane.provider:Fill(turned and rows or pane.provider:AsTheyStand(rows))
    call(pane.list, "SetState", list == nil and "error" or nil, list == nil and H.unreadState() or nil)
    call(pane.list, "SetProvider", pane.provider)
    if turned == "top" then call(pane.list, "ScrollTo", 1) end
    H.painting = nil
    if list ~= nil then H.turned = nil end
    H.paintPick()
    local unread = BBB.Holdings.unreadText(list)
    if unread ~= nil then writeText(pane.note, unread) else clear(pane.note) end
    pane:Layout()
    H.paintSum()
end

function H.repriced()
    H.reprice = true
    H.soon()
end

-- Something moved: read once it settles, and while out of sight not before the next showing.
function H.soon()
    if H.pane == nil or H.armed or not visible(H.pane) then return end
    H.armed = true
    if not BBB.ClientAfter(H.DEBOUNCE, function()
        H.armed = nil
        if visible(H.pane) then H.read() end
    end) then
        H.armed = nil
        H.read()
    end
end

function H.arrived() H.soon() end

-- ── Holdings: the pane ──────────────────────────────────────────────────────

function H.paintPick()
    local pick, items, said = H.pane.pick, { { id = "all", text = T.everyone } }, {}
    for _, who in ipairs(H.list and H.list.people or {}) do
        items[#items + 1] = { id = who.key, untrusted = who.name }
        said[#said + 1] = who.key .. "=" .. tostring(who.name)
    end
    local mark = table.concat(said, ";")
    if pick._holdMark ~= mark then
        pick._holdMark = mark
        pick:SetItems(items, H.scope or "all")
    elseif pick:Selected() ~= (H.scope or "all") then
        pick:Select(H.scope or "all", true)
    end
end

function H.pick(id)
    local scope = id ~= "all" and id or nil
    if scope == H.scope then return end
    H.scope, H.turned = scope, "top"
    H.read()
end

-- The field holds "All characters" whole, in any language and text size.
function H.pickWidth()
    writeText(H.pane.probe, T.everyone())
    local need = math.ceil(textWidth(H.pane.probe)) + 2 * space("md", 8) + 20
    return math.max(H.PICK_MIN, math.min(H.PICK_MAX, need))
end

--- Build the Holdings pane into the Ledger section's `container`, hidden; `kit` is
--- UI/ViewLedger.lua's (`view.kit`). `pane:Refresh()` reads what moved and paints it;
--- `pane:Clear()` empties every figure and lets the reading go; `pane:MetaText()` is the header's
--- meta while the pane shows. The search box's words and the pick stand for the session. Nil where
--- the kit of widgets cannot build it.
function BBB.HoldingsBuildPane(container, kit)
    if type(container) ~= "table" or not widgetsReady() then return nil end
    local pane = UI.Frame(container, {})
    if pane == nil then return nil end
    H.pane, H.kit = pane, kit
    local stack = UI.Stack(pane, { gap = "sm", point = { { "TOPLEFT", pane, "TOPLEFT", 0, 0 },
        { "BOTTOMRIGHT", pane, "BOTTOMRIGHT", 0, 0 } } })
    if stack == nil then return nil end
    pane.stack = stack

    pane.probe = UI.Label(pane, { font = "body", width = 1, point = { "TOPLEFT", pane, "TOPLEFT", 0, 0 } })
    call(pane.probe, "Hide")

    local head = UI.Frame(stack, { height = H.HEAD_HEIGHT, point = { "TOPLEFT", stack, "TOPLEFT", 0, 0 } })
    pane.head = head
    stack:Add(head, { height = H.HEAD_HEIGHT })
    pane.provider = H.makeProvider()
    pane.list = UI.List(stack, { height = H.LIST_MIN, stateFill = true, noMatchState = H.NO_MATCH,
        selectionMode = "none", itemHover = "bare", search = true, searchParent = head,
        searchWidth = H.SEARCH_MIN, searchPoint = { "LEFT", head, "LEFT", 0, 0 },
        emptyState = { titleResolver = T.emptyTitle, becauseResolver = T.emptyText },
        -- The reading's own order: the head is marked, nothing sorts.
        sort = { key = "worth", dir = "desc", markOnly = true } })
    if pane.list == nil then return nil end
    pane.pick = UI.Dropdown(head, { dynamic = true, width = H.PICK_MIN, height = H.HEAD_HEIGHT,
        point = { "RIGHT", head, "RIGHT", 0, 0 }, onSelect = H.pick })
    stack:Add(pane.list, { fill = true, min = H.LIST_MIN })
    pane.note = UI.TextBlock(stack, { font = "small", color = "text.mid", maxLines = 2,
        point = { "TOPLEFT", stack, "TOPLEFT", 0, 0 } })
    stack:Add(pane.note, { measure = true })

    -- The sum stands in the section's header; a text region takes no pointer of its own.
    local header = container.header
    if type(header) == "table" and header.meta ~= nil then
        pane.sumHover = UI.Frame(header, { point = { { "TOPLEFT", header.meta, "TOPLEFT", 0, 0 },
            { "BOTTOMRIGHT", header.meta, "BOTTOMRIGHT", 0, 0 } } })
        call(pane.sumHover, "EnableMouse", true)
        UI.AttachTooltip(pane.sumHover, { captionFn = H.sumText, bodyFn = H.sumTip })
        call(pane.sumHover, "Hide")
    end

    function pane:Refresh() H.read() end

    function pane:Clear()
        if H.job ~= nil then H.job.stopped = true end
        H.job, H.list, H.model, H.again, H.owed = nil, nil, nil, nil, nil
        H.turned = true
        H.await(nil)
        UI.StandDownPriceRetraction(self.list)
        self.provider:Fill({})
        call(self.list, "Refresh")
        clear(self.note)
        call(self.sumHover, "Hide")
    end

    function pane:Layout()
        local width = widthOf(self)
        if width ~= nil then
            local pick = H.pickWidth()
            call(self.pick, "SetWidth", pick)
            local room = width - pick - space("md", 8)
            call(self.list.search, "SetWidth", math.max(H.SEARCH_MIN, math.min(H.SEARCH_MAX, room)))
        end
        call(self.stack, "Reflow")
    end

    function pane:MetaText() return H.sumText() end

    call(pane, "SetScript", "OnSizeChanged", function() pane:Layout() end)
    -- A read cut short by the window closing goes on where it stood as the window opens.
    call(pane, "SetScript", "OnHide", function()
        H.turned = H.turned or true
        if H.job == nil then return end
        H.job.stopped = true
        H.reprice = H.reprice or H.job.options.reprice
        H.job, H.owed = nil, true
    end)
    call(pane, "SetScript", "OnShow", function()
        if H.owed or H.list ~= nil then
            H.owed = nil
            H.read()
        end
    end)
    -- One read an item: a refusal, and data that prices nothing, would have each read ask again.
    call(pane, "SetScript", "OnEvent", function(_, _, itemId, success)
        local id = BBB.PlainValue(itemId)
        if H.pending == nil or id == nil or not H.pending[id] or H.told[id] then return end
        if BBB.PlainValue(success) ~= true then return end
        H.told[id] = true
        H.soon()
    end)
    -- The registry holds a listener weakly.
    pane.themed = { OnThemeChanged = function(_, kind)
        if kind ~= nil and kind ~= "scale" then return end
        -- The widths held are the last text size's, and so are the list's own until it has heard of it.
        call(pane.list, "OnThemeChanged", "scale")
        H.face, H.held = (H.face or 0) + 1, nil
        if H.list ~= nil and visible(pane) then H.paint() else pane:Layout() end
    end }
    if callable(UI.OnThemeChange) then pcall(UI.OnThemeChange, pane.themed) end
    if callable(BBB.RegisterPriceSourcesListener) then BBB:RegisterPriceSourcesListener(H.repriced) end
    if callable(BBB.RegisterScanSnapshotListener) then BBB:RegisterScanSnapshotListener(H.repriced) end
    H.paintPick()
    call(pane, "Hide")
    return pane
end

-- The Dashboard's notice of goods that moved is this list's too: every reader of a bag, a bank, a
-- mailbox or an auction list gives it once its reading stands.
do
    local previous = BBB.NotifyDashboardItems
    BBB.NotifyDashboardItems = function(...)
        H.soon()
        return callable(previous) and previous(...)
    end
end

--- Open the Ledger on Holdings over the character stored under `scope`, nil for every one, with
--- nothing searched: the Dashboard's Item value on the same pick is its sum. The caller selects the
--- section. Answers whether the view is offered.
function BBB:OpenHoldings(scope)
    if not UI.Holdings.offered("holdings") then return false end
    H.scope, H.turned = scope, "top"
    if H.pane ~= nil then call(H.pane.list, "ClearSearch") end
    return callable(self.SetLedgerHoldings) and self:SetLedgerHoldings("holdings")
end

-- ── Bought: the list ────────────────────────────────────────────────────────

-- A narrow window drops Invested (Held times Avg cost), then Avg cost, then Now, each said on the
-- row's hover.
B.COLUMNS = {
    { key = "item", titleId = "ITEM", cell = "item", flex = true, sample = B.NAME_SAMPLE, priority = 1 },
    { key = "held", titleKey = "UI_LEDGER_COL_HELD", titleFallback = "Held", cell = "num",
        justify = "RIGHT", sample = "00000", priority = 1 },
    { key = "average", titleKey = "UI_LEDGER_COL_AVG_COST", titleFallback = "Avg cost", cell = "money",
        priority = 3 },
    { key = "invested", titleKey = "UI_LEDGER_COL_INVESTED", titleFallback = "Invested", cell = "money",
        priority = 4 },
    { key = "now", titleKey = "UI_LEDGER_COL_NOW", titleFallback = "Now", cell = "money", priority = 2 },
    { key = "gain", titleKey = "UI_LEDGER_COL_GAIN", titleFallback = "Gain", cell = "money", priority = 1 },
}

-- A row's figure for a money column, or nil where the row has none.
function B.figure(record, key)
    if key == "now" then return record.now and record.now.copper or nil end
    return record[key]
end

-- LedgerHoldings.lua's rows in its order (what they cost, most first), each money cell the model's
-- figure or the dash where it has none, never a zero.
function B.makeProvider()
    local provider = { columns = B.COLUMNS, cache = UI.RowCache(B.COLUMNS), rows = {}, index = {} }

    function provider:count() return #self.index end
    function provider:idFor(i) return self.index[i] end

    function provider:Fill(rows)
        self.rows, self.index = rows, {}
        self.cache:InvalidateAll()
        for i, row in ipairs(rows) do
            self.cache:Set(i, "item", row.itemText)
            self.cache:Set(i, "held", tostring(row.held))
            self.index[i] = i
        end
    end

    function provider:bind(row, i)
        local id, cells = self.index[i], row.cells
        local record = id ~= nil and self.rows[id] or nil
        if cells == nil or record == nil then return end
        if cells.item ~= nil then B.kit.bindItem(cells.item, record, self.cache:Get(id, "item")) end
        if cells.held ~= nil then cells.held:SetNumber(self.cache:Get(id, "held")) end
        for _, key in ipairs({ "average", "invested", "now" }) do
            if cells[key] ~= nil then cells[key]:BindCopper(B.figure(record, key)) end
        end
        if cells.gain ~= nil then
            if record.gain ~= nil then
                B.writeMoney(cells.gain, record.gain, nil, true)
            else
                writeText(cells.gain, T.dash())
            end
            cells.gain:SetInk(record.gain ~= nil and "text.hi" or "text.low")
        end
    end

    -- Held and the money columns on their numbers; a row with no figure sorts last.
    function provider:sort(key, dir)
        local rows = self.rows
        return self.cache:SortIndex(self.index, key, dir ~= "desc", key ~= "item" and function(i)
            return B.figure(rows[i], key)
        end or nil)
    end

    function provider:RowAtOrdinal(ordinal) return self.rows[tonumber(ordinal) or 0] end

    -- Under the item's own tooltip: what one brings now with its source and age, a column the
    -- width dropped, the units held with no cost on record and what those sold of the bought ones earned.
    function provider:hoverLines(id, _, write)
        local record = self.rows[id]
        if record == nil then return end
        local list = B.pane.list
        local function pair(words, copper, signed)
            local text = B.kit.moneyString(copper)
            if text == nil then return false end
            if signed and copper ~= 0 then text = B.kit.signPrefix(copper) .. text end
            return write:Pair(words, text)
        end
        if dropped(list, "average") then pair(T.average(), record.average) end
        if dropped(list, "invested") then pair(T.invested(), record.invested) end
        if record.now ~= nil then
            if pair(T.now(), record.now.copper) then
                if T.basis[record.now.basis] then write:Text(T.basis[record.now.basis]()) end
                write:Age(record.now.age)
            end
        elseif record.why == "versions" then
            write:Text(T.versions())
        end
        if (record.uncosted or 0) > 0 then write:Text(T.uncosted(record.uncosted)) end
        if (record.unrecorded or 0) > 0 then write:Text(T.unrecorded(record.unrecorded)) end
        if (record.realised or 0) ~= 0 then pair(T.realised(), record.realised, true) end
    end

    return provider
end

-- ── Bought: the strip ───────────────────────────────────────────────────────

B.CAPTION = { invested = T.invested, worth = T.worthNow, realised = T.realised }

-- One pane, one money form: the strip's figures and the signed Gain spell money as the list does.
function B.tight()
    local ok, tight = call(B.pane.list, "MoneyTight")
    return ok and tight == true
end

function B.writeMoney(region, copper, size, signed)
    local text = B.kit.moneyString(copper, size, B.tight())
    if text == nil then return call(region, "SetCopper", copper) end
    if signed and copper ~= 0 then text = B.kit.signPrefix(copper) .. text end
    return writeText(region, text)
end

function B.buildTile(card, key, index)
    local tile = UI.Panel(card, { width = 160, height = 64, point = { "TOPLEFT", card, "TOPLEFT", 0, 0 } })
    if tile == nil then return end
    local at = { "TOPLEFT", tile, "TOPLEFT", B.TILE_PAD, -B.TILE_PAD }
    tile.name = UI.Label(tile, { font = "small", color = "text.head", wrap = true, maxLines = 2, width = 120,
        point = at })
    call(tile.name, "SetResolver", B.CAPTION[key])
    tile.value = UI.MoneyText(tile, { mode = "table", font = "numLarge", width = 120, justify = "LEFT",
        point = at })
    tile.sub = UI.Label(tile, { font = "small", color = "text.low", wrap = true, maxLines = 3, width = 120,
        point = at })
    call(tile.sub, "SetSpacing", space("xs", 2))
    call(tile, "EnableMouse", true)
    UI.AttachTooltip(tile, { captionFn = B.CAPTION[key], bodyFn = function() return B.tileTip(key) end })
    card["tile" .. index], card.tiles[index] = tile, tile
end

-- A tile's hover: which sales Realised counts, and what Invested leaves out where its face does not say it.
function B.tileTip(key)
    local model = B.pane.model
    if model == nil then return nil end
    if key == "invested" and model.leftOut > 0 and model.uncosted > 0 then return T.uncosted(model.uncosted) end
    if key == "realised" then return T.earned() end
    return nil
end

function B.dress(card, face)
    if card._face == face then return end
    card._face = face
    local theme = UI.Theme
    if type(theme) ~= "table" or not callable(theme.applyFont) then return end
    for _, tile in ipairs(card.tiles) do pcall(theme.applyFont, tile.value, face) end
end

function B.widest(card)
    local most = 0
    for _, tile in ipairs(card.tiles) do most = math.max(most, math.ceil(textWidth(tile.value))) end
    return most
end

-- Three across at the large number face, else at the table's own where only that fits, else two:
-- never a figure cut.
function B.layoutCard(card, width)
    if type(width) ~= "number" or width <= 0 then return end
    local gap, pad, across = space("md", 8), B.TILE_PAD, #card.tiles
    local inner = math.floor((width - (across - 1) * gap) / across) - 2 * pad
    B.dress(card, "numLarge")
    if B.widest(card) > inner then
        B.dress(card, "num")
        if B.widest(card) > inner then
            B.dress(card, "numLarge")
            across = 2
        end
    end
    local tileW = math.floor((width - (across - 1) * gap) / across)
    inner = tileW - 2 * pad
    local captionH, tileH = 0, 0
    for _, tile in ipairs(card.tiles) do
        call(tile.name, "SetWidth", inner)
        call(tile.value, "SetWidth", inner + pad / 2)
        call(tile.sub, "SetWidth", inner)
        captionH = math.max(captionH, textHeight(tile.name, 14))
    end
    for _, tile in ipairs(card.tiles) do
        local y = pad + captionH + space("xs", 2)
        call(tile.value, "ClearAllPoints")
        call(tile.value, "SetPoint", "TOPLEFT", tile, "TOPLEFT", pad, -y)
        y = y + textHeight(tile.value, (B.kit.faceSize(card._face) or 18) + 2) + space("xs", 2)
        call(tile.sub, "ClearAllPoints")
        call(tile.sub, "SetPoint", "TOPLEFT", tile, "TOPLEFT", pad, -y)
        tileH = math.max(tileH, y + textHeight(tile.sub, 0) + pad)
    end
    for i, tile in ipairs(card.tiles) do
        local column, line = (i - 1) % across, math.floor((i - 1) / across)
        call(tile, "SetSize", column == across - 1 and width - column * (tileW + gap) or tileW, tileH)
        call(tile, "ClearAllPoints")
        call(tile, "SetPoint", "TOPLEFT", card, "TOPLEFT", column * (tileW + gap), -line * (tileH + gap))
    end
    local lines = math.ceil(#card.tiles / across)
    card._height = lines * tileH + (lines - 1) * gap
end

function B.buildCard(host)
    local card = UI.Frame(host, { point = { "TOPLEFT", host, "TOPLEFT", 0, 0 } })
    if card == nil then return nil end
    card.tiles, card._height = {}, 0
    for i, key in ipairs(B.TILES) do B.buildTile(card, key, i) end
    function card:ContentHeight() return self._height end
    -- The stack tells a block its width before it measures it.
    function card:SetTextWidth(width) B.layoutCard(self, width) end
    return card
end

-- What the held units on record cost, what they bring now and what those sold earned.
-- Invested and Worth now total the same rows, those that show a gain; each is the dash where it has
-- nothing to total.
function B.paintCard()
    local card, model = B.pane.card, B.pane.model
    local size = B.kit.faceSize("numLarge")
    if callable(UI.CoinSize) then size = UI.CoinSize(size) end
    for i, key in ipairs(B.TILES) do
        local tile, copper, sub = card.tiles[i], nil, nil
        if model ~= nil and key == "invested" then
            if model.counted > 0 then copper = model.invested end
            if model.leftOut > 0 then
                sub = T.leftOut(model)
            elseif model.uncosted > 0 then
                sub = T.uncosted(model.uncosted)
            end
        elseif model ~= nil and key == "worth" then
            if model.counted > 0 then copper = model.worth end
            if model.oldest ~= nil then sub = T.oldest(model.oldest) end
        elseif model ~= nil and model.sales > 0 then
            copper, sub = model.realised, T.sales(model.sales)
        end
        if copper == nil then
            call(tile.value, "SetResolver", T.dash)
        else
            B.writeMoney(tile.value, copper, size, key == "realised")
        end
        if sub ~= nil then call(tile.sub, "SetUntrusted", sub) else clear(tile.sub) end
    end
    card._tight = B.tight()
end

-- ── Bought: the pane ────────────────────────────────────────────────────────

-- The list's floor: its head and five rows, or the rows it holds where it holds fewer, and never
-- less than its own empty view needs.
function B.listFloor()
    local row, rows = rowHeight(nil, 20), #B.pane.provider.rows
    local body = math.max(row * B.LIST_ROWS, B.LIST_BODY)
    if rows > 0 and rows < B.LIST_ROWS then body = row * rows end
    return rowHeight("header", 22) + body
end

--- Build the Bought pane into the Ledger section's `container`, hidden; `kit` is
--- UI/ViewLedger.lua's (`view.kit`). `pane:Refresh()` reads the model again and paints it;
--- `pane:Clear()` empties every figure; `pane:MetaText()` is the header's meta while the pane
--- shows. Nil where the kit of widgets cannot build it.
function BBB.BoughtBuildPane(container, kit)
    if type(container) ~= "table" or not widgetsReady() then return nil end
    local pane = UI.Frame(container, {})
    if pane == nil then return nil end
    B.pane, B.kit = pane, kit
    local stack
    stack = UI.Stack(pane, { gap = "sm", scroll = true, scrollBand = "auto", gapsYield = true,
        onBandChanged = function()
            if not pane._laying then pane:Layout() end
        end,
        point = { { "TOPLEFT", pane, "TOPLEFT", 0, 0 }, { "BOTTOMRIGHT", pane, "BOTTOMRIGHT", 0, 0 } } })
    if stack == nil then return nil end
    call(stack.scrollFrame, "SetClipsChildren", true)
    pane.stack = stack
    local host = stack:Host()
    -- Over it all the full ledger's warning, with the press that makes room, as over the trade list.
    pane.banner = kit.buildBanner(host)
    if pane.banner ~= nil then
        function pane.banner:SetTextWidth(width) kit.layoutBanner(width) end
        stack:Add(pane.banner, { measure = true, gap = 0 })
    end
    pane.card = B.buildCard(host)
    stack:Add(pane.card, { measure = true, gap = "md" })
    pane.provider = B.makeProvider()
    pane.list = UI.List(host, { height = B.listFloor(), stateFill = true,
        emptyState = { titleResolver = T.boughtEmptyTitle, becauseResolver = T.boughtEmptyText } })
    if pane.list == nil then return nil end
    pane.listSpec = { fill = true, min = B.listFloor(), gap = "md" }
    stack:Add(pane.list, pane.listSpec)
    -- Held counts stand on the last bank reading: before any, the bank counts nothing.
    pane.hint = UI.TextBlock(host, { font = "small", color = "text.mid", maxLines = 2,
        point = { "TOPLEFT", host, "TOPLEFT", 0, 0 } })
    stack:Add(pane.hint, { measure = true })
    pane.footer = kit.buildFooter(host)
    function pane.footer:SetTextWidth(width) kit.layoutLines(self, width) end
    stack:Add(pane.footer, { measure = true, gap = "md" })

    function pane:Refresh()
        local ok, model = pcall(BBB.LedgerHoldings, BBB, self.list)
        self.model = ok and type(model) == "table" and model or nil
        local rows = {}
        for i, row in ipairs(self.model and self.model.rows or {}) do
            local shown = {}
            for key, value in pairs(row) do shown[key] = value end
            shown.itemText = kit.itemWords(row.itemId, row.itemName)
            shown.quality = kit.itemQuality(row.itemId)
            rows[i] = shown
        end
        self.provider:Fill(rows)
        call(self.list, "SetProvider", self.provider)
        if self.model ~= nil and not self.model.bankRead then
            call(self.hint, "SetResolver", T.bank)
        else
            clear(self.hint)
        end
        kit.paintFooter(self.footer)
        B.paintCard()
        self:Layout()
    end

    -- Every figure emptied: a hidden region keeps its text, which a frame walk still reads.
    function pane:Clear()
        self.model = nil
        self.provider:Fill({})
        call(self.list, "Refresh")
        UI.StandDownPriceRetraction(self.list)
        for _, tile in ipairs(self.card.tiles) do
            clear(tile.value)
            clear(tile.sub)
        end
        clear(self.hint)
    end

    function pane:Layout()
        self._laying = true
        self.listSpec.min = B.listFloor()
        call(self.stack, "Reflow")
        -- The list may have taken its other money form at the size it was just given.
        if self.model ~= nil and self.card._tight ~= B.tight() then
            B.paintCard()
            call(self.list, "Refresh")
            call(self.stack, "Reflow")
        end
        self._laying = nil
    end

    function pane:MetaText() return T.boughtMeta(#self.provider.rows) end

    call(pane, "SetScript", "OnSizeChanged", function() pane:Layout() end)
    pane.themed = { OnThemeChanged = function(_, kind)
        if (kind ~= nil and kind ~= "scale" and kind ~= "colour") or not visible(pane) then return end
        B.paintCard()
        call(pane.list, "SetProvider", pane.provider)
        pane:Layout()
    end }
    if callable(UI.OnThemeChange) then pcall(UI.OnThemeChange, pane.themed) end
    call(pane, "Hide")
    return pane
end

-- ── What UI/ViewLedger.lua and the suites read ──────────────────────────────

UI.Holdings = {
    -- The chips beside the ranges, in their order.
    chips = { { id = "holdings", text = T.holdings }, { id = "bought", text = T.bought } },
    build = { holdings = BBB.HoldingsBuildPane, bought = BBB.BoughtBuildPane },
    offered = function(id)
        if BBB.LEDGER_HOLDINGS_ENABLED == false then return false end
        if id == "bought" then return callable(BBB.LedgerHoldings) end
        return id == "holdings" and type(BBB.Holdings) == "table"
    end,
    scope = function() return H.scope end,
}
