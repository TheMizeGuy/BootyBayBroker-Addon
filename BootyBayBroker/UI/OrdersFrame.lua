-- Crafting's Retail Orders tab. All the orders and their figures come from CraftOrders.lua.
local _, BBB = ...
local UI, label = BBB.UI, BBB.LocaleLabel
local F = {}

local function title() return label("CRAFT_TAB_ORDERS", "Orders") end

local TYPES = {
    [0] = "PROFESSIONS_CRAFTER_ORDER_TAB_PUBLIC", "PROFESSIONS_CRAFTER_ORDER_TAB_GUILD",
    "PROFESSIONS_CRAFTER_ORDER_TAB_PERSONAL", "PROFESSIONS_CRAFTER_ORDER_TAB_NPC",
}

local function widest(key)
    return function(measure)
        local most, text = 0, ""
        for _, row in ipairs(F.rows) do
            local words = row.cells[key]
            local width = words and measure(words) or 0
            if width > most then most, text = width, words end
        end
        return text
    end
end

local function figures(key)
    return function()
        local most = 0
        for _, row in ipairs(F.rows) do most = math.max(most, math.abs(row[key] or 0)) end
        return most
    end
end

local ITEM = { key = "name", titleId = "ITEM", cell = "item", flex = true, min = 270,
    want = widest("name"), floorSample = widest("name") }
local ORDERS = {
    ITEM,
    { key = "reward", titleKey = "CRAFT_ORDERS_REWARDS", titleFallback = "Rewards", cell = "text",
        width = 100, maxWidth = 260, sample = widest("reward"), dropOrder = 2 },
    { key = "left", titleKey = "UI_COL_TIME_LEFT", titleFallback = "Time left", cell = "text",
        width = 66, sample = widest("left"), dropOrder = 1, yields = "words" },
    { key = "net", titleKey = "CRAFT_ORDERS_NET", titleFallback = "After fee", cell = "money",
        figures = figures("net"), dropOrder = 3 },
    { key = "cost", titleKey = "SHOP_COL_COST", titleFallback = "Cost", cell = "money",
        figures = figures("cost"), dropOrder = 4 },
    { key = "profit", titleKey = "CRAFT_FIGURE_PROFIT", titleFallback = "Profit", cell = "money",
        figures = figures("profit") },
}
local NO_REWARDS = { ITEM, ORDERS[3], ORDERS[4], ORDERS[5], ORDERS[6] }
local GROUPS = {
    ITEM,
    { key = "group", titleKey = "CRAFT_TAB_ORDERS", titleFallback = "Orders", cell = "text",
        width = 56, sample = widest("group") },
    { key = "average", titleKey = "CRAFT_ORDERS_AVG", titleFallback = "Avg. tip", cell = "money",
        figures = figures("average"), dropOrder = 1 },
    { key = "tip", titleKey = "CRAFT_ORDERS_TOP", titleFallback = "Top tip", cell = "money",
        figures = figures("tip") },
}

local function counted(qty, text)
    return BBB.FormatLabel("CRAFT_OVERLAY_PART_UNPRICED", "%d × %s", qty, text)
end

