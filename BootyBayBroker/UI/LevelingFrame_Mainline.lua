-- Retail's Leveling tab. A route uses priced recipes. Known also shows those missing a price.
local _, BBB = ...
local tab = { id = "leveling", key = "UI_NAV_LEVELING", fallback = "Leveling" }

local UI, label = BBB.UI, BBB.LocaleLabel
local F = { mode = "route" }

local function show(region, on)
    if on then region:Show() else region:Hide() end
end

local function title() return label("UI_NAV_LEVELING", "Leveling") end
local function chance() return label("CRAFT_LEVEL_COL_CHANCE", "Chance") end
local function first() return label("CRAFT_RANK_FIRST", "First craft") end

local function span(a, b)
    return BBB.FormatLabel("CRAFT_LEVEL_SPAN", "%d – %d", a, b)
end

local function band(row)
    local text = BBB.FormatLabel("CRAFT_LEARN_BAND", "Yellow at %d · grey at %d", row.yellow, row.grey)
    return row.first and first() .. BBB.JoinSeparator() .. text or text
end

local function widest(key)
    return function(measure)
        local most, best = -1, ""
        for _, item in ipairs(F.provider.items) do
            local text = item[key]
            local width = text and measure(text) or -1
            if width > most then most, best = width, text end
        end
        return best
    end
end

local NAME = { key = "name", cell = "item", titleKey = "UI_COL_RECIPE", titleFallback = "Recipe",
    flex = true, min = 92, want = widest("name"), floorSample = widest("name"), sortable = false }
local EACH = { key = "each", cell = "money", titleKey = "CRAFT_COL_COST", titleFallback = "Cost each",
    figures = function() return F.provider.largest end, sortable = false }
local SKILL = { key = "skill", cell = "text", titleKey = "CRAFT_LEVEL_COL_SKILL", titleFallback = "Skill",
    width = 60, sample = widest("skill"), sortable = false }
local ROUTE = { SKILL, NAME,
    { key = "count", cell = "text", titleKey = "CRAFT_LEVEL_COL_CRAFTS", titleFallback = "Crafts",
        width = 54, sample = widest("count"), justify = "RIGHT", sortable = false },
    EACH,
    { key = "sum", cell = "money", titleKey = "CRAFT_LEVEL_COL_COST", titleFallback = "Cost",
        figures = function() return F.provider.highest end, dropOrder = 1, yields = "words", sortable = false },
}
local KNOWN = { NAME, SKILL,
    { key = "gain", cell = "text", titleKey = "CRAFT_RANK_GAIN", titleFallback = "Gain",
        width = 42, sample = widest("gain"), justify = "RIGHT", sortable = false },
    { key = "bonus", cell = "text", titleId = "STATUS",
        width = 70, sample = widest("bonus"), dropOrder = 1, yields = "words", sortable = false },
    EACH,
}

local function provider(columns)
    local p = { columns = columns, cache = UI.RowCache(columns), items = {}, byId = {}, largest = 0, highest = 0 }
    function p:count() return #self.items end
    function p:idFor(i) return self.items[i] and self.items[i].id end
    function p:indexOfId(id) return self.byId[id] end
    function p:bind(frame, i)
        local item, cells = self.items[i], frame.cells
        if not item or not cells then return end
        F.kit.bindItem(cells.name, item.row.item, self.cache:Get(i, "name"))
        for _, col in ipairs(columns) do
            local cell, key = cells[col.key], col.key
            if cell and key ~= "name" then
                if col.cell == "money" then
                    F.kit.bindMoney(cell, item[key] or false)
                else
                    cell:SetUntrusted(self.cache:Get(i, key))
                end
            end
        end
    end
    function p:hoverLines(id, _, write)
        local item = self.items[self.byId[id]]
        if not item then return end
        write:Text(band(item.row))
        if item.sum and not F.pane.list:ColumnShown("sum") then
            write:Pair(label("CRAFT_LEVEL_COL_COST", "Cost"), BBB:FormatMoneyIcons(item.sum))
        end
        if item.count and not item.sum then write:Text(F.chanceHint()) end
        local sums = item.row.sums
        if not sums then return end
        write:Text(label("CRAFT_COL_MATS_ALL", "Materials"))
        for _, part in ipairs(sums.parts) do
            local name = F.kit.safeName(BBB.PlainValue(BBB:CraftItemName(part.pricedId)))
            name = BBB:CraftQualityReagentName(part.pricedId, name)
            local n = part.qty * (item.crafts or 1)
            local amount = BBB.FormatLabel("CRAFT_OVERLAY_PART_UNPRICED", "%d × %s",
                n, name or label("CRAFT_ITEM_PENDING", "loading…"))
            write:Pair(amount, BBB:FormatMoneyIcons(n * part.figure.copper))
        end
        write:Age(BBB:CraftOldestText(sums, true))
    end
    function p:fill(guide)
        self.items, self.byId, self.largest, self.highest = {}, {}, 0, 0
        self.cache:InvalidateAll()
        local route = columns == ROUTE
        for i, entry in ipairs(route and guide.steps or guide.rows) do
            local row = route and entry.row or entry
            local item = { id = row.key, row = row, name = F.kit.safeName(row.name), each = row.cost }
            if route then
                item.id = row.key .. ":" .. entry.from
                item.crafts = entry.crafts
                item.count = entry.crafts and tostring(entry.crafts) or chance()
                item.sum, item.skill = entry.cost, span(entry.from, entry.to)
                self.highest = math.max(self.highest, entry.cost or 0)
            else
                item.skill = span(guide.tier.skill, math.min(row.grey, guide.tier.cap))
                item.gain = row.orange and "+" .. row.points or chance()
                item.bonus = row.first and first() or nil
            end
            for _, col in ipairs(columns) do
                if col.cell ~= "money" then F.kit.memoCell(self.cache, i, col.key, item[col.key]) end
            end
            self.items[i], self.byId[item.id] = item, i
            self.largest = math.max(self.largest, row.cost or 0)
        end
    end
    return p
