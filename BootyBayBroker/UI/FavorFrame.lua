-- UI/FavorFrame.lua — WoW Forever: Crafting's Favor tab. The Waylaid Crates by what each
-- Merchant's Favor costs this character, ready ones first, and on the second chip the Craftsman's
-- Writs it has not handed in, by what a point of reputation costs. Under the list stand the picked
-- row's crate or writ, each thing that fills it (a click takes that one) with who else of the
-- player's characters holds what is lacking, what it pays, and Shop this, which puts both halves on
-- the player's own shopping list and opens it.
-- CraftFavor.lua works out every row and figure, writes the list and hands the tab this file leaves
-- on BBB._favorPane to Crafting.lua, which lends it its place, its search box and its repaints.
-- This file reads no price, buys nothing and stores nothing.
local _, BBB = ...

BBB.UI = BBB.UI or {}
local UI = BBB.UI
local label = BBB.LocaleLabel

local function callable(value) return type(value) == "function" end

local function call(object, method, ...)
    if type(object) ~= "table" then return nil end
    local fn = object[method]
    if not callable(fn) then return nil end
    local ok, result = pcall(fn, object, ...)
    if not ok then return nil end
    return result
end

local function setShown(frame, shown) call(frame, shown and "Show" or "Hide") end

local function grouped(n) return BBB.GroupDigits(("%d"):format(n)) end

-- Past what a player fills in one errand.
local MOST_CRATES = 200
local LINE, PRESS_GAP = 20, 8

-- `kind` is the chip, `picked` the row picked under each. For the picked row, `place` is the thing
-- to fill it with (nil: the one counted), `times` the number in the box (nil: as many as are held)
-- and `said` what the last press said. `shown` is the row as last painted.
local F = { kind = "crate", picked = {} }

local TEXT = {
    crate = function() return label("CRAFT_FAVOR_CRATE", "Crate") end,
    writ = function() return label("CRAFT_FAVOR_WRIT", "Writ") end,
    ready = function() return label("CRAFT_FAVOR_READY", "Ready") end,
    changed = function() return label("CRAFT_FAVOR_CHANGED", "Changed") end,
    none = function() return label("WAYLAID_NONE_LISTED", "None listed") end,
    only = function(n) return BBB.FormatLabel("SHOP_COST_ONLY_LISTED", "Only %d listed", n) end,
    level = function(n) return BBB.FormatLabel("FARMS_NEEDS_LEVEL", "Level %d", n) end,
    doneBy = function(name)
        return BBB.FormatLabel("CRAFT_FAVOR_DONE_BY", "Done by %s", BBB.SafeEcho(name, 48))
    end,
    short = function(n, name)
        return BBB.FormatLabel("CRAFT_BOM_SHORT", "Short %s",
            BBB.FormatLabel("CRAFT_BOM_SHORT_ENTRY", "%d × %s", n, name))
    end,
    favor = function(n) return BBB.FormatLabel("CRAFT_LEVEL_FAVOR_COST", "%s Merchant's Favor", grouped(n)) end,
    with = function() return label("CRAFT_FAVOR_WITH", "with") end,
    either = function() return label("CRAFT_FAVOR_OR", "or") end,
    rank = {
        function() return label("CRAFT_FAVOR_RANK_1", "Journeyman") end,
        function() return label("CRAFT_FAVOR_RANK_2", "Expert") end,
        function() return label("CRAFT_FAVOR_RANK_3", "Artisan") end,
    },
}

-- ── The rows as the list draws them ─────────────────────────────────────────

