-- UI/FavorFrame.lua — WoW Forever: Crafting's Favor tab. The Waylaid Crates by what each
-- Merchant's Favor costs this character, ready ones first, and on the second chip the Craftsman's
-- Writs it has not handed in, by what a point of reputation costs. Under the list stand the picked
-- row's crate or writ, each thing that fills it (a click takes that one), what it pays, and Shop
-- this, which puts both halves on the player's own shopping list and opens it.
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

-- The most crates the number box takes: past what a player fills in one errand.
local MOST_CRATES = 200
local LINE, PRESS_GAP = 20, 8

-- The tab's state: the chip it stands on, the row picked under each, and for the picked row the
-- thing it is to be filled with (nil: the one counted), the number in the box (nil: as many as are
-- held) and what the last press said. `shown` is the picked row as the last paint drew it, with
-- its number and thing.
local F = { kind = "crate", picked = {} }

local TEXT = {
    crate = function() return label("CRAFT_FAVOR_CRATE", "Crate") end,
    writ = function() return label("CRAFT_FAVOR_WRIT", "Writ") end,
    ready = function() return label("CRAFT_FAVOR_READY", "Ready") end,
    changed = function() return label("CRAFT_FAVOR_CHANGED", "Changed") end,
    none = function() return label("WAYLAID_NONE_LISTED", "None listed") end,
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

-- Narrowing drops the writ's rank, then the status; the cost and the age that dates it stay.
local COLUMNS = {
    crate = {
        { key = "name", titleKey = "CRAFT_FAVOR_CRATE", titleFallback = "Crate", flex = true, min = 130,
            cell = "item", sortable = true },
        { key = "status", titleId = "STATUS", width = 140, cell = "text", priority = 3 },
        { key = "age", titleKey = "CRAFT_COL_AGE", titleFallback = "Age", width = 116, cell = "text",
            priority = 2, color = "text.mid", required = true },
        { key = "each", titleKey = "CRAFT_FAVOR_EACH", titleFallback = "Per Favor", cell = "money",
            priority = 2, required = true },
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
            priority = 2, required = true },
    },
}
-- The same with no Status, for a paint that has nothing to say of any row.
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