end

function F.chanceHint()
    return label("CRAFT_RANK_CHANCE", "Skill gains vary. Only the cost per attempt is known.")
end

local function emptyTitle()
    local guide = F.guide
    if not guide or not guide.tier then return title() end
    if guide.tier.skill == guide.tier.cap then return label("CRAFT_LEVEL_AT_CAP_TITLE", "Nothing left to level") end
    if guide.complete and F.mode == "route" then return label("UI_DASH_GOAL_REACHED", "Goal reached") end
    if #guide.rows > 0 then return label("CRAFT_LEVEL_NO_PRICES_TITLE", "No prices for a route yet") end
    return label("CRAFT_RANK_EMPTY", "No repeatable skill gains found")
end

local function emptyReason()
    local guide = F.guide
    if not guide or not guide.tier then
        return label("CRAFT_RANK_WINDOW", "Open one of your crafting professions to see your learned recipes.")
    end
    if guide.complete then return guide.tier.name end
    if #guide.rows > 0 then
        return label("CRAFT_RANK_COMPARE", "Select Known to compare recipes without prices.")
    end
    return guide.tier.name
end

local function selected()
    local p = F.provider
    return p.items[p.byId[F.pick]]
end

local function pick(id)
    F.pick = id
    local item = selected()
    F.pane.open:SetShown(item ~= nil)
    local text = item and band(item.row) or nil
    F.pane.detail:SetUntrusted(F.mode == "known" and text or nil)
    F.pane.band:SetUntrusted(F.mode == "route" and text or nil)
end

local function open()
    local item = selected()
    if item and not tab.model.open(F.guide.tier, item.row) then F.kit.repaint() end
end

local function controls(pane, kit)
    local bar = UI.Frame(pane:Host(), { height = kit.tabHeight })
    pane.controls = bar
    pane.mode = UI.ChipGroup(bar, { height = kit.tabHeight, selected = F.mode,
        point = { "RIGHT", bar, "RIGHT", 0, 0 },
        chips = {
            { id = "route", key = "CRAFT_RANK_ROUTE", fallback = "Route" },
            { id = "known", key = "CRAFT_LEARN_KNOWN", fallback = "Known" },
        },
        onSelect = function(id)
            F.mode, F.pick = id, nil
            kit.repaint()
        end })
    pane.tier = UI.Dropdown(bar, { dynamic = true, height = kit.tabHeight, popupWidth = 360,
        point = { { "LEFT", bar, "LEFT", 0, 0 }, { "RIGHT", pane.mode, "LEFT", -8, 0 } },
        onSelect = function(id)
            F.id, F.goal, F.pick = id, nil, nil
            kit.repaint()
        end })
    pane:Add(bar, { height = kit.tabHeight, gap = "sm" })
    for _, event in ipairs({ "TRADE_SKILL_CLOSE", "TRADE_SKILL_LIST_UPDATE", "SKILL_LINES_CHANGED",
        "PLAYER_REGEN_DISABLED" }) do
        pcall(pane.RegisterEvent, pane, event)
    end
    pane:SetScript("OnEvent", function()
        if BBB.PlainValue(pane:IsVisible()) == true then kit.repaint() end
    end)
end

local function footer(pane, kit)
    local line = UI.Frame(pane:Host(), { height = 20 })
    pane.bandRow = line
    pane.band = UI.Label(line, { font = "small", color = "text.mid",
        point = { { "LEFT", line, "LEFT", 0, 0 }, { "RIGHT", line, "RIGHT", 0, 0 } } })
    pane:Add(line, { height = 20, gap = "xs" })
    local bar = UI.Frame(pane:Host(), { height = 24 })
    pane.actions = bar
    pane.goalLabel = UI.Label(bar, { key = "CRAFT_RANK_TARGET", fallback = "Goal", color = "text.mid",
        point = { "LEFT", bar, "LEFT", 0, 0 } })
    pane.goal = UI.Stepper(bar, { value = 1, min = 1, max = 300, width = 100, height = 24, fit = true,
        point = { "LEFT", pane.goalLabel, "RIGHT", 6, 0 },
        onChange = function(n)
            if F.painting then return end
            F.goal, F.pick = n, nil
            kit.repaint()
        end })
    pane.open = UI.Button(bar, { key = "CRAFT_RANK_OPEN", fallback = "Open recipe",
        kind = "primary", fit = true, height = 24, point = { "RIGHT", bar, "RIGHT", 0, 0 }, onClick = open })
    pane.sumLabel = UI.Label(bar, { key = "SHOP_COL_TOTAL", fallback = "Total", color = "text.mid",
        point = { "LEFT", pane.goal, "RIGHT", 16, 0 } })
    pane.sum = UI.MoneyText(bar, { mode = "table", justify = "LEFT",
        point = { { "LEFT", pane.sumLabel, "RIGHT", 6, 0 }, { "RIGHT", pane.open, "LEFT", -8, 0 } } })
    pane.detail = UI.Label(bar, { font = "small", color = "text.mid",
        point = { { "LEFT", bar, "LEFT", 0, 0 }, { "RIGHT", pane.open, "LEFT", -8, 0 } } })
    pane:Add(bar, { height = 24, gap = "sm" })
