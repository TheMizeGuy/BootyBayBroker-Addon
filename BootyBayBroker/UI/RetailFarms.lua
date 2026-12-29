-- The Retail Farm routes page. A ranking never spans two kinds, professions, brackets or resets.
local _, BBB = ...
local model = BBB._retailFarmModel
BBB._retailFarmModel = nil
if not model then return end

local UI, label, plain = BBB.UI, BBB.LocaleLabel, BBB.PlainValue
local V = { group = 1 }
local SEP
local KIND = {
    mining = function() return label("FARMS_KIND_MINING", "Mining") end,
    herbalism = function() return label("FARMS_KIND_HERBALISM", "Herbalism") end,
    combined = function() return label("RF_MIXED", "Herbs and ore") end,
    skinning = function() return label("RF_SKIN", "Skinning") end,
    fishing = function() return label("RF_FISH", "Fishing") end,
    kill = function() return label("FARMS_KIND_KILLS", "Kills") end,
    dungeon = function() return label("RF_DUNGEON", "Solo dungeon") end,
    raid = function() return label("RF_RAID", "Solo raid") end,
}
local RESET = {
    daily = function() return label("RF_DAILY", "Daily reset") end,
    weekly = function() return label("RF_WEEKLY", "Weekly reset") end,
    repeatable = function() return label("RF_REPEAT", "Repeatable") end,
}

local function safe(value)
    value = plain(value)
    if type(value) == "string" and #value <= 200 and value ~= "" and not value:find("[%c|]") then return value end
end

local function itemName(id)
    return safe(UI.ItemName(id, V.names)) or BBB.FormatLabel("FARMS_ITEM_UNREAD", "Item %d", id)
end

local function where(row)
    local name
    if row.run then
        if not safe(BBB.ClientCall(_G.GetRealZoneText, 65535)) then
            name = safe(BBB.ClientCall(_G.GetRealZoneText, row.map))
        end
    else
        local api = plain(rawget(_G, "C_Map"))
        local info = type(api) == "table" and plain(BBB.ClientCall(api.GetMapInfo, row.map))
        if type(info) == "table" then name = safe(info.name) end
    end
    return name or label("FARMS_ZONE_UNREAD", "Unnamed zone") .. " #" .. row.map
end

local function icon(id)
    if not id then return UI.Theme.icon("gold") end
    local api = plain(rawget(_G, "C_Item"))
    if type(api) == "table" then
        local value = plain(BBB.ClientCall(api.GetItemIconByID, id))
        if type(value) == "number" or type(value) == "string" then return value end
    end
end

local function reward(item)
    if not item.id then return label("FARMS_ROW_COIN", "Coin") end
    local text = itemName(item.id)
    if not item.variant then return BBB:CraftQualityReagentName(item.id, text) end
    local level, quality, a, b = item.variant:match("^g:%d+:(%d+):(%d):(%d+):(%d+)$")
    text = text .. SEP .. label("HOUSE_UP_ITEM_LEVEL", "Item level") .. " " .. level
    if quality ~= "0" then text = text .. SEP .. BBB.FormatLabel("CRAFT_QUALITY_RANK", "Quality %d", tonumber(quality)) end
    if a ~= "0" or b ~= "0" then text = text .. SEP .. "#" .. a .. "/#" .. b end
    return text
end

local function span(low, high)
    if low == high then return tostring(low) end
    return BBB.FormatLabel("FARMS_BAND", "%d–%d", low, high)
end

local function skill(p)
    local api = plain(rawget(_G, "C_TradeSkillUI"))
    local info = p.line and type(api) == "table" and plain(BBB.ClientCall(api.GetProfessionInfoBySkillLineID, p.line))
    local title = type(info) == "table" and plain(info.professionID) == p.line and safe(info.professionName)
        or (p.line and KIND[p.method]() .. " #" .. p.line or KIND[p.method]())
    local rank = p.low and span(p.low, p.high) or label("RF_ALL_SKILL", "All skills")
    local tool = p.tool == nil and label("RF_ALL_TOOL", "All tools")
        or p.tool == 0 and label("RF_NONE", "No tool") or itemName(p.tool)
    return title .. " " .. rank .. SEP .. tool
end