-- A crate's name past the client's "Waylaid Crate: ", opened on a capital: in every language the
-- kind stands before a colon.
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
-- character, changed.
local function statusOf(self, row, figures)
    if row.agrees == false then return TEXT.changed(), 6 end
    if row.doneBy ~= nil and (row.above or row.ready == 0) then return TEXT.doneBy(row.doneBy), 5 end
    if row.above then return TEXT.level(row.level), 4 end
    if row.ready > 0 then
        if row.ready == 1 then return TEXT.ready(), 1 end
        return TEXT.ready() .. BBB.JoinSeparator() .. row.ready, 1 - row.ready / 1000
    end
    -- Listed far over its worth, a half is no more to be had, but it is listed.
    if figures and not row.had then return row.unlisted and TEXT.none() or nil, 3 end
    local cost, i = row.cost, row.pick
    local lacking = cost.quantity[i] - cost.have[i]
    -- A writ's row is named for its item: only what is half held says what is missing.
    if row.kind == "writ" and row.held == 0 and cost.have[i] == 0 then return nil, 2 end
    if lacking > 0 then return TEXT.short(lacking, itemName(self, cost.item[i])), 2 end
    -- All of it held, but in the mail, the bank or a locked stack: nothing is short.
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
                elseif key == "each" then
                    -- A row with a half nobody sells has no cost: the muted mark.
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

    -- A crate is found by its own name or by anything that fills it, a writ by its item or its own.
    function provider:setFilter(text)
        return self.cache:FilterIndex(self.index, #self.rows, "name", text, function(ordinal)
            return self.rows[ordinal].find
        end)
    end

    -- On a row's hover, under the client's own tooltip: why a crate is no longer counted, else the
    -- row's status where its column gave way to the figures.
    function provider:hoverLines(id, _, write)
        local row = self:RowFor(id)
        if row == nil then return end
        if row.agrees == false then
            write:Text(F.changedText())
        elseif row.status ~= nil and call(F.list, "ColumnShown", "status") ~= true then
            write:Text(row.status)
        end
    end

    function provider:Fill(self_, rows)
        self.rows = rows
        self.cache:InvalidateAll()
        local said = false
        for i, row in ipairs(rows) do
            local oldest = row.each ~= nil and self_:FavorOldest(row) or nil
            local status, order = statusOf(self_, row, rows.figures)
            said = said or status ~= nil
            row.status, row.statusOrder = status, order
            row.stamp = oldest and self_:CraftFigureStamp(oldest) or nil
            local names = { itemName(self_, row.id) }
            for k = 1, row.cost.n do names[k + 1] = itemName(self_, row.cost.item[k]) end
            row.find = table.concat(names, "\n")
            F.kit.memoCell(self.cache, i, "name", F.kit.safeName(rowName(self_, row)))
            F.kit.memoCell(self.cache, i, "status", status)
            F.kit.memoCell(self.cache, i, "age", oldest and self_:CraftFigureAgeText(oldest) or nil)
            if kind == "writ" then
                F.kit.memoCell(self.cache, i, "rank", TEXT.rank[row.rank] and TEXT.rank[row.rank]())
            end
            self.index[i] = i
        end
        for i = #rows + 1, #self.index do self.index[i] = nil end
        self.columns = F.kit.listColumns(self_, said and columns or STATELESS[kind], rows.figures == true,
            self.cache, #rows)
    end

    return provider
end

-- ── What fills the picked row ───────────────────────────────────────────────

-- A line's first word says how it goes with the others: the crate, "with" one thing "or" another.
local FILL_COLUMNS = {
    { key = "word", width = 26, cell = "text", color = "text.mid",
        sample = function(measure)
            local with, either = TEXT.with(), TEXT.either()
            return measure(with) > measure(either) and with or either
        end },
    -- As wide as the names and their marks now: the age, which the item's own hover says too, gives
    -- way before a mark is cut.
    { key = "name", flex = true, min = 260, cell = "item",
        floorSample = function(measure) return F.widestName(measure) end },
    { key = "held", width = 44, cell = "text", justify = "RIGHT",
        sample = function() return F.widestHeld or "" end },
    { key = "age", width = 116, cell = "text", priority = 2, color = "text.mid" },
    { key = "cost", cell = "money", figures = function() return F.mostCopper or 0 end },
}

-- What the picked row takes at the number in the box, one line each, the crate or writ first: how
-- many of it are held, and what the rest costs.
local function newFills()
    local provider = { columns = FILL_COLUMNS, cache = UI.RowCache(FILL_COLUMNS), items = {}, costs = {} }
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
        for _, key in ipairs({ "word", "held", "age" }) do
            if cells[key] then cells[key]:SetUntrusted(self.cache:Get(i, key)) end
        end
        if cells.cost then F.kit.bindMoney(cells.cost, self.costs[i]) end
    end
    return provider
end

function F.widestName(measure)
    local widest, most = nil, 0
    for i = 1, #F.fills.items do
        local name = F.fills.cache:Get(i, "name")
        local width = type(name) == "string" and measure(name) or 0
        if width > most then widest, most = name, width end
    end
    return widest
end

-- What the crate's (`goods` false) or the goods' lines cost: a sum, false where nobody lists one
-- of them, nil where nothing prices one.
local function sumOf(lines, goods)
    local total = 0
    for _, line in ipairs(lines) do
        if line.goods == goods then
            if not line.cost then return line.cost end
            total = total + line.cost
        end
    end
    return total
end

-- Line `i` of what the picked row takes: `need` of `item`, whose rest costs `copper` at `figure`:
-- nothing, 0, where another thing or what it is made from is held in its place. No amount and no
-- word of a price without `figures`.
local function fillLine(self, i, word, item, name, need, holds, copper, figure, figures)
    local provider, memoCell = F.fills, F.kit.memoCell
    local held, age, shown = math.min(need, holds(item)), nil, nil
    if held < need and figures then
        if copper == 0 then
            if figure and figure.basis == "made" then name = self:FavorBasisText(name, "made") end
        elseif copper then
            age, shown = self:CraftFigureAgeText(figure), copper
            if figure.basis ~= "made" then name = self:FavorBasisText(name, figure.basis) end
        else
            age, shown = copper == false and TEXT.none() or nil, false
        end
    end
    provider.items[i], provider.costs[i] = item, shown
    local count = ("%d / %d"):format(held, need)
    if #count > #F.widestHeld then F.widestHeld = count end
    if (shown or 0) > F.mostCopper then F.mostCopper = shown end
    memoCell(provider.cache, i, "word", word)
    memoCell(provider.cache, i, "name", F.kit.safeName(name))
    memoCell(provider.cache, i, "held", count)
    memoCell(provider.cache, i, "age", age)
end

-- Fills the list of what `row` takes `times` times, and answers what Shop this would buy with the
-- thing at place `pick`, and whether amounts may be drawn: they were in the list (`figures`), and no
-- price source closed since.
local function fillThings(self, row, times, pick, memo, carried, figures)
    local cost, bought = row.cost, {}
    F.fills.items, F.fills.costs, F.widestHeld, F.mostCopper = {}, {}, "", 0
    F.fills.cache:InvalidateAll()
    for i = 1, cost.n do
        -- The thing counted with no click of the player's gives way to what else fills them.
        local place = (i ~= pick or F.place ~= nil) and i or nil
        bought[i] = { self:FavorShopLines(row, times, place, memo, carried) }
    end
    figures = figures and self:CraftQuotesUsable(memo)
    -- Held for this row: what another errand on the list takes is not.
    local own = bought[1][3] or bought[cost.n][3]
    local function holds(item) return own and (own[item] or 0) or row.holds(item) end
    fillLine(self, 1, nil, row.id, TEXT[row.kind](), times, holds, sumOf(bought[1][1], false), cost.own, figures)
    -- What fills a crate the game changed is not known: its own line stands alone.
    if row.agrees == false then return {}, figures end
    for i = 1, cost.n do
        local item = cost.item[i]
        local name, lines, figure = itemName(self, item), bought[i][1], bought[i][2]
        if figures and i == cost.mark then name = BBB.FormatLabel("WAYLAID_CHEAPEST", "%s · cheapest", name) end
        fillLine(self, i + 1, i == 1 and TEXT.with() or TEXT.either(), item, name,
            cost.quantity[i] * times, holds, sumOf(lines, true), figure, figures)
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

-- How many of the things stand at once: all of them while the list over them keeps LIST_ROWS rows
-- and its head, else as many as leave it those, never under two; the rest scroll.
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
    -- What it pays; for a crate also where it is handed in, with the press that leads there.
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
            -- Its rows with it: the list follows its frame's size only a frame later.
            if height > 0 then call(self.things, "SetListSize", nil, height) end
        end
        setShown(self.things, height > 0)
        return self.stack:Reflow()
    end
    setShown(panel, false)
    return panel
end

-- What `times` crates pay, with where they are handed in, longest first: the zone gives way, then
-- the place.
local function paysForms(self, row, times, camp)
    local cost = row.cost
    if cost.pays == nil then return {} end
    local favor, coins = grouped(cost.pays * times), cost.coins and self:FavorCoins(cost.coins * times)
    local pay = coins and BBB.FormatLabel("CRAFT_FAVOR_PAYS_COINS", "Pays %s Merchant's Favor and %s", favor,
        coins) or BBB.FormatLabel("CRAFT_FAVOR_PAYS", "Pays %s Merchant's Favor", favor)
    local forms = {}
    for form = 1, camp and 2 or 0 do
        local where = self:PlaceWhereText(camp, form)
        if where ~= nil then
            forms[#forms + 1] = camp.near and BBB.FormatLabel("CRAFT_FAVOR_PAYS_NEAR", "%s near %s", pay, where)
                or BBB.FormatLabel("CRAFT_FAVOR_PAYS_AT", "%s at %s", pay, where)
        end
    end
    forms[#forms + 1] = pay
    return forms
end

-- What each rank's writs pay, the picked writ's in full ink; where the line cannot hold all
-- three, that writ's alone.
local function rankForms(self, row)
    local said, own = {}, nil
    for rank = 1, #TEXT.rank do
        local pays = self:FavorRankPays(rank)
        local coins = pays and pays.coins and self:FavorCoins(pays.coins) or nil
        if coins ~= nil then
            local text = BBB.FormatLabel("CRAFT_FAVOR_RANK_PAYS", "%s: %d reputation, up to %s",
                TEXT.rank[rank](), pays.reputation, coins)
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

-- The line's words in the longest form it holds beside the press, or why the trip was refused.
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

-- Another row starts with its own thing and number, and with nothing said.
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
    -- A detail taller than the last leaves the list shorter: the row picked at its foot stays seen.
    call(F.list, "RevealId", id)
end

-- The things are the crate's alternatives: a click takes one, and none on the crate itself.
function F.pickThing(list)
    if F.painting or F.shown == nil then return end
    local place = (F.fills:indexOfId(list:Selection()[1]) or 0) - 1
    if place == F.shown.pick then return end
    if place >= 1 then F.place, F.said = place, nil end
    F.repaint()
end

-- A number being typed counts at once; an empty or impossible one leaves the last, and letting the
-- box go settles on what it then shows.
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
    -- The chips stand beside the tabs; where the search box needs that room, on this row.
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

--- The width the chips take of the tab row's `room` beside the search box, whose one word needs
--- `floor`: none where they stand on a row of their own.
function F.room(room, floor)
    if F.chips == nil then return 0 end
    local need = F.chips:Width() + PRESS_GAP
    local beside = room - need >= floor
    F.placeChips(beside)
    return beside and need or 0
end

-- ── One paint ───────────────────────────────────────────────────────────────

-- The client's text of a crate can load after its name: the tab is painted again half a second
-- after the client says tooltip data arrived, and only while a crate waits for it.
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

-- Why Shop this is refused for the picked row, as a locale key and its sentence, or nil.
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

-- Set off from the total it follows, as the Materials tab's is.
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
    local pick = F.place or row.pick
    F.shown = { row = row, times = times, pick = pick }
    panel.title:SetUntrusted(row.kind == "writ" and itemName(self, row.id) or crateName(self, row.id))
    PANE.prompt(panel.title, false)
    PANE.headItem(panel, row.id)
    local bought, priced = fillThings(self, row, times, pick, memo, carried, figures)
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
    -- A number still being typed stands, but never for another row than it was typed for.
    if F.boxed ~= row.id or call(F.stepper.box, "HasFocus") ~= true then F.stepper:SetValue(times, true) end
    F.boxed = row.id
    paintBar(self, row, bought, priced)
end

-- Crafting.lua's paint of its tabs: `shown` where this one is on screen, `carried` its reading of
-- the bags. Answers the banner, the title row's counts and whether a figure was drawn.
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
    -- A thing newly picked is on screen where not all of them are.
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

-- The section left: nothing the last press said stands when it opens again, and the pick is taken
-- anew at the top of the list.
function F.leave()
    awaitText(false)
    F.picked, F.shown, F.revealed = {}, nil, nil
    F.choose(nil)
end

-- ── The presses ─────────────────────────────────────────────────────────────

-- The player's own list `listId` on the Shopping page, on the first of `lines` it holds; at an
-- open auction house that line is read at once, as its own Search press would. False where the
-- player hid the page.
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
    -- A number still being typed is taken first, as pressing Enter would.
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

-- Where the crates are handed in: a trip handed to Ferryman, or the game's own map pin.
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

--- Opens the tab for `missing` more Merchant's Favor: on the crate that pays it cheapest, the box at
--- how many it takes. Answers whether it did.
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