end

local function build(pane, kit)
    F.pane, F.kit = pane, kit
    F.route, F.known = provider(ROUTE), provider(KNOWN)
    controls(pane, kit)
    pane.list = UI.List(pane:Host(), { sectionId = kit.sectionId, stateFill = true, headerOpensUp = true,
        keepsPick = function() return true end,
        onSelectionChanged = function(list)
            if not F.painting then pick(list:Selection()[1]) end
        end,
        onActivate = open,
        emptyState = { titleResolver = emptyTitle, becauseResolver = emptyReason },
    })
    pane:Add(pane.list, { fill = true, min = kit.listMin, gap = "sm" })
    footer(pane, kit)
    return pane.list
end

local function sameLines(before, after)
    if not before or #before ~= #after then return false end
    for i, line in ipairs(before) do
        if line.id ~= after[i].id or line.name ~= after[i].name then return false end
    end
    return true
end

local function paint(self, shown)
    local pane = F.pane
    if not shown then
        pane.tier:Close()
        return
    end
    local guide = tab.model.guide(F.id, F.goal)
    local tier, before = guide.tier, F.guide
    F.guide, F.painting = guide, true
    F.id, F.goal = tier and tier.id, guide.goal
    if not sameLines(before and before.tiers, guide.tiers) then
        local options = {}
        for i, line in ipairs(guide.tiers) do options[i] = { id = line.id, untrusted = line.name } end
        pane.tier:SetItems(options, F.id)
    elseif F.id then
        pane.tier:Select(F.id, true)
    end
    pane.controls:SetShown(tier ~= nil)
    pane.mode:SetShown(guide.goal ~= nil)
    local route = F.mode == "route"
    F.provider = route and F.route or F.known
    F.provider:fill(guide)
    pane.list:SetProvider(F.provider)
    if not selected() then F.pick = F.provider:idFor(1) end
    pane.list:SetSelection({ F.pick })
    pick(F.pick)
    pane.bandRow:SetShown(route and F.pick ~= nil)
    pane.actions:SetShown(#F.provider.items > 0 or (route and guide.complete == true))
    show(pane.goalLabel, route)
    pane.goal:SetShown(route)
    if guide.goal then
        local low, high = pane.goal:Range()
        local start = guide.complete and tier.skill or tier.skill + 1
        if low ~= start or high ~= tier.cap then pane.goal:SetRange(start, tier.cap) end
        if pane.goal:GetValue() ~= guide.goal then pane.goal:SetValue(guide.goal, true) end
    end
    show(pane.detail, not route)
    show(pane.sumLabel, route and guide.total ~= nil)
    pane.sum:SetCopper(route and guide.total or nil)
    show(pane.sum, route and guide.total ~= nil)
    F.painting = nil
    if not tier then return end
    local text
    if #F.provider.items > 0 and route then
        if guide.reached < guide.goal then
            text = BBB.FormatLabel("CRAFT_RANK_LIMIT", "Known recipes with prices only reach skill %d.", guide.reached)
        elseif not guide.total then
            text = F.chanceHint()
        end
    elseif #guide.rows > 0 and not guide.rows[1].cost and not (route and guide.complete) then
        text = guide.priced and BBB.FormatLabel("CRAFT_LEVEL_NOTHING_BARE",
            "No recipe from %d has a price for every material yet.", tier.skill) or self:CraftNoFiguresText()
    end
    local skill = BBB.FormatLabel("CRAFT_LEVEL_SKILL", "%s / %s", tostring(tier.skill), tostring(tier.cap))
    return text, label("CRAFT_LEVEL_COL_SKILL", "Skill") .. " " .. skill, #guide.rows > 0 and guide.rows[1].cost ~= nil
end

local function leave()
    F.pick, F.id, F.goal = nil, nil, nil
    F.pane.tier:Close()
end

local function offered()
    local api = BBB.PlainValue(rawget(_G, "C_TradeSkillUI"))
    return type(api) == "table" and type(api.GetChildProfessionInfo) == "function"
end

tab.title, tab.build, tab.paint, tab.leave, tab.offered = title, build, paint, leave, offered
BBB._retailLevelingTab = tab