local function groupName(row)
    local expansion = safe(rawget(_G, "EXPANSION_NAME" .. row.expansion))
        or BBB.FormatLabel("RF_EXPANSION", "Expansion %d", row.expansion)
    local level = row.low == row.high and BBB.FormatLabel("FARMS_NEEDS_LEVEL", "Level %d", row.low)
        or BBB.FormatLabel("FARMS_LEVELS", "Levels %s", span(row.low, row.high))
    if row.first and not row.second then return skill(row.first) .. SEP .. level .. SEP .. expansion end
    local text = KIND[row.kind]() .. SEP .. expansion .. SEP .. level
    if row.run then
        local difficulty = safe(BBB.ClientCall(_G.GetDifficultyInfo, row.difficulty))
            or BBB.FormatLabel("RF_DIFFICULTY", "Difficulty %d", row.difficulty)
        return text .. SEP .. difficulty .. SEP .. RESET[row.reset]()
    end
    if row.first then text = text .. SEP .. skill(row.first) end
    if row.second then text = text .. SEP .. skill(row.second) end
    return text
end

local function units(milli)
    if not milli then return "" end
    local decimal = label("UI_DASH_DECIMAL_MARK", ".")
    if milli == 0 then return "<0" .. decimal .. "001" end
    local fraction = milli % 1000
    local whole = ("%.0f"):format((milli - fraction) / 1000)
    if fraction == 0 then return whole end
    return whole .. decimal .. ("%03d"):format(fraction):gsub("0+$", "")
end

local function duration(seconds)
    return BBB.AgeSpanText(seconds, { ticking = true }) or BBB.DurationUnitText("second", seconds)
end

local function sample(row)
    return BBB.FormatLabel("RF_SAMPLE", "%d runs on %d days", row.runs, row.days)
end

local function basis(item)
    if item.basis == "vendor" then return label("FARMS_SOURCE_VENDOR", "vendor") end
    if item.basis == "gear" then return label("DIFF_FIELD_REALM", "Realm") end
    if item.basis == "commodity" then return label("RF_REGION", "Region") end
    return ""
end

local function leading(row)
    local top
    for _, item in ipairs(row.items) do
        if not top or item.copper > top.copper then top = item end
    end
    return top
end

local function gold(run)
    if run then return label("RF_RUN", "Gold per run") end
    return label("FARMS_COL_GOLD_RUNS", "Gold an hour")
end

local function paid(copper)
    return BBB:FormatMoneyIcons(copper) or BBB.GroupDigits(("%.0f"):format(copper))
        .. label("MONEY_COPPER_SYMBOL", "c")
end