local function describe(row)
    local name = F.kit.safeName(BBB:CraftReagentName(row))
    if row.minimum and row.minimum > 1 then
        name = name .. BBB.JoinSeparator() .. BBB.FormatLabel("CRAFT_ORDERS_QUALITY", "Quality %d", row.minimum)
    end
    row.cells = { name = name, group = row.group and tostring(row.group) or nil }
    if row.group then
        row.find = name
        return
    end
    row.cells.left = BBB.AgeSpanText(row.left, { units = 2 }) or "< " .. BBB.DurationUnitText("minute", 1)
    local items, bonus = { name }, {}
    for i, reward in ipairs(row.rewards) do
        local text = F.kit.safeName(reward.name)
        bonus[i] = reward.count == 1 and text or counted(reward.count, text)
    end
    if #bonus > 0 then
        row.cells.reward = table.concat(bonus, BBB.JoinSeparator())
        items[#items + 1] = row.cells.reward
    end
    for _, part in ipairs(row.parts) do
        if part.tier then
            part.name = part.name .. BBB.JoinSeparator() .. BBB.FormatLabel("CRAFT_ORDERS_QUALITY", "Quality %d", part.tier)
        end
        part.text = counted(part.quantity, F.kit.safeName(part.name))
        items[#items + 1] = part.text
    end
    row.find = table.concat(items, "\n")
end

local function summary(row)
    if row.group then return label("CRAFT_ORDERS_GROUP", "Select the recipe at the table to compare orders.") end
    if row.reason == "unlearned" then
        return label("CRAFT_LEVEL_NOT_LEARNED", "Not learned")
    elseif row.reason == "recraft" then
        local reason = BBB.PlainValue(rawget(_G, "PROFESSIONS_CRAFTER_CANT_CLAIM_UNLEARNED"))
        if type(reason) == "string" and reason ~= "" then return F.kit.safeName(reason) end
    elseif row.reason == "quality" then
        return label("CRAFT_ORDERS_CHECK", "Check quality and Concentration in the order.")
    elseif row.reason == "price" then
        for _, part in ipairs(row.parts) do
            if not part.figure then
                return BBB.FormatLabel("CRAFT_LEVEL_NOTHING", "No price yet for %s.", F.kit.safeName(part.name))
            end
        end
    end
    if row.reason then return label("CRAFT_ORDERS_UNKNOWN", "Check the details in the order.") end
    if #row.parts == 0 then return label("CRAFT_ORDERS_SUPPLIED", "All materials supplied") end
    if not F.list:ColumnShown("reward") and row.cells.reward then return row.cells.reward end
    if not F.list:ColumnShown("left") then
        return label("UI_COL_TIME_LEFT", "Time left") .. " " .. row.cells.left
    end
end

local function hover(row, write)
    if row.group then
        write:Text(summary(row))
        return
    end
    if row.tip then
        write:Pair(label("CRAFT_ORDERS_TIP", "Commission"), BBB:FormatMoneyIcons(row.tip))
    end
    if row.fee then write:Pair(label("UI_LEDGER_COL_FEE", "Fee"), BBB:FormatMoneyIcons(row.fee)) end
    if not F.list:ColumnShown("net") and row.net then
        write:Pair(label("CRAFT_ORDERS_NET", "After fee"), BBB:FormatMoneyIcons(row.net))
    end
    if row.reason or #row.parts == 0 then write:Text(summary(row)) end
    if #row.parts > 0 then write:Text(label("CRAFT_COL_MATS_ALL", "Materials")) end
    for _, part in ipairs(row.parts) do
        if part.figure then
            local by = BBB:CraftFigureText(part.figure, true)
            local text = by and part.text .. BBB.JoinSeparator() .. by or part.text
            write:Pair(text, BBB:FormatMoneyIcons(part.quantity * part.figure.copper))
        else
            write:Pair(part.text, label("MARKET_ITEM_NO_PRICE", "no price"))
        end
    end
    if row.cells.reward then write:Pair(label("CRAFT_ORDERS_REWARDS", "Rewards"), row.cells.reward) end
    if not F.list:ColumnShown("left") then write:Pair(label("UI_COL_TIME_LEFT", "Time left"), row.cells.left) end
end

local function provider(columns, sort)
    local p = { columns = columns, cache = UI.RowCache(columns), index = {},
        defaultSort = { key = sort, dir = "desc" } }
    function p:count() return #self.index end
    function p:RowAt(i) return self.rows[self.index[i] or 0] end
    function p:idFor(i)
        local row = self:RowAt(i)
        return row and row.id or nil
    end
    function p:indexOfId(id)
        for i = 1, #self.index do
            if self:idFor(i) == id then return i end
        end
    end
    function p:bind(frame, i)
        local row = self:RowAt(i)
        if not row then return end
        for _, column in ipairs(columns) do
            local key, cell = column.key, frame.cells[column.key]
            if cell then
                if key == "name" then
                    F.kit.bindItem(cell, row.itemId, row.cells.name)
                elseif column.cell == "money" then
                    F.kit.bindMoney(cell, row[key] or false)
                else
                    cell:SetUntrusted(row.cells[key])
                end
            end
        end
    end
    function p:sort(key, dir)
        return self.cache:SortIndex(self.index, key, dir ~= "desc", function(i)
            return self.rows[i][key] or self.rows[i].cells[key]
        end)
    end
    function p:setFilter(text)
        if not F.painting and self.filter ~= text then F.kit.repaint() end
        self.filter = text
        return self.cache:FilterIndex(self.index, #self.rows, "name", text, function(i) return self.rows[i].find end)
    end
    function p:hoverLines(id, _, write)
        local row = self:RowAt(self:indexOfId(id) or 0)
        if row then hover(row, write) end
    end
    function p:Fill(rows)
        self.rows = rows
        self.cache:InvalidateAll()
        self.columns = columns == ORDERS and NO_REWARDS or columns
        for i, row in ipairs(rows) do
            describe(row)
            if row.cells.reward then self.columns = ORDERS end
            for key, words in pairs(row.cells) do F.kit.memoCell(self.cache, i, key, words) end
            self.index[i] = i
        end
        for i = #rows + 1, #self.index do self.index[i] = nil end
    end
    return p
end

local function selected()
    local id = F.list:Selection()[1]
    if not id then return nil end
    return F.provider:RowAt(F.provider:indexOfId(id) or 0)
end

local function supplyColumn(key)
    return function(measure)
        local text, most = "", 0
        for _, part in ipairs(F.parts or {}) do
            local value = part[key]
            local width = value and measure(value) or 0
            if width > most then text, most = value, width end
        end
        return text
    end
end

local MATERIALS = {
    { key = "name", titleKey = "CRAFT_ORDERS_NEED", titleFallback = "You supply", cell = "item",
        flex = true, min = 280, floorSample = supplyColumn("name"), want = supplyColumn("name"), sortable = false },
    { key = "quantity", titleKey = "UI_COL_QTY", titleFallback = "Qty", cell = "text",
        sample = supplyColumn("qty"), width = 42, sortable = false },
    { key = "short", titleKey = "CRAFT_COL_SHORT", titleFallback = "Short", cell = "text",
        sample = supplyColumn("missing"), width = 46, sortable = false },
    { key = "source", titleKey = "CRAFT_COL_SOURCE", titleFallback = "Source", cell = "text",
        sample = supplyColumn("source"), width = 80, color = "text.mid", dropOrder = 1, sortable = false },
    { key = "unit", titleKey = "CRAFT_COL_UNIT", titleFallback = "Each", cell = "money",
        figures = function() return F.unit end, dropOrder = 2, sortable = false },
    { key = "cost", titleKey = "SHOP_COL_COST", titleFallback = "Cost", cell = "money",
        figures = function() return F.cost end, sortable = false },
}

local function materials()
    local p = { columns = MATERIALS, cache = UI.RowCache(MATERIALS) }
    function p:count() return #F.parts end
    function p:idFor(i) return F.parts[i] and F.parts[i].itemId end
    function p:indexOfId(id)
        for i, part in ipairs(F.parts) do if part.itemId == id then return i end end
    end
    function p:bind(frame, i)
        local part, cells = F.parts[i], frame.cells
        if not part or not cells then return end
        F.kit.bindItem(cells.name, part.itemId > 0 and part.itemId or nil, self.cache:Get(i, "name"))
        cells.quantity:SetUntrusted(part.qty)
        cells.short:SetUntrusted(part.missing)
        cells.source:SetUntrusted(part.source)
        F.kit.bindMoney(cells.unit, part.unit or false)
        F.kit.bindMoney(cells.cost, part.cost or false)
    end
    function p:hoverLines(id, _, write)
        local part = F.parts[self:indexOfId(id) or 0]
        if part and part.source then write:Age(part.source) end
    end
    return p
end

local function showMaterials(row)
    local list, p = F.pane.materials, F.materials
    F.parts = row and row.parts or {}
    list:SetShown(#F.parts > 0)
    if #F.parts == 0 then return end
    F.cost, F.unit = 0, 0
    p.cache:InvalidateAll()
    for i, part in ipairs(F.parts) do
        local short = F.model.missing(part, F.carried)
        part.qty, part.missing = tostring(part.quantity), short and tostring(short) or nil
        part.unit = part.figure and part.figure.copper
        part.cost = part.unit and part.unit * part.quantity
        part.source = part.figure and BBB:CraftFigureText(part.figure, true) or nil
        F.cost, F.unit = math.max(F.cost, part.cost or 0), math.max(F.unit, part.unit or 0)
        F.kit.memoCell(p.cache, i, "name", F.kit.safeName(part.name))
    end
    list:SetProvider(p)
    local height = math.min(list:NeedHeight() or 82, UI.Theme.row("header") + 5 * UI.Theme.row("regular"))
    F.materialsSize.height = height
    list:SetListSize(nil, height)
end

local function barFor(row)
    local bar, pane = F.bar, F.pane
    bar:SetShown(row ~= nil)
    showMaterials(row)
    if not row then return end
    bar:SetPrimary(pane.open)
    local shop = #F.model.shortfall(row, F.carried) > 0 and pane.shop or nil
    bar:SetSecondary(shop)
    local tip = not row.group and row.tip and BBB:FormatChatMoney(row.tip)
    bar:SetContext({ noteResolver = function()
        local words = {}
        if row.mode ~= "detail" then words[#words + 1] = BBB.FormatLabel("CRAFT_ORDERS_ROW", "Row %d", row.position) end
        if tip then words[#words + 1] = label("CRAFT_ORDERS_TIP", "Commission") .. " " .. tip end
        words[#words + 1] = F.said or summary(row)
        return table.concat(words, BBB.JoinSeparator())
    end, noteRow = true })
end

function F.pick()
    if F.painting then return end
    F.said = nil
    local row = selected()
    barFor(row)
    F.pane:Reflow()
    if row then F.list:RevealId(row.id) end
end

function F.open()
    local row = selected()
    if row and F.model.back(row) then return end
    F.said = label("CRAFT_ORDERS_CHANGED", "The order changed. Check it again.")
    F.kit.repaint()
end

function F.shop()
    local row = selected()
    if not row then return end
    local listId, lines, why = F.model.shop(row)
    if listId then
        if F.kit.openShoppingOn(BBB, listId, lines) then return end
        F.said = BBB.FormatLabel("CRAFT_FAVOR_ON_LIST", "On your list '%s'.", BBB:CraftShopListName())
    else
        F.said = why or label("CRAFT_ORDERS_CHANGED", "The order changed. Check it again.")
    end
    F.kit.repaint()
end

local function follow()
    local now = BBB.PlainValue(BBB.ClientCall(rawget(_G, "GetTime")))
    if type(now) ~= "number" or (F.nextCheck and now < F.nextCheck) then return end
    F.nextCheck = now + 0.5
    if BBB.PlainValue(BBB.ClientCall(F.list.IsVisible, F.list)) ~= true then return end
    if F.model.changed() then
        F.said = nil
        F.kit.repaint()
    end
end

local function build(pane, kit)
    F.pane, F.kit, F.rows = pane, kit, {}
    F.groups, F.orders = provider(GROUPS, "tip"), provider(ORDERS, "profit")
    local host = pane:Host()
    pane.list = UI.List(host, {
        sectionId = kit.sectionId, search = true, searchParent = kit.tabRow,
        searchWidth = kit.searchWidth, searchPoint = { "RIGHT", kit.tabRow, "RIGHT", 0, 0 },
        stateFill = true, noMatchState = true, headerOpensUp = true,
        onSelectionChanged = F.pick, keepsPick = function() return true end,
        emptyState = {
            titleResolver = function() return label("CRAFT_ORDERS_EMPTY", "No orders in view") end,
            becauseResolver = function()
                return label("CRAFT_ORDERS_TABLE", "At a crafting table, open Crafting Orders and search.")
            end,
        },
    })
    F.list = pane.list
    pane:Add(pane.list, { fill = true, min = kit.listMin, gap = "sm" })
    pane.materials = UI.List(host, { sectionId = kit.sectionId, selectionMode = "none", headerOpensUp = true })
    F.materials, F.materialsSize = materials(), { height = 0, gap = "sm" }
    pane.materials:Hide()
    pane:Add(pane.materials, F.materialsSize)
    local bar = UI.ActionBar(host, {})
    F.bar, pane.bar = bar, bar
    pane.open = UI.Button(bar.slots.primary, { key = "CRAFT_ORDERS_VIEW", fallback = "Back to table",
        kind = "primary", width = 116, onClick = F.open })
    pane.shop = UI.Button(bar.slots.secondary, { key = "CRAFT_BOM_SHOP", fallback = "Shop this",
        kind = "secondary", width = 110, onClick = F.shop })
    pane.open:Hide()
    pane.shop:Hide()
    pane:Add(bar, { measure = true })
    kit.followBar(bar, pane)
    kit.holdPaneForm(pane, function() kit.paneForm(F.list, F.bar) end)
    F.list:HookScript("OnUpdate", follow)
    return F.list
end

local function paint(_, shown, carried)
    if not shown then
        F.said, F.nextCheck = nil, nil
        return
    end
    local rows, mode, orderType = F.model.rows()
    local p = mode == "groups" and F.groups or F.orders
    F.carried, F.rows, F.provider = carried, rows, p
    p:Fill(rows)
    F.painting = true
    F.list:SetProvider(p)
    local row = selected() or p:RowAt(1)
    F.list:SetSelection(row and { row.id } or {})
    F.painting = nil
    barFor(row)
    F.kit.paneForm(F.list, F.bar)
    F.pane:Reflow()
    local kind = orderType and BBB.PlainValue(rawget(_G, TYPES[orderType]))
    local count = #rows > 0 and tostring(#rows) or nil
    if count and type(kind) == "string" and kind ~= "" then count = kind .. BBB.JoinSeparator() .. count end
    for _, order in ipairs(rows) do
        -- Individual materials can still have a price when the order has no total.
        for _, part in ipairs(order.parts or {}) do
            if part.figure then return nil, count, true end
        end
    end
    return nil, count, false
end

BBB._ordersPane = { id = "orders", key = "CRAFT_TAB_ORDERS", fallback = "Orders", title = title,
    offered = function(self) return self:GetGameVersion() == "retail" end,
    build = build, paint = paint, leave = function() F.said = nil end,
    bind = function(model) F.model = model end }
