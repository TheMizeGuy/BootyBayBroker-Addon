-- The order of the auction dock's tabs and the tab each visit opens on, stored in the profile's
-- `dockTabs`. `order` lists every dock id, so a tab one client lacks keeps its place; `last` is
-- kept only while `open` is "last".

local _, BBB = ...

local label = BBB.LocaleLabel

local DT = {
    LAST = "last",
    DEFAULT = { "shopping", "deals", "upgrades", "watch", "auctioning", "cancel", "scan" },
    DEFAULT_OPEN = "auctioning",
    IDS = { scan = true, shopping = true, deals = true, upgrades = true, watch = true,
        auctioning = true, cancel = true },
}
BBB.DockTabs = DT

DT.TEXT = {
    group = function() return label("PREF_GROUP_DOCK_TABS", "Auction house tabs") end,
    order = function() return label("UI_SETTINGS_DOCK_TABS_ORDER", "Order") end,
    left = function() return label("UI_SETTINGS_DOCK_TABS_LEFT", "Move left") end,
    right = function() return label("UI_SETTINGS_DOCK_TABS_RIGHT", "Move right") end,
    pick = function() return label("UI_SETTINGS_DOCK_TABS_PICK", "Pick a tab first.") end,
    first = function() return label("UI_SETTINGS_DOCK_TABS_FIRST", "Already the first tab.") end,
    last = function() return label("UI_SETTINGS_DOCK_TABS_LAST", "Already the last tab.") end,
    open = function() return label("UI_SETTINGS_DOCK_TABS_OPEN", "Default tab") end,
    openLast = function() return label("UI_SETTINGS_NAV_OPEN_LAST", "Where you left it") end,
}

local function known(id) return type(id) == "string" and DT.IDS[id] == true end

local function stored()
    if type(BBB.ProfileTable) ~= "function" then return nil end
    local ok, t = pcall(BBB.ProfileTable, BBB, "dockTabs")
    if ok and type(t) == "table" then return t end
    return nil
end

-- The default and anything unknown read as nil.
local function cells()
    local t = stored()
    if t == nil then return nil, nil, nil end
    local open, last = t.open, t.last
    if open == DT.DEFAULT_OPEN or (open ~= DT.LAST and not known(open)) then open = nil end
    if open ~= DT.LAST or not known(last) then last = nil end
    return t, open, last
end