local function provider(rewards, run)
    local p = { rows = {}, max = 0, hoverHeadKeys = { name = true } }
    local name = { key = "name", cell = "glyph", flex = true, min = 112, cut = "middle", sortable = false }
    local amount = { key = "gold", cell = "moneyMark", figures = function() return p.max end,
        lower = function() return 19999 end, sortable = false }
    if rewards then
        name.titleKey, name.titleFallback = "UI_COL_ITEM", "Item"
        amount.titleKey, amount.titleFallback = "FARMS_COL_ITEM_GOLD", "Gold"
        p.columns = { name,
            { key = "basis", titleKey = "AUC_COL_SOURCE", titleFallback = "Price from",
                cell = "text", width = 100, dropOrder = 1, sortable = false },
            { key = "units", titleKey = "FARMS_COL_COUNT", titleFallback = "Count",
                cell = "text", width = 80, justify = "RIGHT", sortable = false }, amount }
    else
        name.titleKey, name.titleFallback = "FARMS_COL_FARM", "Farm"
        if run then amount.titleKey, amount.titleFallback = "RF_RUN", "Gold per run"
        else amount.titleKey, amount.titleFallback = "FARMS_COL_GOLD_RUNS", "Gold an hour" end
        p.columns = { name,
            { key = "lead", titleKey = "FARMS_COL_LEAD", titleFallback = "Main drop",
                cell = "glyph", width = 172, cut = "middle", dropOrder = 1, sortable = false },
            { key = "runs", titleKey = "RF_RUNS", titleFallback = "Runs",
                cell = "text", width = 64, justify = "RIGHT", dropOrder = 2, sortable = false },
            amount }
    end
    p.cache = UI.RowCache(p.columns)
    function p:count() return #self.rows end
    function p:idFor(i) return self.rows[i] and i end
    function p:indexOfId(i) return self.rows[i] and i end
    function p:fill(rows)
        self.cache:InvalidateAll()
        self.rows, self.max = rows, 0
        for _, row in ipairs(rows) do self.max = math.max(self.max, row.total or row.copper) end
    end
    function p:bind(frame, i)
        local row, cells = self.rows[i], frame.cells
        if not row or not cells then return end
        local text = rewards and reward(row) or where(row)
        self.cache:Set(i, "name", text)
        if cells.name then
            if rewards then cells.name:SetIcon(icon(row.id))
            else
                local glyph = row.run and "kindKill" or row.kind == "herbalism" and "kindHerb"
                    or row.kind == "mining" and "navRoutes" or row.kind == "kill" and "kindKill" or "kindRoute"
                cells.name:SetGlyph(glyph)
            end
            cells.name:SetUntrusted(text)
        end
        if cells.gold then cells.gold:BindFigure(row.total or row.copper, nil, row.partial and "?" or nil) end
        if rewards then
            if cells.basis then cells.basis:SetUntrusted(basis(row)) end
            if cells.units then cells.units:SetUntrusted(units(row.units)) end
        else
            if cells.runs then cells.runs:SetUntrusted(tostring(row.runs)) end
            if cells.lead then
                local lead = leading(row)
                cells.lead:SetIcon(icon(lead and lead.id))
                cells.lead:SetUntrusted(lead and reward(lead) or label("FARMS_ROW_COIN", "Coin"))
            end
        end
    end
    function p:hoverItem(i)
        local row = self.rows[i]
        if not row or not model.current() then return end
        local item = rewards and row or leading(row)
        return item and item.id
    end
    function p:hoverHead(i) return self.cache:Get(i, "name") end
    function p:hoverLines(i, _, write)
        local row = self.rows[i]
        if not row or not model.current() then return end
        if rewards then
            if row.variant then write:Text(self.cache:Get(i, "name")) end
            if row.id then write:Text("#" .. row.id .. SEP .. basis(row) .. SEP .. units(row.units)) end
            write:Pair(gold(run), paid(row.copper))
        else
            if row.items[1] then write:Head(self.cache:Get(i, "name")) end
            write:Text(groupName(row))
            write:Text(sample(row) .. SEP .. duration(row.elapsed))
            write:Pair(gold(run), paid(row.total))
            write:Pair(label("RF_MIDDLE", "Middle 50%"), paid(row.lower) .. " – " .. paid(row.upper))
            if row.run then
                write:Text(label("FARMS_DUNGEON_TIP", "Measured from players who farm it alone. Your class may not manage it."))
            end
            if row.partial then write:Text(label("FARMS_MARK_UNPRICED_TIP", "Some drops have no price here.")) end
        end
        write:Text(label("RF_NET", "Estimates after auction fees."))
    end
    return p
end

local function shown(frame, on)
    if on then frame:Show() else frame:Hide() end
end

local function mapState()
    local c = V.c
    if not c then return end
    for _, press in ipairs({ c.map, c.pin }) do
        if model.locked() then press:SetReason("CMD_SYNC_COMBAT", "Not while you're in combat.")
        else press:SetReason(nil) end
    end
end

local function coordinates(point)
    local x, y = math.floor(point / 10000), point % 10000
    local decimal = label("UI_DASH_DECIMAL_MARK", ".")
    return math.floor(x / 100) .. decimal .. "5, " .. math.floor(y / 100) .. decimal .. "5"
end

