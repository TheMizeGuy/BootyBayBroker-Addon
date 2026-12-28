-- UI/CooldownsFrame.lua — Retail and WoW Forever: Crafting's Cooldowns tab, one list of every craft that
-- cools down for 20 hours or more of every one of the player's characters: the craft, whose it is,
-- "Ready" or the time left, whether what it takes is at hand, and what one earns. A click on a craft of
-- the character played opens its recipe; a right-click on any row hides the craft or mutes the
-- character. Cooldowns.lua works out every row and does what the presses ask, and hands the tab this
-- file leaves on BBB._cooldownsPane to Crafting.lua, which lends it its place and its repaints. This
-- file reads no price, makes nothing and stores nothing.
local _, BBB = ...

BBB.UI = BBB.UI or {}
local UI = BBB.UI
local label = BBB.LocaleLabel

-- The file's private functions and its state: `model` Cooldowns.lua's, `kit` Crafting.lua's, `rows`
-- those of the last paint, `said` why the last Hide was refused.
local F = { TAB = "cooldowns", rows = {} }

function F.call(object, method, ...)
    if type(object) ~= "table" or type(object[method]) ~= "function" then return nil end
    local ok, result = pcall(object[method], object, ...)
    if not ok then return nil end
    return result
end

F.TEXT = {
    tab = function() return label("CRAFT_TAB_COOLDOWNS", "Cooldowns") end,
    count = function(n) return BBB.FormatLabel("CRAFT_TAB_COOLDOWNS_COUNT", "Cooldowns (%d)", n) end,
    ready = function() return label("CRAFT_COOLDOWN_READY", "Ready") end,
    bags = function() return label("CRAFT_LEARN_HELD", "In your bags") end,
    bank = function() return label("CRAFT_COOLDOWNS_BANK", "In your bank") end,
    held = function() return label("CRAFT_COOLDOWNS_HELD", "Has them") end,
    muted = function(name) return BBB.FormatLabel("CRAFT_COOLDOWNS_MUTED", "%s · muted", name) end,
    shares = function(names) return BBB.FormatLabel("CRAFT_COOLDOWNS_SHARES", "Shares its cooldown with %s.", names) end,
    hide = function() return label("CRAFT_COOLDOWNS_HIDE", "Hide this craft") end,
    hideHint = function() return label("CRAFT_COOLDOWNS_HIDE_HINT", "Also hides it on the Recipes tab.") end,
    hideHintOther = function(name)
        return BBB.FormatLabel("CRAFT_COOLDOWNS_HIDE_HINT_OTHER", "Also hides it on %s's Recipes tab.", name)
    end,
    mute = function(name) return BBB.FormatLabel("CRAFT_COOLDOWNS_MUTE", "Mute %s", name) end,
    unmute = function(name) return BBB.FormatLabel("CRAFT_COOLDOWNS_UNMUTE", "Unmute %s", name) end,
    menu = function() return label("CRAFT_COOLDOWNS_RIGHT_CLICK", "Right-click to hide or mute.") end,
}

-- ── What each cell says ─────────────────────────────────────────────────────

-- How long ago a character set aside for that was last played, or nil.
function F.ago(row) return row.quiet and not row.muted and BBB:AgeSinceText(row.seen) or nil end

-- Whose it is; one set aside says why: muted, or how long ago it was last played.
function F.who(row)
    if row.muted then return F.TEXT.muted(row.character) end
    local ago = F.ago(row)
    return ago and row.character .. BBB.JoinSeparator() .. ago or row.character
end

function F.when(row)
    if row.resource and row.ready then return label("CRAFT_RESOURCE_FULL", "Full") end
    if row.resource and not row.readyAt then return nil end
    if row.ready then return F.TEXT.ready() end
    local now = BBB:ServerNow()
    return type(now) == "number" and BBB.AgeSpanText(math.max(60, row.readyAt - now), { units = 2 }) or nil
end

function F.mats(row)
    if row.resource then return row.resource.amount end
    if row.mats ~= nil then return F.TEXT[row.mats]() end
    if row.held then return F.TEXT.held() end
    return row.short
