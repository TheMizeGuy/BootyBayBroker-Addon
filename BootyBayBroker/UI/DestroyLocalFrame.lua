-- UI/DestroyLocalFrame.lua — the Destroy page's Bags tab on Retail and WoW Forever: the
-- carried stacks this character can break down (DestroyLocal.lua's list), the ones held back
-- for the player's own Add, the kept items, and the one press that casts on the stack the
-- player picked where DestroyPress.lua loads and its switch is on. Retail and WoW Forever
-- only: `_Mainline.toc` alone lists this file; Logistics.lua mounts it as a tab.
--
-- It draws the model's finished rows and names no price reader. The press is built only
-- while its switch reads on, and every read of that switch is made at the paint; with no
-- press the line under the list says how to do it by hand.

local _, BBB = ...

local UI = BBB.UI
local label = BBB.LocaleLabel

-- The file's private functions and words, in one table.
local F = { CHIP_ROW = 22, FOOT = 22, SEARCH_WIDTH = 160 }

function F.callable(value) return type(value) == "function" end

function F.call(object, method, ...)
    if type(object) ~= "table" then return false end
    local fn = object[method]
    if type(fn) ~= "function" then return false end
    return pcall(fn, object, ...)
end

function F.now()
    local now = BBB.PlainValue(BBB.ClientCall(rawget(_G, "GetTime")))
    if type(now) == "number" and now == now then return now end
    return nil
end

F.TEXT = {
    tabBags = function() return label("DESTROY_TAB_BAGS", "Bags") end,
    tabPlan = function() return label("DESTROY_TAB_TASKS", "Task list") end,
    title = function() return label("LOGISTICS_DESTROY_NONE_TITLE", "Nothing to destroy") end,
    loading = function() return label("BAG_SPACE_LOADING", "Reading bags") end,
    keptEmpty = function() return label("BAG_SPACE_KEPT_EMPTY", "Nothing kept") end,
    keep = function() return label("BAG_SPACE_KEEP", "Keep") end,
    keepTip = function()
        return label("DESTROY_KEEP_TIP", "Every version of this item stays off this list and off Bag space.")
    end,
    keepFailed = function() return label("BAG_SPACE_KEEP_FAILED", "Could not save that.") end,
    add = function() return label("DESTROY_ADD", "Add") end,
    addTip = function()
        return label("DESTROY_ADD_TIP", "Lists this one stack until it leaves your bags or you reload.")
    end,
    offer = function() return label("BAG_SPACE_OFFER_AGAIN", "Offer again") end,
    noSpellOne = function() return label("DESTROY_NO_SPELL_ONE", "This character cannot disenchant.") end,
    noSpellAll = function()
        return label("DESTROY_NO_SPELL_ALL", "This character cannot disenchant, mill or prospect.")
    end,
    combat = function() return label("DESTROY_PRESS_COMBAT", "In combat.") end,
    unknown = function() return label("DESTROY_PRESS_UNKNOWN", "Not confirmed. Check your bags.") end,
    cursor = function() return label("DESTROY_PRESS_CURSOR", "A spell is waiting on your cursor.") end,
    latched = function()
        return label("DESTROY_PRESS_LATCHED", "The game refused. Cast it from your spellbook.")
    end,
    cancel = function() return label("DESTROY_PRESS_CANCEL", "Cancel spell") end,
    changed = function() return label("DESTROY_STOP_CHANGED", "That stack changed.") end,
    leftOut = function() return label("DESTROY_STOP_LEFT_OUT", "No longer listed.") end,
    cursorBusy = function() return label("DESTROY_STOP_CURSOR", "Your cursor is holding something.") end,
    identity = function() return label("DESTROY_STOP_IDENTITY", "The game would not name that stack.") end,
    playerHeld = function()
        local words = label("ITEM_LOCK_REASON", "Locked")
        return type(BBB.ItemLockMark) == "function" and BBB.ItemLockMark(words) or words
    end,
    auctionTip = function() return label("DESTROY_COL_AUCTION_TIP", "After the auction house's cut.") end,
}

F.METHOD = {
    disenchant = function() return label("DESTROY_METHOD_DISENCHANT", "Disenchant") end,
    mill = function() return label("DESTROY_METHOD_MILL", "Mill") end,
    prospect = function() return label("DESTROY_METHOD_PROSPECT", "Prospect") end,
}

F.PRESS = {
    disenchant = function() return label("DESTROY_PRESS_DISENCHANT", "Disenchant next") end,
    mill = function() return label("DESTROY_PRESS_MILL", "Mill next") end,
    prospect = function() return label("DESTROY_PRESS_PROSPECT", "Prospect next") end,
}

F.WHY = {
    rare = function() return label("DESTROY_WHY_RARE", "Rare") end,
    epic = function() return label("DESTROY_WHY_EPIC", "Epic") end,
    trinket = function() return label("DESTROY_WHY_TRINKET", "Trinket") end,
    use = function() return label("DESTROY_WHY_USE", "Has a use") end,
    equip = function() return label("DESTROY_WHY_EQUIP", "Equip effect") end,
    enchant = function() return label("DESTROY_WHY_ENCHANT", "Enchanted or gemmed") end,
    item_set = function() return label("DESTROY_WHY_ITEM_SET", "Set piece") end,
    worn = function() return label("DESTROY_WHY_WORN", "Not under what you wear") end,
}

-- Each left-out reason's words for `n` stacks, in the order a tie is listed.
F.OUT_ORDER = { "player_locked", "equipment_set", "quest", "kept", "route", "skipped", "locked",
    "refundable", "tool", "cosmetic", "refused", "unread", "short" }
F.OUT_WORDS = {
    player_locked = function(n)
        return BBB.FormatLabel("UI_NAV_BADGE_COUNT", "%s: %d", F.TEXT.playerHeld(), n)
    end,
    equipment_set = function(n) return BBB.FormatLabel("DESTROY_OUT_SET", "%d in an equipment set", n) end,
    quest = function(n)
        if n == 1 then return BBB.FormatLabel("DESTROY_OUT_QUEST_ONE", "%d quest item", n) end
        return BBB.FormatLabel("DESTROY_OUT_QUEST", "%d quest items", n)
    end,
    kept = function(n) return BBB.FormatLabel("DESTROY_OUT_KEPT", "%d kept", n) end,
    route = function(n) return BBB.FormatLabel("DESTROY_OUT_ROUTE", "%d your leveling routes need", n) end,
    skipped = function(n) return BBB.FormatLabel("DESTROY_OUT_SKIPPED", "%d skipped in every task", n) end,
    locked = function(n) return BBB.FormatLabel("DESTROY_OUT_LOCKED", "%d locked", n) end,
    refundable = function(n) return BBB.FormatLabel("DESTROY_OUT_REFUND", "%d still refundable", n) end,
    tool = function(n)
        if n == 1 then return BBB.FormatLabel("DESTROY_OUT_TOOL_ONE", "%d tool", n) end
        return BBB.FormatLabel("DESTROY_OUT_TOOL", "%d tools", n)
    end,
    cosmetic = function(n) return BBB.FormatLabel("DESTROY_OUT_COSMETIC", "%d cosmetic", n) end,
    refused = function(n)
        return BBB.FormatLabel("DESTROY_OUT_REFUSED", "%d the game will not break down", n)
    end,
    unread = function(n) return BBB.FormatLabel("DESTROY_OUT_UNREAD", "%d not read yet", n) end,
    short = function(n) return BBB.FormatLabel("DESTROY_OUT_SHORT", "%d under %d a stack", n, 5) end,
}

-- The line a stopped click leaves, by the press's word (BBB.DESTROY_PRESS_REFUSALS): a word
-- of F.TEXT, or one of the three the line words itself ("price", "noSpell", "byHand"), or
-- false where the press's own state already draws the line or nothing is to be said.
F.STOP = {
    disabled = false, paused = false, latched = false, in_combat = false, in_flight = false,
    outcome_unknown = false, dwell = false, no_target = false,
    cursor_busy = "cursorBusy", cursor_unreadable = "identity", spell_unknown = "noSpell",
    item_absent = "changed", slot_changed = "changed", count_changed = "changed",
    locked = "changed", player_locked = "playerHeld", identity_unreadable = "identity",
    left_out = "leftOut",
    price_changed = "price", proof_stale = "unknown", template_absent = "byHand",
    action_forbidden = "latched", action_blocked = "latched",
}

-- ── Words for the host ──────────────────────────────────────────────────────

--- One of this file's words for the host: "tabBags", "tabPlan".
function BBB:DestroyLocalText(id)
    local fn = F.TEXT[id]
    if fn == nil then return nil end
    return fn()
end

-- ── Reads ───────────────────────────────────────────────────────────────────

function F.rows()
    if not F.callable(BBB.DestroyLocalRows) then return nil end
    local ok, rows = pcall(BBB.DestroyLocalRows, BBB)
    if ok and type(rows) == "table" then return rows end
    return nil
end

function F.kept()
    if not F.callable(BBB.BagSpaceKept) then return {} end
    local ok, ids = pcall(BBB.BagSpaceKept, BBB)
    if ok and type(ids) == "table" then return ids end
    return {}
end

-- The spell's own name from the client, else the method's word.
function F.spellName(spellId, method)
    local spell = rawget(_G, "C_Spell")
    local byName = type(spell) == "table" and rawget(spell, "GetSpellName") or nil
    if F.callable(byName) then
        local ok, raw = pcall(byName, spellId)
        local name = ok and BBB.PlainValue(raw) or nil
        if type(name) == "string" and name ~= "" then return name end
    end
    local info = rawget(_G, "GetSpellInfo")
    if F.callable(info) then
        local ok, raw = pcall(info, spellId)
        local name = ok and BBB.PlainValue(raw) or nil
        if type(name) == "string" and name ~= "" then return name end
    end
    local word = F.METHOD[method or "disenchant"] or F.METHOD.disenchant
    return word()
end

-- An item's name as the client's cache holds it, or nil.
function F.itemName(itemId)
    local info = rawget(_G, "GetItemInfo")
    local item = rawget(_G, "C_Item")
    if type(item) == "table" and F.callable(rawget(item, "GetItemInfo")) then info = item.GetItemInfo end
    if not F.callable(info) then return nil end
    local ok, raw = pcall(info, itemId)
    local name = ok and BBB.PlainValue(raw) or nil
    if type(name) == "string" and name ~= "" then return name end
    return nil
end

-- How many methods this client's own data holds a spell for: the empty state names one or all.
function F.methodsHeld()
    if not F.callable(BBB.DestroyMethodsOffered) then return 3 end
    local ok, held = pcall(BBB.DestroyMethodsOffered, BBB)
    if ok and type(held) == "table" then return #held end
    return 3
end

-- Whether the press may stand: its switch, read now, and its file.
function F.pressWanted()
    return BBB.DESTROY_PRESS_ENABLED == true and F.callable(BBB.DestroyPressBuild)
end

function F.ask(name, ...)
    local fn = BBB[name]
    if not F.callable(fn) then return nil end
    local ok, a, b = pcall(fn, BBB, ...)
    if not ok then return nil end
    return a, b
end

-- ── The list's providers ────────────────────────────────────────────────────

-- The words the rows on screen hold, by column: a column is measured from its widest.
F.HELD_WORDS = { why = {}, updated = {} }

function F.widest(key)
    return function(measure)
        local best, bestWidth = "", -1
        for _, text in ipairs(F.HELD_WORDS[key]) do
            local width = F.callable(measure) and measure(text) or #text
            if width > bestWidth then best, bestWidth = text, width end
        end
        return best
    end
end

F.ITEM = { key = "item", titleId = "ITEM", cell = "item", flex = true, min = 120 }
F.WHY_COLUMN = { key = "why", titleKey = "DESTROY_COL_WHY", titleFallback = "Why", cell = "text",
    width = 64, maxWidth = 220, sample = F.widest("why"), priority = 2 }
F.METHOD_COLUMN = { key = "method", titleKey = "DESTROY_COL_METHOD", titleFallback = "Method",
    cell = "text", width = 80, priority = 3, dropOrder = 1 }
F.AUCTION = { key = "auction", titleKey = "DESTROY_COL_AUCTION", titleFallback = "Auction",
    cell = "money", hint = function() return F.TEXT.auctionTip() end }
F.UPDATED = { key = "updated", titleKey = "DESTROY_COL_UPDATED", titleFallback = "Updated",
    cell = "text", width = 56, maxWidth = 180, sample = F.widest("updated"), priority = 2,
    dropOrder = 2 }

function F.columns(view, methods)
    if view == "kept" then return { F.ITEM } end
    local out = { F.ITEM }
    if view == "held" then out[#out + 1] = F.WHY_COLUMN end
    if methods then out[#out + 1] = F.METHOD_COLUMN end
    out[#out + 1] = F.AUCTION
    out[#out + 1] = F.UPDATED
    return out
end

function F.BLANK() return "" end

function F.whyText(reasons)
    if type(reasons) ~= "table" then return nil end
    local words = {}
    for _, reason in ipairs(reasons) do
        local fn = F.WHY[reason]
        if fn ~= nil then words[#words + 1] = fn() end
    end
    if #words == 0 then return nil end
    return table.concat(words, ", ")
end

function F.makeProvider(columns)
    local provider = { columns = columns, cache = UI.RowCache(columns), rows = {}, index = {} }
    function provider:count() return #self.index end
    function provider:idFor(i)
        local row = self.rows[self.index[i]]
        return row and row.id or nil
    end
    function provider:idIsStable() return true end
    function provider:sort() return false end
    local fields = { "name" }
    local function rowField(i, field) return provider.rows[i][field] end
    function provider:setFilter(text)
        self.filter = text
        local answer = self.cache:FilterIndex(self.index, #self.rows, fields, text, rowField)
        if not self.filling and F.callable(self.onFiltered) then pcall(self.onFiltered, self) end
        return answer
    end
    function provider:Fill(rows)
        self.rows = rows or {}
        self.cache:InvalidateAll()
        self.index = {}
        for i = 1, #self.rows do self.index[i] = i end
        if self.filter ~= nil then
            self.filling = true
            self:setFilter(self.filter)
            self.filling = nil
        end
        return #self.index
    end
    -- The ids the list is showing, in its order, and as a set.
    function provider:Showing()
        local order, set = {}, {}
        for i = 1, #self.index do
            local row = self.rows[self.index[i]]
            if row ~= nil and row.id ~= nil then
                order[#order + 1] = row.id
                set[row.id] = true
            end
        end
        return order, set
    end
    function provider:RowAtOrdinal(ordinal)
        return self.rows[self.index[tonumber(ordinal) or 0] or 0]
    end
    function provider:bind(row, i)
        local model, cells = self.rows[self.index[i]], row.cells
        if model == nil or type(cells) ~= "table" then return end
        if cells.item then cells.item:SetItem(model.link or model.itemId, model.quality) end
        if cells.why then cells.why:SetUntrusted(model.why or "") end
        if cells.method then cells.method:SetUntrusted(model.method or "") end
        if cells.auction then
            if model.copper ~= nil then cells.auction:SetCopper(model.copper) else cells.auction:SetResolver(F.BLANK) end
        end
        if cells.updated then cells.updated:SetUntrusted(model.age or "") end
    end
    return provider
end

-- The rows a view shows, as the providers take them.
function F.viewRows(pane, view)
    local out = {}
    if view == "kept" then
        for _, itemId in ipairs(F.kept()) do
            out[#out + 1] = { id = "k:" .. tostring(itemId), itemId = itemId,
                name = F.itemName(itemId) or "" }
        end
        return out
    end
    local list = pane.reading and pane.reading[view] or nil
    for _, row in ipairs(list or {}) do
        local figure = type(row.figure) == "table" and row.figure or nil
        local methodWord = F.METHOD[row.method or ""]
        out[#out + 1] = { id = row.guid, row = row, link = row.link, itemId = row.itemId,
            quality = row.quality, name = F.itemName(row.link) or F.itemName(row.itemId) or row.name or "",
            why = F.whyText(row.reasons),
            method = methodWord and methodWord() or nil,
            copper = figure and figure.copper or nil, age = figure and figure.age or nil }
    end
    return out
end

-- What the player saw of a listed row: a change in any of it stands the dwell again.
function F.signature(entry)
    local row = type(entry) == "table" and entry.row or nil
    if type(row) ~= "table" then return nil end
    return table.concat({ tostring(entry.copper), tostring(row.count), tostring(row.link),
        tostring(row.bag), tostring(row.slot) }, "|")
end

-- ── The foot ────────────────────────────────────────────────────────────────

function F.leftOutReasons(out)
    if type(out) ~= "table" then return nil, 0 end
    local rank = {}
    for i, reason in ipairs(F.OUT_ORDER) do rank[reason] = i end
    local reasons, total = {}, 0
    for reason, n in pairs(out) do
        if F.OUT_WORDS[reason] ~= nil and type(n) == "number" and n > 0 then
            reasons[#reasons + 1] = reason
            total = total + n
        end
    end
    if #reasons == 0 then return nil, 0 end
    table.sort(reasons, function(a, b)
        if out[a] ~= out[b] then return out[a] > out[b] end
        return rank[a] < rank[b]
    end)
    return reasons, total
end

function F.footEnter(pane, owner)
    local out = pane.reading and pane.reading.out or nil
    local reasons = F.leftOutReasons(out)
    local tip = rawget(_G, "GameTooltip")
    if reasons == nil or type(tip) ~= "table" or not F.callable(UI.TooltipLine) then return end
    if not F.call(tip, "SetOwner", owner, "ANCHOR_TOPLEFT") then return end
    for _, reason in ipairs(reasons) do UI.TooltipLine(tip, "pair", F.OUT_WORDS[reason](out[reason])) end
    F.call(tip, "Show")
end

function F.tipLeave(owner)
    local tip = rawget(_G, "GameTooltip")
    if type(tip) ~= "table" then return end
    local ok, current = F.call(tip, "GetOwner")
    if ok and current ~= nil and owner ~= nil and BBB.PlainValue(current) == owner then
        F.call(tip, "Hide")
    end
end

-- ── The pane ────────────────────────────────────────────────────────────────

function F.setBlock(block, text)
    if block == nil then return end
    if type(text) == "string" and text ~= "" then
        block:SetResolver(function() return text end)
        F.call(block, "Show")
    else
        F.call(block, "Clear")
        F.call(block, "Hide")
    end
end

-- The words a stopped click left, or nil. `byHand` names how to cast it by hand.
function F.stopText(said, byHand)
    if type(said) ~= "table" then return nil end
    local key = F.STOP[said.word]
    if not key then return nil end
    if key == "byHand" then
        if F.callable(byHand) then return byHand() end
        return BBB.FormatLabel("DESTROY_BY_HAND", "Cast %s, then click it in your bags.",
            F.spellName(13262, "disenchant"))
    end
    if key == "price" then
        local diff = type(said.diff) == "table" and said.diff or {}
        local function coins(copper)
            if tonumber(copper) == nil then return "—" end
            local ok, text = pcall(BBB.FormatMoneyIcons, BBB, tonumber(copper))
            return ok and type(text) == "string" and text or "—"
        end
        return BBB.FormatLabel("DESTROY_STOP_PRICE", "Its price changed: %s, was %s.",
            coins(diff.now), coins(diff.was))
    end
    if key == "noSpell" then
        return F.methodsHeld() == 1 and F.TEXT.noSpellOne() or F.TEXT.noSpellAll()
    end
    return F.TEXT[key]()
end

--- The line the tab draws for what the press answered a click (`BBB:DestroyPressSaid`), or
--- nil where the press's own state says it or nothing is to be said.
function BBB:DestroyLocalSaidText(said)
    return F.stopText(said)
end

function BBB.DestroyLocalBuildPane(owner, parent, opts)
    opts = type(opts) == "table" and opts or {}
    if type(parent) ~= "table" or not (F.callable(UI.Stack) and F.callable(UI.List)
        and F.callable(UI.ActionBar) and F.callable(UI.Button) and F.callable(UI.TextBlock)
        and F.callable(UI.RowCache) and F.callable(UI.ChipGroup)) then
        return nil
    end
    local pane = UI.Stack(parent, { gap = "sm",
        point = { { "TOPLEFT", parent, "TOPLEFT", 0, 0 }, { "BOTTOMRIGHT", parent, "BOTTOMRIGHT", 0, 0 } } })
    if pane == nil then return nil end
    local host = pane:Host()
    pane.view, pane.selected, pane.stamps, pane.order = "listed", {}, {}, {}
    pane.autopick, pane.sigs = true, {}

    local function tellHost()
        if F.callable(opts.onChange) then pcall(opts.onChange) end
    end

    -- The three views: one segmented control, placed by SetLoneTab as the Vendor's range chips.
    local chipRow = UI.Frame(host, { height = F.CHIP_ROW })
    pane.chipRow = chipRow
    pane.chips = UI.ChipGroup(pane, {
        chips = {
            { id = "listed", text = function()
                return BBB.FormatLabel("DESTROY_VIEW_LISTED", "Listed (%d)", pane.counts and pane.counts.listed or 0)
            end },
            { id = "held", text = function()
                return BBB.FormatLabel("DESTROY_VIEW_HELD", "Held back (%d)", pane.counts and pane.counts.held or 0)
            end },
            { id = "kept", text = function()
                return BBB.FormatLabel("BAG_SPACE_KEPT_VIEW", "Kept (%d)", pane.counts and pane.counts.kept or 0)
            end },
        },
        selected = "listed", height = F.CHIP_ROW,
        point = { "TOPLEFT", chipRow, "TOPLEFT", 0, 0 },
        onSelect = function(id)
            if pane.view == id then return end
            pane.view, pane.said = id, nil
            if pane.built then
                pane:Refresh()
                tellHost()
            end
        end,
    })
    pane:Add(chipRow, { height = F.CHIP_ROW })

    local function besideTabs()
        local row, tabs, chips = opts.tabRow, opts.tabs, pane.chips
        if row == nil or tabs == nil or chips == nil then return false end
        local rowWidth = tonumber((select(2, F.call(row, "GetWidth"))))
        local tabsWidth = tonumber((select(2, F.call(tabs, "GetWidth"))))
        local chipsWidth = F.callable(chips.Width) and chips:Width() or nil
        if rowWidth == nil or rowWidth <= 0 or tabsWidth == nil or chipsWidth == nil then return false end
        local search = pane:SearchBox()
        local searchWidth = search ~= nil and tonumber((select(2, F.call(search, "GetWidth")))) or 0
        return tabsWidth + 16 + chipsWidth + 8 + searchWidth <= rowWidth
    end
    function pane:SetLoneTab(lone)
        lone = lone and opts.tabRow ~= nil
        pane._lone = lone
        local place = lone and "lone" or (besideTabs() and "beside" or "row")
        if pane.noMethod then place = "none" end
        if pane._chipPlace == place then return end
        pane._chipPlace = place
        local chips = pane.chips
        if chips ~= nil then
            F.call(chips, "ClearAllPoints")
            if place == "lone" then
                F.call(chips, "SetPoint", "LEFT", opts.tabRow, "LEFT", 0, 0)
            elseif place == "beside" then
                F.call(chips, "SetPoint", "LEFT", opts.tabs, "RIGHT", 16, 0)
            else
                F.call(chips, "SetPoint", "TOPLEFT", chipRow, "TOPLEFT", 0, 0)
            end
            F.call(chips, place == "none" and "Hide" or "Show")
        end
        F.call(chipRow, place == "row" and "Show" or "Hide")
        F.call(pane, "Reflow")
    end
    if opts.tabRow ~= nil then
        F.call(opts.tabRow, "HookScript", "OnSizeChanged", function()
            if pane._lone ~= nil then
                pane._chipPlace = nil
                pane:SetLoneTab(pane._lone)
            end
        end)
    end

    pane.list = UI.List(host, {
        search = opts.tabRow ~= nil, searchParent = opts.tabRow, searchWidth = F.SEARCH_WIDTH,
        searchPoint = opts.tabRow and { "RIGHT", opts.tabRow, "RIGHT", 0, 0 } or nil,
        noMatchState = true, stateFill = true,
        emptyState = {
            titleResolver = function()
                if pane.view == "kept" then return F.TEXT.keptEmpty() end
                return F.TEXT.title()
            end,
            becauseResolver = function() return "" end,
        },
        onSelectionChanged = function(list) pane:OnSelection(list) end,
    })
    if pane.list == nil then return nil end
    pane:Add(pane.list, { fill = true, min = 22 + 3 * 20 })

    -- The line over the bar: a stop, the press's state, or how to do it by hand.
    pane.line = UI.TextBlock(host, { maxLines = 3, font = "body", color = "text.hi" })
    pane:Add(pane.line, { measure = true, pin = "bottom" })
    if pane.line ~= nil and F.callable(UI.AttachTooltip) then
        UI.AttachTooltip(pane.line, { bodyFn = function() return pane.lineTip end })
    end

    local bar = UI.ActionBar(host, {})
    if bar == nil then return nil end
    pane.bar = bar
    pane:Add(bar, { measure = true, pin = "bottom" })
    F.call(bar, "OnHeight", function()
        if pane.flowing then return end
        pane.flowing = true
        F.call(pane, "Reflow")
        pane.flowing = nil
    end)
    pane.keep = UI.Button(bar.slots.tertiary, { kind = "ghost", width = 80, fit = true, minWidth = 64,
        key = "BAG_SPACE_KEEP", fallback = F.TEXT.keep(), onClick = function() pane:OnKeep() end })
    pane.add = UI.Button(bar.slots.primary, { kind = "primary", width = 96, fit = true,
        key = "DESTROY_ADD", fallback = F.TEXT.add(), onClick = function() pane:OnAdd() end })
    pane.offer = UI.Button(bar.slots.primary, { kind = "primary", width = 120, fit = true,
        key = "BAG_SPACE_OFFER_AGAIN", fallback = F.TEXT.offer(), onClick = function() pane:OnOffer() end })
    if F.callable(UI.AttachTooltip) then
        UI.AttachTooltip(pane.keep, { captionFn = function() return select(2, F.call(pane.keep, "GetText")) end,
            bodyFn = F.TEXT.keepTip })
        UI.AttachTooltip(pane.add, { captionFn = function() return select(2, F.call(pane.add, "GetText")) end,
            bodyFn = F.TEXT.addTip })
    end
    -- The press's face: a kit button that draws; the press laid over it takes the click.
    pane.face = UI.Button(bar.slots.primary, { kind = "primary",
        width = UI.ACTION_BAR_PRIMARY_WIDTH or 150, key = "DESTROY_PRESS_DISENCHANT",
        fallback = F.PRESS.disenchant() })
    for _, press in ipairs({ pane.keep, pane.add, pane.offer, pane.face }) do F.call(press, "Hide") end
    F.call(pane.face, "EnableMouse", false)
    F.call(bar, "SetPrimaryFamily", { pane.add, pane.offer, pane.face, F.PRESS.disenchant,
        F.PRESS.mill, F.PRESS.prospect, F.TEXT.cancel })

    -- The foot: how many stacks the list leaves out, the reasons on its hover.
    local foot = UI.Frame(host, { height = F.FOOT })
    pane.foot = foot
    foot.text = UI.TextBlock(foot, { maxLines = 1, font = "small", color = "text.low" })
    if foot.text ~= nil then
        F.call(foot.text, "SetPoint", "LEFT", foot, "LEFT", 0, 0)
        F.call(foot.text, "SetPoint", "RIGHT", foot, "RIGHT", 0, 0)
        local okTip, tip = pcall(_G.CreateFrame, "Frame", nil, foot)
        if okTip and type(tip) == "table" then
            F.call(tip, "SetPoint", "TOPLEFT", foot.text, "TOPLEFT", 0, 0)
            F.call(tip, "SetPoint", "BOTTOMLEFT", foot.text, "BOTTOMLEFT", 0, 0)
            if not F.call(tip, "SetMouseMotionEnabled", true) then F.call(tip, "EnableMouse", true) end
            F.call(tip, "SetMouseClickEnabled", false)
            F.call(tip, "SetScript", "OnEnter", function(self) F.footEnter(pane, self) end)
            F.call(tip, "SetScript", "OnLeave", function(self) F.tipLeave(self) end)
            foot.tip = tip
        end
    end
    pane:Add(foot, { height = F.FOOT, pin = "bottom" })

    pane.providers = {}
    function pane:ProviderFor(view, methods)
        local id = view .. (methods and ":m" or "")
        local provider = pane.providers[id]
        if provider == nil then
            provider = F.makeProvider(F.columns(view, methods))
            provider.onFiltered = function(p) pane:OnFiltered(p) end
            pane.providers[id] = provider
        end
        return provider
    end

    function pane:SearchBox() return pane.list and pane.list.search or nil end

    function pane:MetaText()
        local counts = pane.counts or {}
        return BBB.FormatLabel("DESTROY_META", "%d listed · %d held back", counts.listed or 0,
            counts.held or 0)
    end

    -- ── Selection and the press ─────────────────────────────────────────────

    -- The picked row, only while the list is showing it.
    function pane:SelectedRow()
        local id = pane.selected[pane.view]
        if id == nil or pane.byId == nil then return nil end
        local ok, provider = F.call(pane.list, "Provider")
        if ok and type(provider) == "table" and F.callable(provider.Showing) then
            local _, showing = provider:Showing()
            if not showing[id] then return nil end
        end
        return pane.byId[id]
    end

    -- One repaint after `delay`, at most one waiting for each `key`.
    pane.due = {}
    function pane:RepaintAfter(key, delay)
        if pane.due[key] or not F.callable(BBB.ClientAfter) then return end
        pane.due[key] = true
        BBB.ClientAfter(delay, function()
            pane.due[key] = nil
            pane:RequestPaint()
        end)
    end

    -- A search that hides the pick drops it; it never moves the pick to another row.
    function pane:OnFiltered(provider)
        local view = pane.view
        if not F.callable(provider.Showing) then return end
        local order, showing = provider:Showing()
        if view == "listed" then pane.order = order end
        local id = pane.selected[view]
        if id == nil or showing[id] then return end
        pane.selected[view] = nil
        pane.mirroring = true
        F.call(pane.list, "SetSelection", {})
        pane.mirroring = nil
        pane:PaintBar()
    end

    function pane:Stamp(id)
        pane.stamps[id] = F.now()
        pane.sigs = { [id] = F.signature(pane.byId and pane.byId[id]) }
        if F.callable(BBB.ClientAfter) then
            BBB.ClientAfter((tonumber(UI.CONFIRM_SETTLE_SECONDS) or 0.4) + 0.05, function()
                pane:RequestPaint()
            end)
        end
    end

    -- The list names a selection by the row's own id.
    function pane:OnSelection(list)
        if pane.mirroring then return end
        local ok, ids = F.call(list, "Selection")
        local id = ok and type(ids) == "table" and ids[1] or nil
        if id ~= nil and (pane.byId == nil or pane.byId[id] == nil) then id = nil end
        if id ~= pane.selected[pane.view] then
            pane.selected[pane.view] = id
            pane.autopick = false
            pane.dismissed = F.ask("DestroyPressSaid")
            pane.said = nil
            if id ~= nil and pane.view == "listed" then pane:Stamp(id) end
        end
        pane:PaintBar()
    end

    -- The press, built at the first paint its switch reads on and never with it off; a
    -- client without the template is asked once. The press asks for a repaint after every
    -- click through the hook it is built with.
    function pane:MountPress()
        if pane.press ~= nil or pane.pressAbsent or not F.pressWanted() then return pane.press end
        local ok, press, word = pcall(BBB.DestroyPressBuild, BBB, pane.face,
            function() pane:RequestPaint() end)
        if ok and type(press) == "table" then
            pane.press = press
        elseif ok and word == "template_absent" then
            pane.pressAbsent = true
        end
        return pane.press
    end

    function pane:Target()
        if pane.view ~= "listed" then return nil end
        local entry = pane:SelectedRow()
        if entry == nil or entry.row == nil then return nil end
        local target = {}
        for key, value in pairs(entry.row) do target[key] = value end
        target.shownAt = pane.stamps[entry.id]
        return target
    end

    function pane:ByHand()
        local entry = pane:SelectedRow()
        local row = entry and entry.row or (pane.reading and pane.reading.listed[1]) or nil
        local spellId = row and row.spellId or 13262
        return BBB.FormatLabel("DESTROY_BY_HAND", "Cast %s, then click it in your bags.",
            F.spellName(spellId, row and row.method or "disenchant"))
    end

    -- The press aimed at nothing and drawn so, so that a later ready stands the dwell anew.
    local function aimNothing()
        if pane.press == nil then return end
        F.ask("DestroyPressSetTarget", nil)
        F.ask("DestroyPressState")
    end

    function pane:PaintBar()
        local view, listed = pane.view, pane.reading and pane.reading.listed or {}
        local entry = pane:SelectedRow()
        local line, primary, lineTip = pane.said, nil, nil
        local tertiary = {}
        if pane.noMethod then
            aimNothing()
            bar:SetPrimary(nil)
            bar:SetTertiary(nil)
            F.setBlock(pane.line, nil)
            F.call(bar, "Hide")
            return
        end
        F.call(bar, "Show")
        if view ~= "listed" then aimNothing() end
        if view == "kept" then
            primary = pane.offer
            F.call(pane.offer, "SetUIEnabled", entry ~= nil)
        elseif view == "held" then
            primary = pane.add
            F.call(pane.add, "SetUIEnabled", entry ~= nil)
            if entry ~= nil then tertiary[1] = pane.keep end
        else
            if entry ~= nil then tertiary[1] = pane.keep end
            local press = F.pressWanted() and pane:MountPress() or nil
            if #listed == 0 then
                aimNothing()
            elseif press ~= nil then
                F.ask("DestroyPressSetTarget", pane:Target())
                local state, stood = F.ask("DestroyPressState")
                state = state or "none"
                local settle = (tonumber(UI.CONFIRM_SETTLE_SECONDS) or 0.4) + 0.05
                if state == "dwell" or (state == "cursor" and stood ~= true) then
                    pane:RepaintAfter("dwell", settle)
                elseif state == "pending" then
                    pane:RepaintAfter("settle", (tonumber(BBB.DESTROY_SETTLE_SECONDS) or 10) + 0.1)
                end
                local said = F.ask("DestroyPressSaid")
                if line == nil and type(said) == "table" and said ~= pane.dismissed then
                    line = F.stopText(said, function() return pane:ByHand() end)
                    if said.word == "left_out" and type(said.diff) == "table" then
                        local reason = said.diff.reason or ""
                        local why, out = F.WHY[reason], F.OUT_WORDS[reason]
                        lineTip = (why and why()) or (out and out(1)) or nil
                    end
                end
                if state == "off" then
                    local _, word = F.ask("DestroyPressReady")
                    if word == "paused" and F.callable(BBB.ActionFamilyReleaseOffText) then
                        local ok, text = pcall(BBB.ActionFamilyReleaseOffText, BBB, "destroy", true)
                        line = ok and type(text) == "string" and text ~= "" and text or pane:ByHand()
                    elseif #listed > 0 then
                        line = pane:ByHand()
                    end
                elseif state == "latched" then
                    line = F.TEXT.latched()
                else
                    primary = pane.face
                    local method = entry and entry.row and entry.row.method or "disenchant"
                    if state == "cursor" then
                        F.call(pane.face, "SetWords", F.TEXT.cancel)
                        F.call(pane.face, "SetKind", "secondary")
                        F.call(pane.face, "SetUIEnabled", stood == true)
                        line = line or F.TEXT.cursor()
                    else
                        F.call(pane.face, "SetWords", F.PRESS[method] or F.PRESS.disenchant)
                        F.call(pane.face, "SetKind", "primary")
                        F.call(pane.face, "SetUIEnabled", state == "ready")
                        if state == "combat" then
                            line = F.TEXT.combat()
                        elseif state == "held" then
                            line = F.TEXT.unknown()
                        end
                    end
                end
            else
                aimNothing()
                if #listed > 0 then line = line or pane:ByHand() end
            end
        end
        if primary ~= pane.face then F.call(pane.face, "Hide") end
        if bar:Primary() ~= primary then bar:SetPrimary(primary) end
        bar:SetTertiary(tertiary)
        pane.lineTip = lineTip
        F.setBlock(pane.line, line)
        F.call(pane, "Reflow")
    end

    -- ── The repaint ─────────────────────────────────────────────────────────

    -- The id the pick moves to after a confirmed cast: the next row the player saw after
    -- `from` that the list still shows, never one the list had not shown.
    local function following(from, showing)
        local after = false
        for _, id in ipairs(pane.order) do
            if after and showing[id] then return id end
            if id == from then after = true end
        end
        return nil
    end

    function pane:Refresh()
        pane.built, pane.dirty, pane.paintDue = true, nil, nil
        local outcome = F.ask("DestroyPressSettle")
        local reading = F.rows() or { loading = false, listed = {}, held = {}, out = {}, methods = {} }
        pane.reading = reading
        pane.noMethod = not reading.loading and #(reading.methods or {}) == 0
        pane.counts = { listed = #reading.listed, held = #reading.held, kept = #F.kept() }
        F.call(pane.chips, "Refresh")
        F.call(pane.chips, "Layout")
        if pane._lone ~= nil then
            pane._chipPlace = nil
            pane:SetLoneTab(pane._lone)
        end
        F.call(pane.chips, "Select", pane.view)
        local view = pane.view
        local methods = #(reading.methods or {}) >= 2
        local rows = F.viewRows(pane, view)
        local byId = {}
        F.HELD_WORDS = { why = {}, updated = {} }
        for _, row in ipairs(rows) do
            byId[row.id] = row
            if row.why then F.HELD_WORDS.why[#F.HELD_WORDS.why + 1] = row.why end
            if row.age then F.HELD_WORDS.updated[#F.HELD_WORDS.updated + 1] = row.age end
        end
        pane.byId = byId
        local provider = pane:ProviderFor(view, methods)
        local fresh = pane.list:Provider() ~= provider
        -- A provider the list takes anew starts unfiltered, so its last filter is not read.
        if fresh then provider.filter = nil end
        provider:Fill(rows)
        local order, showing = provider:Showing()
        -- The pick moves by itself only after a confirmed cast, and only to a row the player saw;
        -- the first row is offered once, before any pick.
        local selected = pane.selected[view]
        if selected ~= nil and not showing[selected] then
            selected = view == "listed" and outcome == "confirmed" and following(selected, showing) or nil
            pane.selected[view] = selected
            if selected ~= nil then pane:Stamp(selected) end
        elseif selected == nil and view == "listed" and pane.autopick and order[1] ~= nil then
            selected = order[1]
            pane.selected[view] = selected
            pane:Stamp(selected)
        end
        if view == "listed" then
            if selected ~= nil then
                pane.autopick = false
                if pane.sigs[selected] ~= F.signature(byId[selected]) then pane:Stamp(selected) end
            end
            pane.order = order
        end
        if fresh then pane.list:SetProvider(provider) else pane.list:Refresh() end
        if reading.loading then
            pane.list:SetState("loading", { titleResolver = F.TEXT.loading })
        elseif pane.noMethod then
            pane.list:SetState("empty", { titleResolver = F.TEXT.title, becauseResolver = function()
                return F.methodsHeld() == 1 and F.TEXT.noSpellOne() or F.TEXT.noSpellAll()
            end })
        else
            pane.list:SetState(nil)
        end
        pane.mirroring = true
        pane.list:SetSelection(selected ~= nil and { selected } or {})
        pane.mirroring = nil
        -- The foot counts what the list leaves out, on the list's own view.
        local reasons, total = nil, 0
        if view ~= "kept" and not pane.noMethod then reasons, total = F.leftOutReasons(reading.out) end
        F.setBlock(foot.text, reasons and BBB.FormatLabel("DESTROY_LEFT_OUT", "Left out: %d", total) or nil)
        -- Its room stays when it says nothing, so the bar over it never moves.
        F.call(foot, "Show")
        F.call(foot.tip, reasons and "Show" or "Hide")
        if reasons and F.callable(UI.TextWidth) then
            local width = UI.TextWidth(foot.text.text)
            if type(width) == "number" and width > 0 then F.call(foot.tip, "SetWidth", width) end
        end
        pane:PaintBar()
        if F.callable(UI.ArmPriceRetraction) then UI.ArmPriceRetraction(pane, function() pane:Refresh() end) end
        return #rows
    end

    function pane:RequestPaint()
        local ok, visible = F.call(pane, "IsVisible")
        if not (ok and visible) then
            pane.dirty = true
            return
        end
        if pane.paintDue then return end
        pane.paintDue = true
        if F.callable(BBB.ClientAfter) and BBB.ClientAfter(0, function()
            if pane.paintDue then pane:Refresh() end
        end) then
            return
        end
        pane:Refresh()
    end

    function pane:OnKeep()
        local entry = pane:SelectedRow()
        if entry == nil or entry.itemId == nil then return end
        local ok, kept, why = pcall(BBB.BagSpaceKeep, BBB, entry.itemId)
        if not ok or (kept ~= true and why ~= "full") then
            pane.said = F.TEXT.keepFailed()
        elseif kept ~= true then
            pane.said = BBB.FormatLabel("BAG_SPACE_KEPT_FULL", "Kept list is full (%d).", #F.kept())
        else
            pane.said = nil
            pane.selected[pane.view] = nil
        end
        pane:Refresh()
        tellHost()
    end

    function pane:OnAdd()
        local entry = pane:SelectedRow()
        if pane.view ~= "held" or entry == nil then return end
        if F.ask("DestroyLocalAdd", entry.id) ~= true then return end
        pane.selected.listed = entry.id
        pane.view = "listed"
        pane:Stamp(entry.id)
        pane:Refresh()
        tellHost()
    end

    function pane:OnOffer()
        local entry = pane:SelectedRow()
        if pane.view ~= "kept" or entry == nil then return end
        pcall(BBB.BagSpaceOfferAgain, BBB, entry.itemId)
        pane.selected.kept = nil
        pane:Refresh()
        tellHost()
    end

    -- Its own listener: a repaint while shown, a mark while not.
    local okFrame, events = pcall(_G.CreateFrame, "Frame")
    if okFrame and type(events) == "table" then
        pane.events = events
        for _, event in ipairs({ "BAG_UPDATE_DELAYED", "PLAYER_REGEN_DISABLED", "PLAYER_REGEN_ENABLED",
            "CURRENT_SPELL_CAST_CHANGED", "SPELLS_CHANGED", "EQUIPMENT_SETS_CHANGED",
            "PLAYER_EQUIPMENT_CHANGED", "GET_ITEM_INFO_RECEIVED" }) do
            pcall(events.RegisterEvent, events, event)
        end
        F.call(events, "SetScript", "OnEvent", function() pane:RequestPaint() end)
    end
    -- Neither a lock nor a change to the kept list moves a stack. Refresh the header too.
    local function choicesChanged()
        local ok, visible = F.call(pane, "IsVisible")
        if not (ok and visible) then
            pane.dirty = true
            return
        end
        if pane.lockDue then return end
        pane.lockDue = true
        local function paint()
            pane.lockDue = nil
            if F.callable(opts.onChange) then tellHost() else pane:Refresh() end
        end
        if not (F.callable(BBB.ClientAfter) and BBB.ClientAfter(0, paint)) then paint() end
    end
    local itemLock = rawget(BBB, "ItemLock")
    if type(itemLock) == "table" and F.callable(itemLock.onChange) then
        pcall(itemLock.onChange, choicesChanged)
    end
    local space = rawget(BBB, "BagSpace")
    if type(space) == "table" and F.callable(space.onKeptChange) then
        pcall(space.onKeptChange, choicesChanged)
    end
    -- Shown again, the pick stands the dwell anew.
    local function onShow()
        if pane.selected.listed ~= nil then pane:Stamp(pane.selected.listed) end
        if pane.built or pane.dirty then pane:Refresh() end
    end
    if not F.call(pane, "HookScript", "OnShow", onShow) then F.call(pane, "SetScript", "OnShow", onShow) end
    if not F.call(pane, "HookScript", "OnHide", function() F.ask("DestroyPressSetTarget", nil) end) then
        F.call(pane, "SetScript", "OnHide", function() F.ask("DestroyPressSetTarget", nil) end)
    end
    return pane
end