local function mark()
    local c, points = V.c, V.points
    if not points then return end
    c.pin:SetUntrusted(BBB.FormatLabel("RF_PIN", "Pin %d/%d", V.stop, #points))
    c.position:SetUntrusted(coordinates(points[V.stop]))
    c.detail:SetUntrusted(V.head)
end

local function loopDistance(path)
    return BBB.FormatLabel("TRAVEL_YARDS", "%s yd", BBB.GroupDigits(tostring(path.distance)))
end

local function selectPath(id)
    local c, path = V.c, V.paths[id]
    if not path then return end
    V.path, V.points, V.stop = id, path.points, 1
    if path.distance then c.path:SetUntrusted(BBB.FormatLabel("RF_LOOP", "Loop · %s", loopDistance(path))) end
    V.adjusting = true
    c.step:SetRange(1, #V.points)
    c.step:SetValue(1, true)
    V.adjusting = nil
    mark()
end

local function pin()
    if not V.row or not V.points or not BBB:FarmsOn() or model.locked() then return end
    if not model.current() then return V.refresh() end
    local point = V.points[V.stop]
    if not model.pin(V.row, point) then
        V.c.detail:SetUntrusted(BBB.FormatLabel("TRAVEL_PIN_REFUSED", "No map pin here: %s", coordinates(point)))
        return
    end
    V.stop = V.stop % #V.points + 1
    V.c.step:SetValue(V.stop, true)
    mark()
end

local function openMap()
    if not V.row or not BBB:FarmsOn() or model.locked() then return end
    if not model.current() then return V.refresh() end
    local opened = model.open(V.row)
    V.c.detail:SetUntrusted(opened and V.head or label("RF_NO_MAP", "This map could not be opened."))
end

local function flight(path)
    local count = BBB.FormatLabel("FARM_ROUTE_SPOTS", "%d spots", #path.points)
    if not path.distance then return count end
    local yards = loopDistance(path)
    local text = BBB.FormatLabel("RF_LOOP", "Loop · %s", count) .. SEP .. yards
    if path.seconds > 0 then text = text .. SEP .. BBB.FormatLabel("RF_FLY", "%s flying", duration(path.seconds)) end
    return text
end

local function paths(doc, row)
    local c, zone = V.c, not row.run and doc.zones[row.map]
    local places = zone and zone.places[row.kind]
    local has = places and #places > 0
    V.points, V.paths, V.path, V.stop = nil, {}, nil, nil
    c.path:Close()
    shown(c.track, has)
    shown(c.pin, has)
    shown(c.map, not row.run)
    if not has then return end
    local options = {}
    local function add(id, path)
        if path then
            V.paths[id] = path
            options[#options + 1] = { id = id, untrusted = flight(path) }
        end
    end
    local routes = zone.routes[row.kind]
    for _, id in ipairs({ "tight", "medium", "wide" }) do add(id, routes[id]) end
    add("spots", { points = places })
    c.path:SetItems(options, options[1].id)
    selectPath(options[1].id)
end

local function resize()
    local c = V.c
    if not c or V.sizing then return end
    V.sizing = true
    local height = plain(c:GetHeight()) or 0
    local rows = c.list:Provider() and c.list:Provider():count() or 1
    local visible = math.max(3, math.floor((height - 180) / 40))
    c.listSpec.height = 22 + 20 * math.min(visible, math.max(1, rows))
    c.stack:Reflow()
    V.sizing = nil
end

local function detail()
    local c, doc = V.c, model.current()
    if not doc or not V.open or not BBB:FarmsOn() then return end
    local row = c.list:Provider().rows[V.pick]
    if not row then return end
    local head = where(row) .. SEP .. sample(row)
    if row.run then
        head = head .. SEP .. BBB.FormatLabel("RF_CLEAR", "%s per run", duration(row.seconds))
    end
    if row.partial then head = head .. SEP .. label("RF_PARTIAL", "Partial estimate") end
    V.head = head
    c.detail:SetUntrusted(head)
    c.detail:ClearAllPoints()
    c.detail:SetPoint("LEFT", c.band, "LEFT", 0, 0)
    if row.run then c.detail:SetPoint("RIGHT", c.band, "RIGHT", 0, 0)
    else c.detail:SetPoint("RIGHT", c.map, "LEFT", -8, 0) end
    if V.row ~= row then
        V.row = row
        paths(doc, row)
    end
    mapState()
    local drops = {}
    if row.coin > 0 then drops[1] = { copper = row.coin } end
    for _, item in ipairs(row.items) do drops[#drops + 1] = item end
    local p = V.rewards[row.run]
    p:fill(drops)
    c.items:SetProvider(p)
    resize()
end

local function gives(row, id)
    if not id then return true end
    for _, item in ipairs(row.items) do if item.id == id then return true end end
    return false
end

local function groups(doc)
    local current, choices, selected
    choices = {}
    for i, group in ipairs(doc.groups) do
        local rows = {}
        for _, row in ipairs(group.rows) do
            if gives(row, V.item) then rows[#rows + 1] = row end
        end
        if rows[1] then
            choices[#choices + 1] = { id = i, untrusted = groupName(rows[1]) }
            if not current or V.group == i then current, selected = rows, i end
        end
    end
    V.group = selected
    V.c.group:SetItems(choices, selected)
    return current
end

local function meta()
    local doc = model.current()
    if not doc or not BBB:FarmsOn() then return end
    local age = BBB:AgeSinceText(doc.generated)
    if not age then return end
    return doc.region .. SEP .. doc.patch .. SEP .. BBB.FormatLabel("RF_STAMP", "Estimates updated %s", age)
end

local function empty(off)
    local c = V.c
    V.row, V.points, V.paths, V.pick, V.item = nil, nil, nil, nil, nil
    c.group:Close()
    c.path:Close()
    c.group:SetItems({})
    c.path:SetItems({})
    for _, frame in ipairs({ c.controls, c.clear, c.list, c.band, c.track, c.pin, c.map, c.items }) do frame:Hide() end
    for _, providers in ipairs({ V.ranks, V.rewards }) do
        for _, p in pairs(providers) do p:fill({}) end
    end
    if c.list:Provider() then c.list:SetProvider(c.list:Provider()) end
    if c.items:Provider() then c.items:SetProvider(c.items:Provider()) end
    c.header:SetMeta(nil)
    c.message:SetUntrusted(off and label("FARMS_SWITCHED_OFF", "Farms are off.") or label("FARMS_NO_FARMS", "No farm data."))
    c.message:Show()
    shown(c.enable, off)
    c.state:Show()
    resize()
end

local function tick()
    V.armed = false
    if not V.open then return end
    if not model.current() or not BBB:FarmsOn() then return V.refresh() end
    local age = meta()
    if age ~= V.age then V.age = age V.c.header:SetMeta(meta) end
    V.armed = BBB.ClientAfter(1, tick)
end

local function fill()
    local c, doc = V.c, model.current()
    if not doc or not BBB:FarmsOn() then return empty(doc ~= nil) end
    local rows = groups(doc)
    if not rows then return empty(false) end
    c.state:Hide()
    c.enable:Hide()
    c.controls:Show()
    c.list:Show()
    c.band:Show()
    c.items:Show()
    V.age = meta()
    c.header:SetMeta(meta)
    shown(c.clear, V.item)
    c.group:ClearAllPoints()
    c.group:SetPoint("LEFT", c.controls, "LEFT", 0, 0)
    if V.item then
        c.group:SetPoint("RIGHT", c.clear, "LEFT", -6, 0)
        c.clear:SetUntrusted(BBB.FormatLabel("UI_LEDGER_FILTER_CHIP", "%s ×", itemName(V.item)))
        local width = plain(c.clear:FitWidth())
        c.clear:SetWidth(type(width) == "number" and math.min(170, width) or 170)
    else
        c.group:SetPoint("RIGHT", c.controls, "RIGHT", 0, 0)
    end
    local p = V.ranks[rows[1].run]
    p:fill(rows)
    c.list:SetProvider(p)
    if not rows[V.pick] then
        V.pick = 1
        c.list:ScrollTo(1)
    end
    c.list:SetSelection({ V.pick })
    detail()
    if not V.armed then V.armed = BBB.ClientAfter(1, tick) end
end

function V.refresh()
    if not V.c or not V.open or V.painting then return true end
    V.painting = true
    local ok, err = pcall(fill)
    V.painting = false
    if not ok then
        empty(false)
        BBB.ClientFault(err)
    end
    return true
end

function V.names()
    if not V.open or V.waiting then return end
    V.waiting = BBB.ClientAfter(0.15, function()
        V.waiting = nil
        V.refresh()
    end)
end

local function build(c)
    V.c = c
    V.ranks = { [false] = provider(false, false), [true] = provider(false, true) }
    V.rewards = { [false] = provider(true, false), [true] = provider(true, true) }
    local stack = UI.Stack(c, { gap = "sm", point = {
        { "TOPLEFT", c, "TOPLEFT", 0, 0 }, { "BOTTOMRIGHT", c, "BOTTOMRIGHT", 0, 0 } } })
    c.stack = stack
    local host = stack:Host()
    c.header = UI.SectionHeader(host, { titleResolver = function() return UI.SectionLabel("routes") end })
    stack:Add(c.header, { measure = true })
    c.state = UI.Frame(host, { height = 26 })
    c.enable = UI.Button(c.state, { key = "FARMS_TURN_ON", fallback = "Turn on", fit = true,
        kind = "primary", height = 24, point = { "RIGHT", c.state, "RIGHT", 0, 0 },
        onClick = function() BBB:SetPreference("farms", true) end })
    c.message = UI.Label(c.state, { color = "text.mid",
        point = { { "LEFT", c.state, "LEFT", 0, 0 }, { "RIGHT", c.enable, "LEFT", -10, 0 } } })
    stack:Add(c.state, { height = 26 })
    c.controls = UI.Frame(host, { height = 24 })
    c.clear = UI.Button(c.controls, { key = "FARMS_SHOW_ALL", fallback = "Show all", height = 24, width = 170,
        point = { "RIGHT", c.controls, "RIGHT", 0, 0 },
        onClick = function()
            V.item, V.pick = nil, nil
            V.refresh()
        end })
    UI.AttachTooltip(c.clear, { bodyFn = function()
        return label("FARMS_SHOW_ALL_FARMS", "Show all farms")
    end })
    c.group = UI.Dropdown(c.controls, { dynamic = true, height = 24, popupWidth = 490,
        onSelect = function(id)
            V.group, V.pick = id, nil
            V.refresh()
        end })
    UI.AttachTooltip(c.group, { bodyFn = function()
        return V.row and groupName(V.row) or nil
    end })
    stack:Add(c.controls, { height = 24 })
    c.list = UI.List(host, { sectionId = "routes", selectionMode = "single", itemHover = "bare",
        keepsPick = function() return true end,
        onSelectionChanged = function(list)
            if V.painting or not V.open then return end
            V.pick = list:Selection()[1] or 1
            detail()
        end })
    c.listSpec = { height = 82 }
    stack:Add(c.list, c.listSpec)
    c.band = UI.Frame(host, { height = 24 })
    c.map = UI.Button(c.band, { key = "RF_MAP", fallback = "Open map", fit = true, height = 23,
        point = { "RIGHT", c.band, "RIGHT", 0, 0 }, onClick = openMap })
    c.detail = UI.Label(c.band, { color = "text.head", font = "body" })
    stack:Add(c.band, { height = 24 })
    c.track = UI.Frame(host, { height = 24 })
    c.pin = UI.Button(c.track, { key = "TRAVEL_PIN", fallback = "Map pin", height = 24, kind = "primary",
        width = 112, point = { "RIGHT", c.track, "RIGHT", 0, 0 }, onClick = pin })
    c.step = UI.Stepper(c.track, { min = 1, max = 1, value = 1, width = 88, height = 24,
        point = { "RIGHT", c.pin, "LEFT", -6, 0 },
        onChange = function(value)
            if V.adjusting or not V.points then return end
            V.stop = value
            mark()
        end })
    c.position = UI.Label(c.track, { width = 80, font = "num", justify = "CENTER",
        point = { "RIGHT", c.step, "LEFT", -6, 0 } })
    c.path = UI.Dropdown(c.track, { dynamic = true, height = 24, popupWidth = 360,
        point = { { "LEFT", c.track, "LEFT", 0, 0 }, { "RIGHT", c.position, "LEFT", -6, 0 } },
        onSelect = selectPath })
    UI.AttachTooltip(c.pin, { bodyFn = function()
        return label("RF_PIN_HINT", "Moves your map pin to this spot, then selects the next one.")
    end })
    stack:Add(c.track, { height = 24 })
    c.items = UI.List(host, { sectionId = "routes", selectionMode = "none", itemHover = "bare",
        headerOpensUp = true })
    stack:Add(c.items, { fill = true, min = 42 })
    c:HookScript("OnSizeChanged", resize)
    c:RegisterEvent("PLAYER_REGEN_DISABLED")
    c:RegisterEvent("PLAYER_REGEN_ENABLED")
    c:SetScript("OnEvent", mapState)
    return true
end

local function on()
    return BBB:Preference("farms") ~= false
end

local function offered()
    return model.current() ~= nil
end

local function lead(_, id)
    local doc = model.current()
    return doc ~= nil and on() and UI.SectionReachable("routes") and doc.gives[plain(id)] == true
end

local function show(_, id)
    if not lead(BBB, id) then return false end
    V.item, V.pick = id, nil
    if UI.ShowSection("routes") == true then return true end
    V.item = nil
    return false
end

local entry = {
    build = build,
    navLive = true,
    navShown = function() return offered() and on() end,
    activate = function()
        V.open = true
        return V.refresh()
    end,
    refresh = V.refresh,
    deactivate = function()
        V.open, V.item, V.pick = false, nil, nil
        if V.c then
            V.c.group:Close()
            V.c.path:Close()
        end
        return true
    end,
}

function model.ready()
    SEP = BBB.JoinSeparator()
    if not UI.RegisterSection("routes", entry) then return end
    BBB.FarmsPageOffered, BBB.FarmsOn = offered, on
    BBB.FarmsLeadTo, BBB.FarmsShowItem = lead, show
    BBB:OnPreferenceChanged(function(id)
        if id == "farms" then
            UI.SectionRowArrived("routes")
            V.refresh()
        end
    end)
    local function checkDocument()
        if V.open and not model.current() then V.refresh() end
    end
    BBB:RegisterPriceSourcesListener(checkDocument)
    BBB:RegisterScanSnapshotListener(checkDocument)
    UI.SectionRowArrived("routes")
end