end

F.SAYS = { name = function(row) return row.itemName end, who = F.who, when = F.when, mats = F.mats,
    age = function(row) return row.age end }

-- The widest a column's cells draw over the rows shown, or over those `takes` answers true for.
function F.widest(key, takes)
    return function(measure)
        local best, most = "", -1
        for _, row in ipairs(F.rows) do
            local width = row.cells[key] and (takes == nil or takes(row)) and measure(row.cells[key]) or -1
            if width > most then best, most = row.cells[key], width end
        end
        return best
    end
end

function F.most()
    local most = 0
    for _, row in ipairs(F.rows) do most = math.max(most, math.abs(row.profit or 0)) end
    return most
end

-- Where the materials lie is never cut; what is missing may be, and the row's hover says it whole.
function F.placed(row) return row.short == nil end

-- A narrow list gives up the age first, for a whole name too, then the materials: the row's hover then
-- says them.
F.COLUMNS = {
    { key = "name", titleId = "ITEM", cell = "item", flex = true, min = 96, sortable = false,
        floorSample = F.widest("name"), want = F.widest("name") },
    { key = "who", titleKey = "UI_DASH_COL_CHARACTER", titleFallback = "Character", cell = "text",
        width = 60, sample = F.widest("who"), sortable = false },
    { key = "when", titleKey = "CRAFT_COOLDOWN", titleFallback = "Cooldown", cell = "text", width = 60,
        sample = F.widest("when"), sortable = false },
    { key = "mats", titleKey = "CRAFT_COL_MATS_ALL", titleFallback = "Materials", cell = "text", width = 60,
        maxWidth = 260, minWidth = 90, sample = F.widest("mats"), floorSample = F.widest("mats", F.placed),
        dropOrder = 2, sortable = false },
    { key = "age", titleKey = "CRAFT_COL_AGE", titleFallback = "Age", cell = "text", width = 40,
        sample = F.widest("age"), dropOrder = 1, yields = "words", color = "text.mid", sortable = false },
    { key = "profit", titleKey = "CRAFT_COL_PROFIT", titleFallback = "Profit each", cell = "money",
        figures = F.most, sortable = false },
}

function F.columns(rows)
    local hasCraft, hasCurrency = false, false
    for _, row in ipairs(rows) do
        hasCraft, hasCurrency = hasCraft or row.resource == nil, hasCurrency or row.resource ~= nil
    end
    if not hasCurrency then return F.COLUMNS end
    local columns = {}
    for i, column in ipairs(F.COLUMNS) do
        if column.key == "mats" or column.key == "name" then
            local copy = column.key == "mats"
                and { titleKey = "CRAFT_RESOURCE_AMOUNT", titleFallback = "Stock" }
                or { titleKey = "CRAFT_RESOURCE_NAME", titleFallback = "Craft or resource" }
            for k, v in pairs(column) do
                if k ~= "titleId" and copy[k] == nil then copy[k] = v end
            end
            columns[i] = copy
        elseif hasCraft or (column.key ~= "profit" and column.key ~= "age") then
            columns[i] = column
        end
    end
    return columns
end

-- ── The list ────────────────────────────────────────────────────────────────