-- Every dock id once: the stored ones in their order, each missing one right after the id before it
-- in `DEFAULT`.
local function total(list)
    local out, at = {}, {}
    if type(list) == "table" then
        for _, id in ipairs(list) do
            if known(id) and not at[id] then
                out[#out + 1] = id
                at[id] = true
            end
        end
    end
    for i, id in ipairs(DT.DEFAULT) do
        if not at[id] then
            local slot = 1
            for j, other in ipairs(out) do
                if other == DT.DEFAULT[i - 1] then slot = j + 1 end
            end
            table.insert(out, slot, id)
            at[id] = true
        end
    end
    return out
end

local function same(a, b)
    if #a ~= #b then return false end
    for i = 1, #a do
        if a[i] ~= b[i] then return false end
    end
    return true
end

local function orderCell(t)
    local whole = total(t and t.order)
    if same(whole, DT.DEFAULT) then return nil end
    return whole
end

local function save(order, open, last)
    local db = BBB.db
    if type(db) ~= "table" then return false end
    local value = nil
    if order ~= nil or open ~= nil or last ~= nil then
        value = { order = order, open = open, last = last }
    end
    return (pcall(function() db.profile.dockTabs = value end))
end

-- Status always stands first in the row, so it has no place in the order.
local function members(base)
    local set, list = {}, {}
    if type(base) ~= "table" then return set, list end
    for _, id in ipairs(base) do
        if type(id) == "string" and id ~= "status" and not set[id] then
            set[id] = true
            list[#list + 1] = id
        end
    end
    return set, list
end

local function ordered(order, base)
    local set, list = members(base)
    local out = {}
    for _, id in ipairs(total(order)) do
        if set[id] then out[#out + 1] = id end
    end
    for _, id in ipairs(list) do
        if not known(id) then out[#out + 1] = id end
    end
    return out
end

function DT.Order(base)
    local t = stored()
    return ordered(t and t.order, base)
end

function DT.DefaultOrder(base) return ordered(nil, base) end

function DT.OrderAtDefault(base) return same(DT.Order(base), DT.DefaultOrder(base)) end

-- `list` must be a permutation of `Order(base)`. Tabs this bar lacks keep their slots in the stored
-- order.
function DT.SetOrder(list, base)
    local current = DT.Order(base)
    if type(list) ~= "table" then return false end
    local count = 0
    for _ in pairs(list) do count = count + 1 end
    if count ~= #current then return false end
    local want = {}
    for _, id in ipairs(current) do want[id] = true end
    for i = 1, #current do
        local id = list[i]
        if id == nil or not want[id] then return false end
        want[id] = nil
        -- An id outside `DT.IDS` is never stored, so it must stay where `Order` puts it.
        if not known(id) and current[i] ~= id then return false end
    end
    local t, open, last = cells()
    local whole = total(t and t.order)
    local onBar, slots = {}, {}
    for _, id in ipairs(current) do onBar[id] = true end
    for i, id in ipairs(whole) do
        if onBar[id] then slots[#slots + 1] = i end
    end
    local k = 0
    for _, id in ipairs(list) do
        if known(id) then
            k = k + 1
            whole[slots[k]] = id
        end
    end
    return save(not same(whole, DT.DEFAULT) and whole or nil, open, last)
end

function DT.ResetOrder()
    local _, open, last = cells()
    return save(nil, open, last)
end

function DT.Opening(base)
    local set = members(base)
    local _, open, last = cells()
    if open == DT.LAST then
        if last ~= nil and set[last] then return last end
    elseif open ~= nil and set[open] then
        return open
    end
    if set[DT.DEFAULT_OPEN] then return DT.DEFAULT_OPEN end
    return DT.Order(base)[1]
end

function DT.OpenChoice(base)
    local _, open = cells()
    if open == DT.LAST then return DT.LAST end
    return DT.Opening(base)
end

function DT.SetOpen(id, base)
    local t, _, last = cells()
    if id == DT.LAST then return save(orderCell(t), DT.LAST, last) end
    local set = members(base)
    if not known(id) or not set[id] then return false end
    return save(orderCell(t), id ~= DT.DEFAULT_OPEN and id or nil, nil)
end

function DT.ResetOpen()
    local t = cells()
    return save(orderCell(t), nil, nil)
end

function DT.Picked(id)
    local t, open, last = cells()
    if open ~= DT.LAST or not known(id) or last == id then return false end
    return save(orderCell(t), open, id)
end

-- ── The two settings (the Settings page's Sections tab) ─────────────────────

local function tabIds()
    local fn = type(BBB.UI) == "table" and BBB.UI.DockTabIds or nil
    if type(fn) ~= "function" then return nil end
    local ok, ids = pcall(fn)
    if ok and type(ids) == "table" then return ids end
    return nil
end

local function choices(withLast)
    local out = {}
    if withLast then out[1] = { id = DT.LAST, text = DT.TEXT.openLast() } end
    local word = type(BBB.UI) == "table" and BBB.UI.DockTabWord or nil
    for _, id in ipairs(DT.Order(tabIds())) do
        local ok, text = false, nil
        if type(word) == "function" then ok, text = pcall(word, id) end
        out[#out + 1] = { id = id, text = ok and type(text) == "string" and text or id }
    end
    return out
end

local function offered() return BBB.FIRST_OPEN == true and tabIds() ~= nil end

if type(BBB.RegisterPreference) == "function" then
    BBB:RegisterPreference({
        id = "dock.order", page = "sections", group = "docktabs", kind = "order",
        label = DT.TEXT.order, offered = offered,
        default = function() return DT.DefaultOrder(tabIds()) end,
        choices = function() return choices(false) end,
        read = function() return DT.Order(tabIds()) end,
        write = function(_, list) return DT.SetOrder(list, tabIds()) end,
        reset = function() return DT.ResetOrder() end,
        atDefault = function() return DT.OrderAtDefault(tabIds()) end,
        apply = function()
            local fn = type(BBB.UI) == "table" and BBB.UI.DockReorder or nil
            if type(fn) == "function" then pcall(fn) end
        end,
    })
    BBB:RegisterPreference({
        id = "dock.open", page = "sections", group = "docktabs", kind = "choice",
        default = DT.DEFAULT_OPEN, label = DT.TEXT.open, offered = offered,
        choices = function() return choices(true) end,
        read = function() return DT.OpenChoice(tabIds()) end,
        write = function(_, id) return DT.SetOpen(id, tabIds()) end,
        reset = function() return DT.ResetOpen() end,
        -- Choosing "Where you left it" records the tab the dock is on, or between visits the one
        -- the last visit ended on, so the next visit has one to open.
        apply = function()
            local byId = type(BBB.UI) == "table" and BBB.UI.DockById or nil
            if type(byId) ~= "function" then return end
            local ok, dock = pcall(byId, "auction")
            if not ok or type(dock) ~= "table" or type(dock.LeftOn) ~= "function" then return end
            local okLeft, id = pcall(dock.LeftOn, dock)
            if okLeft then DT.Picked(id) end
        end,
    })
end