-- Narrowing drops the rank first, then the status; the cost stays with the age that dates it.
local COLUMNS = {
    crate = {
        { key = "name", titleKey = "CRAFT_FAVOR_CRATE", titleFallback = "Crate", flex = true, min = 130,
            cell = "item", sortable = true },
        { key = "status", titleId = "STATUS", width = 140, cell = "text", priority = 3 },
        { key = "age", titleKey = "CRAFT_COL_AGE", titleFallback = "Age", width = 116, cell = "text",
            priority = 2, color = "text.mid", required = true },
        { key = "each", titleKey = "CRAFT_FAVOR_EACH", titleFallback = "Per Favor", cell = "money",
            priority = 2, required = true, sample = function() return F.widestOnly end },
    },
    writ = {
        { key = "name", titleKey = "CRAFT_FAVOR_WRIT", titleFallback = "Writ", flex = true, min = 130,
            cell = "item", sortable = true },
        { key = "rank", titleKey = "CRAFT_FAVOR_RANK", titleFallback = "Rank", width = 76, cell = "text",
            priority = 4 },
        { key = "status", titleId = "STATUS", width = 100, cell = "text", priority = 3 },
        { key = "age", titleKey = "CRAFT_COL_AGE", titleFallback = "Age", width = 116, cell = "text",
            priority = 2, color = "text.mid", required = true },
        { key = "each", titleKey = "CRAFT_FAVOR_POINT", titleFallback = "Per reputation", cell = "money",
            priority = 2, required = true, sample = function() return F.widestOnly end },
    },
}
-- The same without Status, for a paint with nothing to say of any row.
local STATELESS = {}
for kind, columns in pairs(COLUMNS) do
    local rest = {}
    for _, column in ipairs(columns) do
        if column.key ~= "status" then rest[#rest + 1] = column end
    end
    STATELESS[kind] = rest
    for _, set in ipairs({ columns, rest }) do
        set.figureKeys = { age = true, each = true }
        set.fitKeys = { age = true, status = true }
    end
end

local function itemName(self, id) return self:CraftReagentName({ itemId = id }) end

-- The name after "Waylaid Crate: ". Every language puts the kind before a colon.
local function crateName(self, id)
    local name = itemName(self, id)
    local rest = name:match("^[^:]*:%s*(.+)$")
    if rest == nil then return name end
    return callable(UI.OpenOnCapital) and UI.OpenOnCapital(rest) or rest
end

local function rowName(self, row)
    if row.kind == "writ" then return itemName(self, row.cost.item[1]) end
    local name = crateName(self, row.id)
    if row.held > 0 then return ("%s × %d"):format(name, row.held) end
    return name
end

-- What a row says of itself in a word or two, and its place among the others when the column
-- sorts: usable now, short of something, nobody sells a half, over the level, done by another
-- character (DONE_BY), changed.
local DONE_BY = 5
local function statusOf(self, row, figures)
    if row.agrees == false then return TEXT.changed(), 6 end
    if row.doneBy ~= nil and (row.above or row.ready == 0) then return TEXT.doneBy(row.doneBy), DONE_BY end
    if row.above then return TEXT.level(row.level), 4 end
    if row.ready > 0 then
        if row.ready == 1 then return TEXT.ready(), 1 end
        return TEXT.ready() .. BBB.JoinSeparator() .. row.ready, 1 - row.ready / 1000
    end
    -- Listed far over its worth, a half is no more to be had, but it is listed. Where too few are, the
    -- cost's place says how many, and this of what.
    if figures and not row.had and row.few == nil then return row.unlisted and TEXT.none() or nil, 3 end
    local cost, i = row.cost, row.pick
    local lacking = cost.quantity[i] - cost.have[i]
    -- A writ's row is already named for its item, so while neither the writ nor any of the goods is
    -- held it says nothing of what is missing.
    if row.kind == "writ" and row.held == 0 and cost.have[i] == 0 then return nil, 2 end
    if lacking > 0 then return TEXT.short(lacking, itemName(self, cost.item[i])), 2 end
    -- All held, but in the mail, the bank or a locked stack: nothing is short.
    if row.held > 0 then return nil, 2 end
    return TEXT.short(1, TEXT[row.kind]()), 2
end

local function newProvider(kind)
    local columns = COLUMNS[kind]
    local provider = { columns = columns, cache = UI.RowCache(columns), rows = {}, index = {},
        defaultSort = { key = "each", dir = "asc", markOnly = true } }

    function provider:count() return #self.index end

    function provider:RowAt(i) return self.rows[self.index[i] or 0] end

    function provider:RowFor(id)
        for _, row in ipairs(self.rows) do
            if row.id == id then return row end
        end
        return nil
    end

    function provider:idFor(i)
        local row = self:RowAt(i)
        return row and row.id or nil
    end

    function provider:idIsStable() return true end

    function provider:indexOfId(id)
        for i = 1, #self.index do
            if self:idFor(i) == id then return i end
        end
        return nil
    end

    function provider:bind(frame, i)
        local ordinal, cells = self.index[i], frame.cells
        local row = self.rows[ordinal or 0]
        if cells == nil or row == nil then return end
        for _, column in ipairs(columns) do
            local cell, key = cells[column.key], column.key
            if cell ~= nil then
                if key == "name" then
                    F.kit.bindItem(cell, row.id, self.cache:Get(ordinal, key))
                elseif key == "each" and row.few ~= nil then
                    cell:SetUntrusted(TEXT.only(row.few))
                elseif key == "each" then
                    -- A row with a half nobody sells has no cost: `false` draws the muted mark.
                    F.kit.bindMoney(cell, row.each or false)
                else
                    cell:SetUntrusted(self.cache:Get(ordinal, key))
                end
            end
        end
    end

    local SORTED = {
        each = function(row) return row.each end,
        rank = function(row) return row.rank end,
        status = function(row) return row.statusOrder end,
        age = function(row) return row.stamp end,
    }

    function provider:sort(key, dir)
        local read = SORTED[key]
        return self.cache:SortIndex(self.index, key, dir ~= "desc",
            read and function(ordinal) return read(self.rows[ordinal]) end or nil)
    end

    -- A crate is found by its own name or by anything that fills it, a writ by its item or its own;
    -- where no name holds the words, by the professions behind them or a crate's camp and zone.
    function provider:setFilter(text)
        local answer = self.cache:FilterIndex(self.index, #self.rows, "name", text, function(ordinal)
            return self.rows[ordinal].find
        end)
        if #self.index > 0 then return answer end
        return self.cache:FilterIndex(self.index, #self.rows, "name", text, function(ordinal)
            local row = self.rows[ordinal]
            row.elsewhere = row.elsewhere or BBB:FavorElsewhere(row)
            return row.elsewhere
        end)
    end

    -- On a row's hover, under the client's own tooltip: why a crate is no longer counted, else the
    -- row's status where its column gave way to the figures. What the cost comes from, for how much, and
    -- who has done a writ stand on that tooltip's own rows, which count what the row does (FavorRowHolds),
    -- and here where the player has those off.
    function provider:hoverLines(id, _, write)
        local row = self:RowFor(id)
        if row == nil then return end
        local who = BBB:FavorWhoText(id)
        if row.agrees == false then
            write:Text(F.changedText())
        elseif row.status ~= nil and not (row.statusOrder == DONE_BY and who ~= nil)
            and call(F.list, "ColumnShown", "status") ~= true then
            write:Text(row.status)
        end
        if call(BBB, "WaylaidTooltipShown") == true then return end
        if row.each ~= nil then
            write:Text(BBB:FavorSumText(row.cost))
            write:Text(F.paysOne(row))
        end
        if who ~= nil then write:Text(UI.OpenOnCapital(who)) end
    end

    function provider:Fill(self_, rows)
        self.rows = rows
        self.cache:InvalidateAll()
        local said = false
        -- The most units a cost cell says are listed too few: the widest its words get.
        local most = nil
        for i, row in ipairs(rows) do
            if row.few ~= nil and row.few > (most or 0) then most = row.few end
            local oldest = row.each ~= nil and self_:FavorOldest(row) or nil
            local status, order = statusOf(self_, row, rows.figures)
            said = said or status ~= nil
            row.status, row.statusOrder = status, order
            row.stamp = oldest and self_:CraftFigureStamp(oldest) or row.counted
            local names = { itemName(self_, row.id) }
            for k = 1, row.cost.n do names[k + 1] = itemName(self_, row.cost.item[k]) end
            row.find = table.concat(names, "\n")
            F.kit.memoCell(self.cache, i, "name", F.kit.safeName(rowName(self_, row)))
            F.kit.memoCell(self.cache, i, "status", status)
            F.kit.memoCell(self.cache, i, "age", oldest and self_:CraftFigureAgeText(oldest)
                or row.counted and self_:ScanAgeText(row.counted) or nil)
            if kind == "writ" then
                F.kit.memoCell(self.cache, i, "rank", TEXT.rank[row.rank] and TEXT.rank[row.rank]())
            end
            self.index[i] = i
        end
        for i = #rows + 1, #self.index do self.index[i] = nil end
        F.widestOnly = most and TEXT.only(most) or nil
        self.columns = F.kit.listColumns(self_, said and columns or STATELESS[kind], rows.figures == true,
            self.cache, #rows)
    end

    return provider
end

-- ── What fills the picked row ───────────────────────────────────────────────

-- Reads down the lines: the crate, "with" one thing, "or" another.
local FILL_COLUMNS = {
    { key = "word", width = 26, cell = "text", color = "text.mid",
        sample = function(measure)
            local with, either = TEXT.with(), TEXT.either()
            return measure(with) > measure(either) and with or either
        end },
    -- As wide as the names and their marks now: the age, then who else holds some, which the item's own
    -- hover says too, give way before a mark is cut.
    { key = "name", flex = true, min = 260, cell = "item",
        floorSample = function(measure) return F.widestOf("name", measure) end },
    { key = "held", width = 44, cell = "text", justify = "RIGHT",
        sample = function() return F.widestHeld or "" end },
    { key = "others", width = 96, cell = "text", priority = 2, color = "text.mid",
        sample = function(measure) return F.widestOf("others", measure) end },
    { key = "age", width = 116, cell = "text", priority = 3, color = "text.mid" },
    { key = "cost", cell = "money", figures = function() return F.mostCopper or 0 end,
        sample = function(measure) return F.widestOf("cost", measure) end },
}
-- The same while no other character holds any of it.
local FILL_ALONE = {}
for _, column in ipairs(FILL_COLUMNS) do
    if column.key ~= "others" then FILL_ALONE[#FILL_ALONE + 1] = column end
end

-- What the picked row takes at the number in the box, one line each, the crate or writ first: how
-- many of it are held, by whom else, and what the rest costs, or in words why it has no cost.
local function newFills()
    local provider = { columns = FILL_ALONE, cache = UI.RowCache(FILL_COLUMNS), items = {}, costs = {} }
    function provider:count() return #self.items end
    function provider:idFor(i) return self.items[i] end
    function provider:idIsStable() return true end
    function provider:indexOfId(id)
        for i, item in ipairs(self.items) do
            if item == id then return i end
        end
        return nil
    end
    function provider:bind(frame, i)
        local cells, item = frame.cells, self.items[i]
        if cells == nil or item == nil then return end
        F.kit.bindItem(cells.name, item, self.cache:Get(i, "name"))
        for _, key in ipairs({ "word", "held", "others", "age" }) do
            if cells[key] then cells[key]:SetUntrusted(self.cache:Get(i, key)) end
        end
        local why = self.cache:Get(i, "cost")
        if cells.cost and why ~= nil then
            cells.cost:SetUntrusted(why)
        elseif cells.cost then
            F.kit.bindMoney(cells.cost, self.costs[i])
        end
    end
    return provider
end

-- The widest words the lines hold under `key`, or nil for none.
function F.widestOf(key, measure)
    local widest, most = nil, 0
    for i = 1, #F.fills.items do
        local words = F.fills.cache:Get(i, key)
        local width = type(words) == "string" and measure(words) or 0
        if width > most then widest, most = words, width end
    end
    return widest
end

-- What the crate's (`goods` false) or the goods' lines cost: a sum, false where nobody lists one
-- of them, nil where nothing prices one or, with that line, where too few of `item` are listed.
local function sumOf(lines, goods, item)
    local total = 0
    for _, line in ipairs(lines) do
        if line.goods == goods then
            if not line.cost then return line.cost, line.itemId == item and line.few and line or nil end
            total = total + line.cost
        end
    end
    return total
end

-- Which of the player's other characters hold `item`, or nil. While their goods are being read after a
-- login the tab is painted again a second later.
local function othersHold(self, item)
    if not callable(self.OthersHoldText) then return nil end
    local text, read = self:OthersHoldText(item)
    if read == false and not F.reading then
        F.reading = true
        BBB.ClientAfter(1, function()
            F.reading = nil
            if F.shown ~= nil then F.kit.repaint() end
        end)
    end
    return text
end

-- Line `i` of what the picked row takes: `need` of `item`, whose rest costs `copper` at `figure`:
-- nothing, 0, where another thing or what it is made from is held in its place, and words for a sum
-- where nobody lists it, or as few of it are listed as `short`, that line, says. No amount and no word of
-- a price without `figures`. A line still lacking says who else has some.
local function fillLine(self, i, word, item, name, need, holds, figure, figures, copper, short)
    local provider, memoCell = F.fills, F.kit.memoCell
    local held, age, shown, why = math.min(need, holds(item)), nil, nil, nil
    if held < need and figures then
        if copper == 0 then
            if figure and figure.basis == "made" then name = self:FavorBasisText(name, "made") end
        elseif copper then
            age, shown = self:CraftFigureAgeText(figure), copper
            if figure.basis ~= "made" then name = self:FavorBasisText(name, figure.basis) end
        else
            shown, why = false, short and TEXT.only(short.few) or copper == false and TEXT.none() or nil
            age = short and short.counted and self:ScanAgeText(short.counted) or nil
        end
    end
    local others = held < need and othersHold(self, item) or nil
    if others ~= nil then provider.columns = FILL_COLUMNS end
    provider.items[i], provider.costs[i] = item, shown
    local count = ("%d / %d"):format(held, need)
    if #count > #F.widestHeld then F.widestHeld = count end
    if (shown or 0) > F.mostCopper then F.mostCopper = shown end
    memoCell(provider.cache, i, "word", word)
    memoCell(provider.cache, i, "name", F.kit.safeName(name))
    memoCell(provider.cache, i, "held", count)
    memoCell(provider.cache, i, "others", others)
    memoCell(provider.cache, i, "age", age)
    memoCell(provider.cache, i, "cost", why)
end

-- Fills the list of what `row` takes `times` times, the thing at place `mark` the cheapest there, and
-- answers what Shop this would buy with the one at `pick`, and whether amounts may be drawn: they were in
-- the list (`figures`), and no price source closed since.
local function fillThings(self, row, times, pick, mark, memo, carried, figures)
    local cost, bought = row.cost, {}
    F.fills.items, F.fills.costs, F.fills.columns, F.widestHeld, F.mostCopper = {}, {}, FILL_ALONE, "", 0
    F.fills.cache:InvalidateAll()
    for i = 1, cost.n do
        -- With no click of the player's, what the bags fill with several things between them lacks nothing.
        local place = (i ~= pick or F.place ~= nil or row.ready < times) and i or nil
        bought[i] = { self:FavorShopLines(row, times, place, memo, carried) }
    end
    figures = figures and self:CraftQuotesUsable(memo)
    -- What is held for this row, less what another errand on the list takes.
    local own = bought[1][3] or bought[cost.n][3]
    local function holds(item) return own and (own[item] or 0) or row.holds(item) end
    fillLine(self, 1, nil, row.id, TEXT[row.kind](), times, holds, cost.own, figures,
        sumOf(bought[1][1], false, row.id))
    -- Nobody knows what fills a crate the game changed, so its own line stands alone.
    if row.agrees == false then return {}, figures end
    for i = 1, cost.n do
        local item = cost.item[i]
        local name, lines, figure = itemName(self, item), bought[i][1], bought[i][2]
        if figures and i == mark then name = BBB.FormatLabel("WAYLAID_CHEAPEST", "%s · cheapest", name) end
        fillLine(self, i + 1, i == 1 and TEXT.with() or TEXT.either(), item, name,
            cost.quantity[i] * times, holds, figure, figures, sumOf(lines, true, item))
    end
    return bought[pick][1], figures
end

-- ── The detail ──────────────────────────────────────────────────────────────

local function rowHeight(kind)
    local theme = UI.Theme
    if type(theme) == "table" and callable(theme.row) then
        local ok, height = pcall(theme.row, kind)
        if ok and type(height) == "number" and height > 0 then return height end
    end
    return LINE
end

-- All the things while the list above keeps `LIST_ROWS` rows and its head, else as many as fit,
-- never under two; the rest scroll.
local LIST_ROWS = 4
local function thingsShown(count)
    local height = tonumber(call(F.pane, "Height")) or 0
    if height <= 0 then return count end
    local PANE = F.kit.PANE
    local others = 2 * PANE.PADDING + PANE.TITLE_HEIGHT + LINE + 2 * PANE.GAP + rowHeight("header")
        + (tonumber(call(F.bar, "ContentHeight")) or 0) + 2 * PRESS_GAP
        + (F.beside == false and F.kit.tabHeight + PRESS_GAP or 0)
    local room = math.floor((height - others) / rowHeight("regular")) - LIST_ROWS
    return math.max(math.min(count, 2), math.min(count, room))
end

local function buildDetail(host)
    local kit, PANE = F.kit, F.kit.PANE
    local panel = UI.Panel(host, {})
    if panel == nil then return nil end
    kit.pinAcross(panel, host, PANE.TITLE_HEIGHT + 2 * PANE.PADDING)
    panel.stack = UI.Stack(panel, { padding = PANE.PADDING, gap = PANE.GAP,
        point = { { "TOPLEFT", panel, "TOPLEFT", 0, 0 }, { "BOTTOMRIGHT", panel, "BOTTOMRIGHT", 0, 0 } } })
    local stack = panel.stack
    if stack == nil then return nil end
    local inner = stack:Host()
    PANE.buildHead(panel, inner, stack)
    panel.things = UI.List(inner, { sectionId = kit.sectionId, emptyState = {}, headers = false,
        bg = false, keepsPick = function() return true end,
        onSelectionChanged = function(list) F.pickThing(list) end })
    F.thingsSpec = { height = 0 }
    if panel.things ~= nil then stack:Add(panel.things, F.thingsSpec) end
    -- What it pays, and for a crate where it is handed in, with the press that leads there.
    local pays = UI.Frame(inner, { height = LINE })
    panel.pays = pays
    pays.press = UI.Button(pays, { kind = "ghost", size = "sm", font = "small", fit = true,
        key = "TRAVEL_GO", fallback = "Directions", point = { "RIGHT", pays, "RIGHT", 0, 0 },
        onClick = function() F.go() end })
    pays.text = UI.Label(pays, { font = "body", color = "text.mid",
        point = { { "LEFT", pays, "LEFT", 0, 0 }, { "RIGHT", pays, "RIGHT", 0, 0 } } })
    stack:Add(pays, { height = LINE })
    call(pays, "HookScript", "OnSizeChanged", function() F.fitPays() end)
    function panel:ContentHeight()
        local height = thingsShown(#F.fills.items) * rowHeight("regular")
        if F.thingsSpec.height ~= height then
            F.thingsSpec.height = height
            -- The list follows its frame's size only a frame later, so its rows are sized here.
            if height > 0 then call(self.things, "SetListSize", nil, height) end
        end
        setShown(self.things, height > 0)
        return self.stack:Reflow()
    end
    setShown(panel, false)
    return panel
end

-- What `times` crates pay, with where they are handed in and to whom, longest first: the zone gives
-- way, then the person, then the place, and last the coins, which the crate's own tooltip says too.
local function paysForms(self, row, times, camp)
    local cost = row.cost
    if cost.pays == nil then return {} end
    local favor, coins = grouped(cost.pays * times), cost.coins and self:FavorCoins(cost.coins * times)
    local bare = BBB.FormatLabel("CRAFT_FAVOR_PAYS", "Pays %s Merchant's Favor", favor)
    local pay = coins and BBB.FormatLabel("CRAFT_FAVOR_PAYS_COINS", "Pays %s Merchant's Favor and %s", favor,
        coins) or bare
    local forms, who = {}, camp and camp.who and BBB.JoinSeparator() .. camp.who or nil
    for form = 1, camp and 2 or 0 do
        local where = self:PlaceWhereText(camp, form)
        if where ~= nil then
            local text = camp.near and BBB.FormatLabel("CRAFT_FAVOR_PAYS_NEAR", "%s near %s", pay, where)
                or BBB.FormatLabel("CRAFT_FAVOR_PAYS_AT", "%s at %s", pay, where)
            if who ~= nil then forms[#forms + 1] = text .. who end
            if form == 2 or who == nil then forms[#forms + 1] = text end
        end
    end
    forms[#forms + 1] = pay
    if coins then forms[#forms + 1] = bare end
    return forms
end

-- What a writ of rank `rank` pays, or nil.
local function rankPay(self, rank)
    local pays = self:FavorRankPays(rank)
    local coins = pays and pays.coins and self:FavorCoins(pays.coins) or nil
    return coins and BBB.FormatLabel("CRAFT_FAVOR_RANK_PAYS", "%s: %d reputation, up to %s",
        TEXT.rank[rank](), pays.reputation, coins) or nil
end

-- What one of `row` pays, as its hover says it under the sum its cost comes from, which holds the coins; or
-- nil.
function F.paysOne(row)
    local pays = row.cost.pays
    if pays ~= nil and row.kind == "writ" then
        return BBB.FormatLabel("CRAFT_FAVOR_RANK_REPUTATION", "%s: %d reputation", TEXT.rank[row.rank](), pays)
    end
    return pays and BBB.FormatLabel("CRAFT_FAVOR_PAYS", "Pays %s Merchant's Favor", grouped(pays)) or nil
end

-- What each rank's writs pay, the picked one in full ink; the short form is that one alone.
local function rankForms(self, row)
    local said, own = {}, nil
    for rank = 1, #TEXT.rank do
        local text = rankPay(self, rank)
        if text ~= nil then
            if rank == row.rank then
                text = BBB.PaletteText("token", "text.hi", "F2F0EA", text)
                own = text
            end
            said[#said + 1] = text
        end
    end
    if own == nil then return {} end
    return { table.concat(said, BBB.JoinSeparator()), own }
end

local function saidPays() return F.payNow end

-- The longest form that fits beside the press, or why the trip was refused.
function F.fitPays()
    local pays = F.detail and F.detail.pays or nil
    if pays == nil or F.payForms == nil then return end
    local offered = F.travel ~= nil and pays.press ~= nil
    setShown(pays.press, offered)
    local taken = 0
    if offered then
        if F.travel == "pin" then
            pays.press:SetKey("TRAVEL_PIN", "Map pin")
        else
            pays.press:SetKey("TRAVEL_GO", "Directions")
        end
        taken = pays.press:FitWidth() + PRESS_GAP
    end
    call(pays.text, "ClearAllPoints")
    call(pays.text, "SetPoint", "LEFT", pays, "LEFT", 0, 0)
    call(pays.text, "SetPoint", "RIGHT", pays, "RIGHT", -taken, 0)
    local room = (tonumber(call(pays, "GetWidth")) or 0) - taken
    local forms = F.refused ~= nil and { F.refused } or F.payForms
    for index = 1, #forms do
        F.payNow = forms[index]
        pays.text:SetResolver(saidPays)
        if room <= 0 or not callable(UI.TextWidth) or UI.TextWidth(pays.text, 0) <= room then return end
    end
end

-- ── The tab ─────────────────────────────────────────────────────────────────

function F.changedText()
    return label("CRAFT_FAVOR_CHANGED_WHY", "The game changed what fills this crate.")
end

function F.repaint() BBB:RefreshCraftingSection() end

function F.choose(id)
    F.picked[F.kind] = id
    F.place, F.times, F.said, F.refused = nil, nil, nil, nil
end

local function onPick(list)
    if F.painting then return end
    local id = list:Selection()[1]
    if id == nil or id == F.picked[F.kind] then return end
    F.choose(id)
    F.repaint()
    -- A taller detail leaves the list shorter, so a row picked at its foot is brought back into
    -- view.
    call(F.list, "RevealId", id)
end

-- The things are alternatives, so a click takes one; a click on the crate itself takes none.
function F.pickThing(list)
    if F.painting or F.shown == nil then return end
    local place = (F.fills:indexOfId(list:Selection()[1]) or 0) - 1
    if place == F.shown.pick then return end
    if place >= 1 then F.place, F.said = place, nil end
    F.repaint()
end

-- A number being typed counts at once; an empty or impossible one keeps the last until the box is
-- left.
local function typedNumber(box, userInput)
    if userInput == false or call(box, "HasFocus") ~= true then return end
    local n = tonumber(call(box, "GetContents"))
    if n == nil or n ~= math.floor(n) or n < 1 or n > MOST_CRATES then return end
    if F.shown == nil or n == F.shown.times then return end
    F.times, F.said = n, nil
    F.kit.repaint()
end

local function settleNumber()
    local n = F.stepper:GetValue()
    if F.shown == nil or n == F.shown.times then return end
    F.times = n
    F.kit.repaint()
end

function F.build(pane, kit)
    F.pane, F.kit = pane, kit
    F.fills = newFills()
    F.providers = { crate = newProvider("crate"), writ = newProvider("writ") }
    local host = pane:Host()
    -- The chips stand beside the tabs, or on this row where the search box needs that room.
    F.row = UI.Frame(host, { height = kit.tabHeight })
    setShown(F.row, false)
    pane:Add(F.row, { height = kit.tabHeight })
    F.chips = UI.ChipGroup(call(kit.tabRow, "GetParent") or kit.tabRow, {
        height = kit.tabHeight, selected = F.kind,
        point = { "LEFT", kit.tabs, "RIGHT", PRESS_GAP, 0 },
        chips = {
            { id = "crate", key = "CRAFT_FAVOR_CRATES", fallback = "Crates" },
            { id = "writ", key = "CRAFT_FAVOR_WRITS", fallback = "Writs" },
        },
        onSelect = function(id)
            if id == nil or id == F.kind then return end
            F.kind = id
            F.choose(F.picked[id])
            F.repaint()
            call(F.list, "RevealId", F.picked[id])
        end,
    })
    kit.container.favorChips = F.chips
    F.chips:Select(F.kind, true)
    setShown(F.chips, false)
    pane.list = UI.List(host, {
        columnsId = "favor", sectionId = kit.sectionId, search = true, searchParent = kit.tabRow,
        searchWidth = kit.searchWidth, searchPoint = { "RIGHT", kit.tabRow, "RIGHT", 0, 0 },
        stateFill = true, noMatchState = true, headerOpensUp = true, onSelectionChanged = onPick,
        keepsPick = function() return true end,
        emptyState = {
            titleResolver = function() return label("CRAFT_FAVOR_NONE_TITLE", "No writs left") end,
            becauseResolver = function()
                return label("CRAFT_FAVOR_NONE",
                    "This character has done them all. Crates still pay Merchant's Favor.")
            end,
        },
    })
    F.list = pane.list
    pane:Add(pane.list, { fill = true, min = kit.listMin, gap = "sm" })
    F.detail = buildDetail(host)
    pane.detail = F.detail
    pane:Add(F.detail, { measure = true })
    local bar = UI.ActionBar(host, {})
    pane.bar, F.bar = bar, bar
    F.shopPress = UI.Button(bar.slots.secondary, { kind = "secondary", width = 110,
        key = "CRAFT_BOM_SHOP", fallback = "Shop this", onClick = function() F.shop() end })
    F.stepper = UI.Stepper(bar.slots.tertiary, { min = 1, max = MOST_CRATES, value = 1, width = 96,
        height = callable(bar.PressHeight) and bar:PressHeight() or 24,
        onChange = function(value)
            if F.painting then return end
            F.times, F.said = value, nil
            F.repaint()
        end })
    pane.shop, pane.stepper = F.shopPress, F.stepper
    call(F.stepper.box, "HookScript", "OnTextChanged", typedNumber)
    call(F.stepper.box, "HookScript", "OnEditFocusLost", settleNumber)
    bar:SetSecondary(F.shopPress)
    pane:Add(bar, { measure = true, pin = "bottom" })
    kit.followBar(bar, pane)
    kit.holdPaneForm(pane, F.moneyForm)
    return pane.list
end

function F.moneyForm()
    if F.kit == nil or F.list == nil then return end
    F.kit.paneForm(F.list, F.bar)
end

-- ── Where the chips stand ───────────────────────────────────────────────────

function F.placeChips(beside)
    if F.beside == beside then return end
    F.beside = beside
    call(F.chips, "ClearAllPoints")
    if beside then
        call(F.chips, "SetPoint", "LEFT", F.kit.tabs, "RIGHT", PRESS_GAP, 0)
    else
        call(F.chips, "SetPoint", "TOPLEFT", F.row, "TOPLEFT", 0, 0)
    end
    setShown(F.row, not beside)
    call(F.pane, "Reflow")
end

--- --- The width the chips take of the tab row's `room` while the search box keeps `floor`; 0 where
--- they stand on a row of their own.
function F.room(room, floor)
    if F.chips == nil then return 0 end
    local need = F.chips:Width() + PRESS_GAP
    local beside = room - need >= floor
    F.placeChips(beside)
    return beside and need or 0
end

-- ── One paint ───────────────────────────────────────────────────────────────

-- The client's text of a crate can load after its name, so while a crate waits the tab is painted
-- again half a second after TOOLTIP_DATA_UPDATE.
local loads = nil
local function onTextLoaded()
    if F.due then return end
    F.due = true
    BBB.ClientAfter(0.5, function()
        F.due = nil
        if F.awaiting then F.kit.repaint() end
    end)
end

local function awaitText(waiting)
    if waiting and loads == nil and callable(_G.CreateFrame) then
        local ok, frame = pcall(_G.CreateFrame, "Frame")
        if not ok or type(frame) ~= "table" then return end
        loads = frame
        call(loads, "SetScript", "OnEvent", onTextLoaded)
    end
    if loads == nil or F.awaiting == waiting then return end
    F.awaiting = waiting
    call(loads, waiting and "RegisterEvent" or "UnregisterEvent", "TOOLTIP_DATA_UPDATE")
end

local function countsText(self, rows)
    if F.kind == "writ" then
        return BBB.FormatLabel("CRAFT_FAVOR_DONE", "%d of %d done", rows.done, rows.total)
    end
    local held = self:FavorHeld()
    return held and TEXT.favor(held) or nil
end

-- A locale key and its sentence, or nil.
local function shopRefusal(row, bought)
    if row.agrees == false then
        return "CRAFT_FAVOR_CHANGED_WHY", F.changedText()
    elseif row.agrees == nil then
        return "CRAFT_FAVOR_UNREAD", label("CRAFT_FAVOR_UNREAD",
            "The game has not shown what fills this crate yet.")
    elseif #bought == 0 then
        return "CRAFT_FAVOR_SHOP_HELD", label("CRAFT_FAVOR_SHOP_HELD", "You hold everything it takes.")
    end
    return nil
end

-- Set off from the total it follows.
local function barNote()
    local note = F.said or F.oldest
    if note == nil or not F.total then return note end
    return (BBB.JoinSeparator():gsub("^%s+", "")) .. note
end

local function paintBar(self, row, bought, figures)
    local bar = F.bar
    setShown(bar, row ~= nil)
    if row == nil then return end
    local crates = row.kind == "crate"
    if F.barKind ~= row.kind then
        F.barKind = row.kind
        setShown(F.stepper, crates)
        bar:SetTertiary(crates and { F.stepper } or {})
    end
    local crate, goods = sumOf(bought, false), sumOf(bought, true)
    local total = figures and crate and goods and crate + goods or 0
    local parts = {}
    for _, line in ipairs(bought) do parts[#parts + 1] = { figure = line.figure } end
    F.total = total > 0
    F.oldest = F.total and self:CraftOldestText({ parts = parts }, "bare") or nil
    bar:SetContext({ total = F.total and total or nil, noteResolver = barNote })
    local key, why = shopRefusal(row, bought)
    F.shopPress:SetReason(key, why)
end

local function paintDetail(self, row, memo, carried, figures)
    local panel = F.detail
    setShown(panel, row ~= nil)
    F.shown = nil
    if row == nil then return paintBar(self, nil) end
    local PANE = F.kit.PANE
    local times = row.kind == "crate" and (F.times or math.min(MOST_CRATES, math.max(1, row.held))) or 1
    local cost, pick = self:FavorTimes(row, times, memo, carried)
    pick = F.place or pick
    F.shown = { row = row, times = times, pick = pick }
    panel.title:SetUntrusted(row.kind == "writ" and itemName(self, row.id) or crateName(self, row.id))
    PANE.prompt(panel.title, false)
    PANE.headItem(panel, row.id)
    local bought, priced = fillThings(self, row, times, pick, cost.mark, memo, carried, figures)
    if panel.things ~= nil then
        panel.things:SetProvider(F.fills)
        panel.things:SetSelection({ row.cost.item[pick] })
    end
    local camp = nil
    if row.kind == "writ" then
        F.payForms = rankForms(self, row)
    elseif row.agrees == false then
        F.payForms = { F.changedText() }
    else
        camp = self:FavorCamp()
        F.payForms = paysForms(self, row, times, camp)
    end
    F.travel = nil
    if camp ~= nil and self:TravelOffered() then
        F.travel = "trip"
    elseif camp ~= nil and self:PinOffered() then
        F.travel = "pin"
    end
    setShown(panel.pays, #F.payForms > 0)
    F.fitPays()
    -- A number still being typed is not overwritten, unless the row changed.
    if F.boxed ~= row.id or call(F.stepper.box, "HasFocus") ~= true then F.stepper:SetValue(times, true) end
    F.boxed = row.id
    paintBar(self, row, bought, priced)
end

-- `carried` is Crafting.lua's reading of the bags. Answers the banner, the title row's counts and
-- whether a figure was drawn.
function F.paint(self, shown, carried)
    setShown(F.chips, shown)
    if not shown then
        awaitText(false)
        return nil
    end
    local rows = self:FavorRows(F.kind, nil, carried)
    local provider = F.providers[F.kind]
    provider:Fill(self, rows)
    if provider:RowFor(F.picked[F.kind]) == nil then F.choose(rows[1] and rows[1].id or nil) end
    local waiting = false
    for _, row in ipairs(rows) do waiting = waiting or row.agrees == nil end
    awaitText(waiting)
    F.painting = true
    local ok, fault = pcall(function()
        F.list:SetProvider(provider)
        F.list:SetSelection({ F.picked[F.kind] })
        paintDetail(self, provider:RowFor(F.picked[F.kind]), rows.memo, carried, rows.figures)
    end)
    F.painting = nil
    if not ok then error(fault, 0) end
    F.moneyForm()
    -- Not all the things may be on screen, so a newly picked one is scrolled to.
    call(F.pane, "Reflow")
    local now = F.shown
    local place = now and now.row.id .. ":" .. now.pick or nil
    if place ~= F.revealed then
        F.revealed = place
        if now ~= nil then call(F.detail.things, "RevealId", now.row.cost.item[now.pick]) end
    end
    -- With no row there is no price to miss.
    local banner = #rows > 0 and not rows.figures and self:CraftNoFiguresText() or nil
    return banner, countsText(self, rows), rows.figures
end

-- What the last press said must not stand when the section opens again, and the pick starts over at
-- the top.
function F.leave()
    awaitText(false)
    F.picked, F.shown, F.revealed = {}, nil, nil
    F.choose(nil)
end

-- ── The presses ─────────────────────────────────────────────────────────────

-- Opens the player's list on the Shopping page at the first of `lines` it holds; at an open auction
-- house it searches that line, as its own Search press would. False where the player hid the page.
local function openList(self, listId, lines)
    if callable(UI.SectionHidden) and UI.SectionHidden("shopping") then return false end
    local wanted = {}
    for i = #lines, 1, -1 do wanted[lines[i].itemId] = i end
    local first, at = nil, nil
    for _, list in ipairs(self:ShoppingLocalLists()) do
        for _, line in ipairs(list.id == listId and list.lines or {}) do
            local place = wanted[line.itemId]
            if place ~= nil and (at == nil or place < at) then first, at = line.key, place end
        end
    end
    call(self, "ShoppingPickList", "local:" .. tostring(listId))
    if first ~= nil then call(self, "ShoppingSelect", first) end
    if not callable(UI.ShowSection) or UI.ShowSection("shopping") ~= true then return false end
    local run = call(self, "ShoppingRunState")
    if first ~= nil and call(self, "AHReady", "buy", true) == true
        and call(self, "ActionFamilyReleaseOff", "buy") ~= true
        and not (type(run) == "table" and run.running) then
        call(self, "ShoppingSearch")
    end
    return true
end

function F.shop()
    -- Takes a number still being typed, as Enter would.
    if call(F.stepper.box, "HasFocus") == true then
        call(F.stepper.box, "ClearFocus")
        F.repaint()
    end
    local shown = F.shown
    if shown == nil then return end
    local listId, code, lines = BBB:FavorShop(shown.row.kind, shown.row.id, shown.times, shown.pick)
    if listId == nil then
        F.said = type(lines) == "string" and lines or nil
        if F.said == nil and (code == "store_unreadable" or code == "no_lists") then
            F.said = label("CRAFT_SHOP_FAILED",
                "Your shopping list could not be changed. Type /reload, then try again.")
        end
        F.repaint()
        return
    end
    if openList(BBB, listId, lines) then return end
    F.said = BBB.FormatLabel("CRAFT_FAVOR_ON_LIST", "On your list '%s'.", BBB:FavorListName())
    F.repaint()
end

-- A trip handed to Ferryman, or the game's own map pin.
function F.go()
    local camp = BBB:FavorCamp()
    if camp == nil then return end
    local why = nil
    if F.travel == "trip" and BBB:TravelTo(camp, camp.name) == false then
        why = BBB:TravelRefusedText()
    elseif F.travel == "pin" and BBB:PinPlace(camp) == false then
        why = BBB:PinRefusedText(camp)
    end
    F.refused = why and BBB.PaletteText("state", "warn", "ff8000", "! " .. why) or nil
    F.repaint()
end

--- What the line of item `id` a tooltip stands at on the tab counts as held of anything it takes, the
--- bank and the mail too (WaylaidTooltip.lua): nil over anything else.
function BBB:FavorRowHolds(tooltip, id)
    local owner = BBB.PlainValue(call(tooltip, "GetOwner"))
    local list = type(owner) == "table" and rawget(owner, "_list") or nil
    if list == nil or (list ~= F.list and list ~= (F.detail and F.detail.things)) then return nil end
    local row = F.providers[F.kind]:RowFor(id)
    return row and row.holds or nil
end

--- --- Opens the tab for `missing` more Merchant's Favor, on the crate that pays it cheapest, with
--- as many as it takes in the box. Answers whether it did.
function BBB:FavorGet(missing)
    local row = F.kit ~= nil and self:FavorCheapest() or nil
    if row == nil or not row.cost.pays then return false end
    F.kind = "crate"
    F.chips:Select(F.kind, true)
    F.choose(row.id)
    F.times = math.min(MOST_CRATES, math.max(1, math.ceil(missing / row.cost.pays)))
    if not self:SelectCraftingTab("favor") then return false end
    call(F.list, "RevealId", row.id)
    return true
end

BBB._favorPane = { id = "favor", key = "CRAFT_TAB_FAVOR", fallback = "Favor",
    title = function() return label("CRAFT_TAB_FAVOR", "Favor") end,
    build = F.build, paint = F.paint, room = F.room, leave = F.leave }