function F.makeProvider()
    local provider = { columns = F.COLUMNS, cache = UI.RowCache(F.COLUMNS) }
    function provider:count() return #F.rows end
    function provider:idFor(i) return F.rows[i] and F.rows[i].id or nil end
    function provider:indexOfId(id)
        for i, row in ipairs(F.rows) do
            if row.id == id then return i end
        end
        return nil
    end

    -- A row set aside is grey throughout; cells are pooled, so every bind says each one's ink.
    function provider:bind(frame, i)
        local row, cells = F.rows[i], frame.cells
        if row == nil or cells == nil then return end
        for _, column in ipairs(F.COLUMNS) do
            local key, cell = column.key, cells[column.key]
            if cell ~= nil and key == "name" then
                F.kit.bindItem(cell, row.itemId, self.cache:Get(i, key))
                F.call(cell, "SetMuted", row.quiet)
            elseif cell ~= nil then
                F.call(cell, "SetInk", row.quiet and "text.low" or column.color or "text.hi")
                if key == "profit" then
                    F.kit.bindMoney(cell, row.profit or false)
                else
                    cell:SetUntrusted(self.cache:Get(i, key))
                end
            end
        end
    end

    -- All that is missing where the row names one of several, or when another character's goods were seen,
    -- what a dropped column would have said, what an age beside a name dates, the crafts that cool down
    -- with this one, and what a right-click is for.
    function provider:hoverLines(id, _, write)
        local row = F.rows[self:indexOfId(id) or 0]
        if row == nil then return end
        -- The list itself says a cell it cut: what the cell says is said here only where the column went.
        local cell = row.cells.mats
        local said = row.lacks or cell
        if said == cell and F.call(F.list, "ColumnShown", "mats") == true then said = nil end
        local seen = row.held and row.heldAt ~= nil and BBB:AgeSinceText(row.heldAt) or nil
        if seen ~= nil then
            write:Pair(label("CRAFT_COL_MATS_ALL", "Materials"), F.TEXT.held() .. BBB.JoinSeparator()
                .. BBB.FormatLabel("TOOLTIP_SEEN_AGED", "seen %s", seen))
        elseif said ~= nil then
            write:Text(UI.OpenOnCapital(said))
        end
        local ago = seen == nil and F.ago(row) or nil
        if ago ~= nil then write:Pair(label("UI_DASH_COL_SEEN", "Last seen"), ago) end
        if row.profit ~= nil then
            local dated = row.ageSaid or F.call(F.list, "ColumnShown", "age") ~= true and row.age or nil
            if dated ~= nil then write:Pair(label("CRAFT_COL_PROFIT", "Profit each"), dated) end
        end
        if #row.others > 0 then write:Text(F.TEXT.shares(table.concat(row.others, ", "))) end
        if row.resource and row.resource.at then
            write:Pair(label("UI_DASH_COL_SEEN", "Last seen"), BBB:AgeSinceText(row.resource.at))
        end
        if row.hides and not row.muted then write:Text(F.TEXT.menu()) end
    end

    function provider:Fill()
        self.cache:InvalidateAll()
        for i, row in ipairs(F.rows) do
            for key, words in pairs(row.cells) do F.kit.memoCell(self.cache, i, key, words) end
        end
    end
    return provider
end

-- ── The presses ─────────────────────────────────────────────────────────────

function F.rowOf(id)
    for _, row in ipairs(F.rows) do
        if row.id == id then return row end
    end
    return nil
end

function F.onClick(id)
    local row = F.rowOf(id)
    if row ~= nil then F.model.open(row) end
end

-- The menu a right-click opens where the pointer is, over that row as it was drawn.
function F.onContext(id)
    local row = F.rowOf(id)
    if row == nil or type(UI.Menu) ~= "function" then return end
    local entries = {}
    if row.hides then
        local function hint() return (row.self and F.TEXT.hideHint or F.TEXT.hideHintOther)(row.character) end
        entries[1] = { text = F.TEXT.hide, hint = hint, onPress = function()
            local done, why = F.model.hide(row)
            F.said = not done and type(why) == "string" and why or nil
            F.kit.repaint()
        end }
    end
    entries[#entries + 1] = { text = (row.muted and F.TEXT.unmute or F.TEXT.mute)(row.character),
        onPress = function()
            F.model.mute(row, not row.muted)
            F.kit.repaint()
        end }
    F.menu = F.menu or UI.Menu(F.list, {})
    F.menu:Open(entries)
end

-- ── The tab ─────────────────────────────────────────────────────────────────

-- The caption, and the widest it reads: the tab keeps that width, so no other tab moves as one ends.
function F.caption()
    return (F.over or 0) > 0 and F.TEXT.count(F.over) or F.TEXT.tab()
end

function F.build(pane, kit)
    F.pane, F.kit, F.menu, F.provider = pane, kit, nil, F.makeProvider()
    pane.list = UI.List(pane:Host(), { sectionId = kit.sectionId, emptyState = {}, stateFill = true,
        headerOpensUp = true, selectionMode = "none", onRowPress = F.onClick, onContext = F.onContext })
    F.list = pane.list
    pane:Add(pane.list, { fill = true, min = kit.listMin })
    F.call(kit.tabs, "SetTabWords", F.TAB, F.caption, function() return F.TEXT.count(99) end)
    return pane.list
end

--- Whether the tab stands in the bar; asked at every paint of the section.
function F.offered()
    local stands, over = F.model.state()
    if over ~= F.over then
        F.over = over
        F.call(F.kit and F.kit.tabs, "SetTabWords", F.TAB, F.caption)
    end
    return stands
end

-- When a time on the rows next reads differently, and the time now: a time left goes by the hour from a day
-- up and by the minute under one (F.when), how long ago a character was played by the day.
function F.turn(rows)
    local now, soonest = BBB:ServerNow(), nil
    if type(now) ~= "number" then return nil end
    local function by(at)
        if at ~= nil and (soonest == nil or at < soonest) then soonest = at end
    end
    for _, row in ipairs(rows) do
        local left = row.readyAt and not row.ready and row.readyAt - now or 0
        -- The last two minutes read "1 m" until the end, which Cooldowns.lua tells of.
        if left >= 120 then by(now + left % (left >= 86400 and 3600 or 60) + 1) end
        if F.ago(row) ~= nil then by(BBB:ScanAgeChangesAt(row.seen)) end
    end
    return soonest, now
end

-- Nothing announces that time passes, so a paint in sight times one repaint for that moment, and the
-- repaint the next.
function F.follow(rows)
    local at, now = F.turn(rows)
    if at == nil or (F.wait ~= nil and F.wait.at > now and F.wait.at <= at) then return end
    local wait = { at = at }
    -- The server's clock counts whole seconds, hence half a one more.
    F.wait = BBB.ClientAfter(at - now + 0.5, function()
        if F.wait ~= wait then return end
        F.wait = nil
        if F.call(F.pane, "IsVisible") == true then F.moved() end
    end) and wait or nil
end

-- Crafting.lua's paint of its tabs: `shown` where this one is on screen, `carried` its reading of the
-- bags. Answers the banner, the title row's counts (none) and whether a figure was drawn.
function F.paint(self, shown, carried)
    if not shown then
        F.said = nil
        return nil
    end
    local rows, waits = F.model.rows(carried)
    local figures, asks, priced = false, false, false
    for _, row in ipairs(rows) do
        row.cells = {}
        for key, says in pairs(F.SAYS) do row.cells[key] = says(row) end
        row.cells.name = F.kit.safeName(row.itemName)
        figures = figures or row.profit ~= nil
        asks, priced = asks or row.priced ~= nil, priced or row.priced == true
    end
    F.rows = rows
    F.provider.columns = F.columns(rows)
    F.provider:Fill()
    F.list:SetProvider(F.provider)
    F.follow(rows)
    -- Another character's goods are read a moment after the login: asked again once, not waited on.
    if waits and not F.asked then
        F.asked = BBB.ClientAfter(1, function()
            F.asked = nil
            F.moved()
        end) or nil
    end
    -- A craft nobody lists is a dash in its own row, no word against the prices held.
    local banner = F.said or (asks and not priced and self:CraftNoFiguresText()) or nil
    return banner, nil, figures
end

-- What is kept, or a name a row waited for, moved: one repaint on the next frame, where the section was
-- ever built.
function F.moved()
    if F.kit ~= nil then F.kit.repaint() end
end

function F.leave()
    F.said = nil
    F.call(F.menu, "Close")
end

BBB._cooldownsPane = { id = F.TAB, key = "CRAFT_TAB_COOLDOWNS", fallback = "Cooldowns", title = F.TEXT.tab,
    build = F.build, paint = F.paint, leave = F.leave, offered = F.offered,
    bind = function(model)
        F.model = model
        return F.moved
    end }
