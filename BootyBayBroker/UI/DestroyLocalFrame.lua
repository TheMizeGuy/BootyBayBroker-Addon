-- UI/DestroyLocalFrame.lua — the Destroy page's Bags tab on Retail, and WoW Forever's
-- Disenchant page: the carried stacks this character can break down with what each way brings
-- (DestroyLocal.lua's list), the ones held back for the player's own pick, the kept items, and
-- the one press that disenchants the marked stack. Retail and WoW Forever only: `_Mainline.toc`
-- alone lists this file; Logistics.lua mounts it as a tab.
--
-- THE MARK sets itself only on a row whose materials are its best way (the model's "best" group):
-- the first as the page opens, then down that group after each cast. A row with no auction price
-- takes the player's own pick, after which the mark goes down its group; every other row and every
-- held-back one takes a pick each time. A mark the page set leaves its row the moment the row's
-- group is another. A pick of the player's stands for its showing: an opening starts in Ready with
-- none, and turning a view lets go of any but a "best" one. The list goes to a mark the page sets or
-- moves, and while the marked row is out of sight the line over the press is its item's name.
--
-- It draws the model's finished rows and names no price reader. The press is built only
-- while its switch reads on, and every read of that switch is made at the paint; with no
-- press, and over a stack to mill or prospect, the line under the list says how to do it by hand.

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
    offer = function() return label("BAG_SPACE_OFFER_AGAIN", "Offer again") end,
    noSpellOne = function() return label("DESTROY_NO_SPELL_ONE", "This character cannot disenchant.") end,
    noSpellTitle = function() return label("DESTROY_NO_SPELL_TITLE", "This character cannot disenchant") end,
    noSpellAll = function()
        return label("DESTROY_NO_SPELL_ALL", "This character cannot disenchant, mill or prospect.")
    end,
    combat = function() return label("DESTROY_PRESS_COMBAT", "In combat.") end,
    unknown = function() return label("DESTROY_PRESS_UNKNOWN", "Not confirmed. Check your bags.") end,
    cursor = function() return label("DESTROY_PRESS_CURSOR", "A spell is waiting on your cursor.") end,
    pick = function() return label("DESTROY_PICK", "Pick one to disenchant.") end,
    pickUnpriced = function()
        return label("DESTROY_PICK_NO_PRICE", "No auction price: pick one to start.")
    end,
    -- The merchant panel's words for the same want.
    noPrices = function()
        return F.ask("VendorNoFiguresText")
            or label("VENDOR_DOCK_NO_PRICES_SHORT", "No auction prices yet: scan the auction house.")
    end,
    restSell = function() return label("DESTROY_REST_SELL", "The rest sell for more.") end,
    allSell = function() return label("DESTROY_ALL_SELL", "These sell for more.") end,
    oneSells = function() return label("DESTROY_ONE_SELLS", "This sells for more.") end,
    cancel = function() return label("DESTROY_PRESS_CANCEL", "Cancel spell") end,
    changed = function() return label("DESTROY_STOP_CHANGED", "That stack changed.") end,
    leftOut = function() return label("DESTROY_STOP_LEFT_OUT", "No longer listed.") end,
    cursorBusy = function() return label("DESTROY_STOP_CURSOR", "Your cursor is holding something.") end,
    bagsFull = function() return label("DESTROY_STOP_BAGS_FULL", "Your bags are full.") end,
    identity = function() return label("DESTROY_STOP_IDENTITY", "The game would not name that stack.") end,
    playerHeld = function()
        local words = label("ITEM_LOCK_REASON", "Locked")
        return type(BBB.ItemLockMark) == "function" and BBB.ItemLockMark(words) or words
    end,
    auctionTip = function() return label("DESTROY_COL_AUCTION_TIP", "After the auction house's cut.") end,
    disenchantTip = function()
        return BBB.FormatLabel("DESTROY_COL_DISENCHANT_TIP", "What its materials bring on average, after the"
            .. " auction house's cut. It is bright only when it pays at least a fifth and %s more.",
            F.ask("FormatChatMoney", (F.ask("VendorWarnMinGain"))) or "?")
    end,
    noPrice = function() return label("AUC_OWNED_NO_PRICE", "No price") end,
    auctionIt = function() return label("TOOLTIP_SELL_AUCTION", "Auction it") end,
    bound = function() return label("VENDOR_BOUND", "Bound") end,
}

F.METHOD = {
    disenchant = function() return label("DESTROY_METHOD_DISENCHANT", "Disenchant") end,
    mill = function() return label("DESTROY_METHOD_MILL", "Mill") end,
    prospect = function() return label("DESTROY_METHOD_PROSPECT", "Prospect") end,
}

-- The words of the press, for each method it does: milling and prospecting stay by hand.
F.PRESS = {
    disenchant = function() return label("DESTROY_PRESS_DISENCHANT", "Disenchant next") end,
}

-- The three ways a stack goes, by the model's own names, as a held-back row's cell says them.
F.WAY = {
    vendor = function() return label("VENDOR_COL_VENDOR_PAYS", "Vendor") end,
    auction = function() return label("DESTROY_COL_AUCTION", "Auction") end,
    disenchant = F.METHOD.disenchant,
}

F.WHY = {
    rare = function() return label("DESTROY_WHY_RARE", "Rare") end,
    epic = function() return label("DESTROY_WHY_EPIC", "Epic") end,
    trinket = function() return label("DESTROY_WHY_TRINKET", "Trinket") end,
    use = function() return label("DESTROY_WHY_USE", "Has a use") end,
    equip = function() return label("DESTROY_WHY_EQUIP", "Equip effect") end,
    enchant = function() return label("DESTROY_WHY_ENCHANT", "Enchanted or gemmed") end,
    item_set = function() return label("DESTROY_WHY_ITEM_SET", "Set piece") end,
    worn = function() return label("DESTROY_WHY_WORN", "Could be an upgrade") end,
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
    route = function(n) return BBB.FormatLabel("DESTROY_OUT_ROUTE", "%d you still need", n) end,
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
    left_out = "leftOut", bags_full = "bagsFull",
    price_changed = "price", proof_stale = "unknown", template_absent = "byHand",
    action_forbidden = "byHand", action_blocked = "byHand",
}

-- ── Words for the host ──────────────────────────────────────────────────────

--- One of this file's words for the host: "tabBags", "tabPlan".
function BBB:DestroyLocalText(id)
    local fn = F.TEXT[id]
    if fn == nil then return nil end
    return fn()
end

-- ── Reads ───────────────────────────────────────────────────────────────────

-- The model's reading, the row `flown` of a cast under way in it as it was drawn.
function F.rows(flown)
    if not F.callable(BBB.DestroyLocalRows) then return nil end
    local ok, rows = pcall(BBB.DestroyLocalRows, BBB, flown)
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

-- The name a row's own link has on this client, and the end of it no cell cuts: a WoW Forever
-- version's "of the ...". `bracket` is the name the link carries, believed where it says more than
-- the client's answer for the link (Retail).
function F.exactName(link, itemId, bracket)
    if type(link) ~= "string" then return nil end
    local id, suffix = F.ask("ItemVersionOfLink", link)
    if id == itemId and type(suffix) == "number" and suffix > 0 then
        local ok, name, _, tail = pcall(BBB.ItemVersionName, BBB, id, suffix)
        if ok and type(name) == "string" and name ~= "" then return name, tail end
    end
    local name = F.itemName(link)
    if name ~= nil and type(bracket) == "string" and #bracket > #name and bracket:find(name, 1, true) then
        return bracket
    end
    return name
end

-- Whether a row plainly brings more sold than its materials do, or reads "Auction it" with no figure of
-- its own: a version nobody lists.
function F.sellsForMore(row)
    if row.best == "auction" and row.auction == nil then return true end
    if row.reasons == nil then return row.gain ~= nil and row.gain < 0 end
    return row.way ~= nil and row.disenchant ~= nil and row[row.way] > row.disenchant
end

-- A row's whole name in its quality's colour, for the line over the press.
function F.inkedName(entry)
    local ok, r, g, b = pcall(UI.QualityInk, entry.quality)
    if not ok or type(r) ~= "number" then return entry.name end
    return ("|cff%02x%02x%02x%s|r"):format(math.floor(r * 255 + 0.5), math.floor(g * 255 + 0.5),
        math.floor(b * 255 + 0.5), entry.name)
end

-- Whether this client's own tables say what a piece disenchants into (WoW Forever).
function F.yields() return type(BBB.DestroyLocal) == "table" and BBB.DestroyLocal.yields() end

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

-- The rows on screen: a column is measured from the widest thing its cells draw.
F.shown = {}

-- The widest of what `words(row)` answers over the rows on screen.
function F.widest(words)
    return function(measure)
        local best, bestWidth = "", -1
        for _, row in ipairs(F.shown) do
            local text = words(row)
            if type(text) == "string" then
                local width = F.callable(measure) and measure(text) or #text
                if width > bestWidth then best, bestWidth = text, width end
            end
        end
        return best
    end
end

function F.most(key)
    return function()
        local most = nil
        for _, row in ipairs(F.shown) do
            local copper = row[key]
            if copper ~= nil and (most == nil or copper > most) then most = copper end
        end
        return most
    end
end

-- The word a way's cell draws where it has no figure, or nil for the kit's own dash: a soulbound
-- piece goes to no auction, one whose own version nobody lists is to be auctioned all the same, as its
-- tooltip says, and "No price" is a piece or a material nothing prices.
function F.wordFor(way, model)
    if way == "auction" then
        if model.bound then return F.TEXT.bound end
        return model.best == "auction" and F.TEXT.auctionIt or F.TEXT.noPrice
    end
    if way == "disenchant" and model.unpriced then return F.TEXT.noPrice end
    return nil
end

function F.wayColumn(way, titleKey, titleFallback, more)
    local column = { key = way, titleKey = titleKey, titleFallback = titleFallback, cell = "money",
        coinRoom = 1, figures = F.most(way), sample = F.widest(function(model)
            local word = model[way] == nil and F.wordFor(way, model) or nil
            return word and word() or nil
        end) }
    for key, value in pairs(more or {}) do column[key] = value end
    return column
end

F.ITEM = { key = "item", titleId = "ITEM", cell = "item", flex = true, min = 120 }
-- Held back, the names keep their words before the reasons beside them do.
F.HELD_ITEM = { key = "item", titleId = "ITEM", cell = "item", flex = true, min = 240,
    floorSample = F.widest(function(model) return model.name end) }
F.WHY_COLUMN = { key = "why", titleKey = "DESTROY_COL_WHY", titleFallback = "Why", cell = "text",
    width = 64, maxWidth = 220, sample = F.widest(function(model) return model.why end), minWidth = 64 }
F.METHOD_COLUMN = { key = "method", titleKey = "DESTROY_COL_METHOD", titleFallback = "Method",
    cell = "text", width = 80, priority = 3, dropOrder = 1 }
F.VENDOR = F.wayColumn("vendor", "VENDOR_COL_VENDOR_PAYS", "Vendor", { dropOrder = 2 })
F.AUCTION = F.wayColumn("auction", "DESTROY_COL_AUCTION", "Auction",
    { hint = function() return F.TEXT.auctionTip() end })
F.DISENCHANT = F.wayColumn("disenchant", "DESTROY_METHOD_DISENCHANT", "Disenchant",
    { hint = function() return F.TEXT.disenchantTip() end })
-- A held-back row's one way that brings most and what it brings, two columns under one heading.
F.WAY_COLUMN = { key = "way", titleKey = "DESTROY_COL_BEST", titleFallback = "Best", cell = "text",
    sample = F.widest(function(model) return model.wayWord end) }
F.BRINGS = { key = "brings", cell = "money", coinRoom = 1, figures = F.most("brings") }

function F.columns(view, methods)
    if view == "kept" then return { F.ITEM } end
    local out = { view == "held" and F.HELD_ITEM or F.ITEM }
    if view == "held" then out[#out + 1] = F.WHY_COLUMN end
    if methods then out[#out + 1] = F.METHOD_COLUMN end
    if view == "held" then
        out[#out + 1] = F.WAY_COLUMN
        out[#out + 1] = F.BRINGS
        return out
    end
    out[#out + 1] = F.VENDOR
    out[#out + 1] = F.AUCTION
    if F.yields() then out[#out + 1] = F.DISENCHANT end
    return out
end

-- What a held-back row says of its best way, and in which ink: the way's name, beside what it brings;
-- with no sum the tooltip's own word for a version nobody lists, or "No price" where one is missing.
function F.heldWord(row)
    local way = F.WAY[row.way or ""]
    if way ~= nil then return way(), "text.hi" end
    if row.best == "auction" then return F.TEXT.auctionIt(), "text.hi" end
    if row.noPrice then return F.TEXT.noPrice(), "text.low" end
    return nil
end

function F.blank() return "" end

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

-- The row's item: a carried stack by its own name and link, so the hover is that very piece; a kept
-- item, and one the client has not loaded, by its id.
function F.bindItem(cell, model)
    if model.exact ~= nil then
        cell:BindItem(model.itemId, model.exact, model.quality, model.link, model.tail)
    else
        cell:SetItem(model.link or model.itemId, model.quality)
    end
end

-- One way's figure or its word, the best way in the bright ink.
function F.bindWay(cell, model, way)
    if cell == nil then return end
    local word = model[way] == nil and F.wordFor(way, model) or nil
    cell:SetInk(model.best == way and "text.hi" or word ~= nil and "text.low" or "text.mid")
    if word ~= nil then cell:SetUntrusted(word()) else cell:SetCopper(model[way]) end
end

function F.makeProvider(columns)
    local provider = { columns = columns, cache = UI.RowCache(columns), rows = {}, index = {} }
    function provider:count() return #self.index end
    function provider:idFor(i)
        local row = self.rows[self.index[i]]
        return row and row.id or nil
    end
    function provider:indexOfId(id)
        for i = 1, #self.index do
            if self:idFor(i) == id then return i end
        end
        return nil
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
    -- The page never marks a piece better than the worn one: the row's hover says why.
    function provider:hoverLines(_, i, write)
        local model = self.rows[self.index[i]]
        local row = model and model.row
        if row ~= nil and row.why == "upgrade" then write:Text(F.WHY.worn()) end
    end
    function provider:RowAtOrdinal(ordinal)
        return self.rows[self.index[tonumber(ordinal) or 0] or 0]
    end
    function provider:bind(row, i)
        local model, cells = self.rows[self.index[i]], row.cells
        if model == nil or type(cells) ~= "table" then return end
        if cells.item then F.bindItem(cells.item, model) end
        if cells.why then cells.why:SetUntrusted(model.why or "") end
        if cells.method then cells.method:SetUntrusted(model.method or "") end
        F.bindWay(cells.vendor, model, "vendor")
        F.bindWay(cells.auction, model, "auction")
        F.bindWay(cells.disenchant, model, "disenchant")
        if cells.way then
            cells.way:SetInk(model.wayInk or "text.hi")
            cells.way:SetUntrusted(model.wayWord or "")
        end
        if cells.brings then
            -- A word that says why there is no sum stands alone; the dash is for a row with neither.
            if model.brings == nil and model.wayWord ~= nil then
                cells.brings:SetResolver(F.blank)
            else
                cells.brings:SetCopper(model.brings)
            end
        end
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
        local methodWord, wayWord, wayInk = F.METHOD[row.method or ""], F.heldWord(row)
        local exact, tail = F.exactName(row.link, row.itemId, row.name)
        out[#out + 1] = { id = row.guid, row = row, link = row.link, itemId = row.itemId,
            quality = row.quality, exact = exact, tail = tail,
            name = exact or F.itemName(row.itemId) or row.name or "",
            why = F.whyText(row.reasons), method = methodWord and methodWord() or nil,
            vendor = row.vendor, auction = row.auction, disenchant = row.disenchant, best = row.best,
            bound = row.bound ~= false, unpriced = row.unpriced,
            brings = row.way and row[row.way] or nil, wayWord = wayWord, wayInk = wayInk }
    end
    return out
end

-- `rows` in the order `stood`, a list of ids, had them, those it did not hold after them.
function F.asTheyStood(rows, stood)
    local place, out, new = {}, {}, {}
    for i, id in ipairs(stood) do place[id] = i end
    for _, row in ipairs(rows) do
        local side = place[row.id] ~= nil and out or new
        side[#side + 1] = row
    end
    table.sort(out, function(a, b) return place[a.id] < place[b.id] end)
    for _, row in ipairs(new) do out[#out + 1] = row end
    return out
end

-- What the player saw of a listed row: a change in any of it stands the dwell again.
function F.signature(entry)
    local row = type(entry) == "table" and entry.row or nil
    if type(row) ~= "table" then return nil end
    return table.concat({ tostring(row.vendor), tostring(row.auction), tostring(row.disenchant),
        tostring(row.best), tostring(row.why), tostring(entry.why), tostring(row.count), tostring(row.link),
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

-- A hover over a block of text, whose own takes the pointer only while its words are cut; hidden until
-- there is something to say. nil on a kit without tooltips.
function F.hover(block, bodyFn)
    if block == nil or not F.callable(UI.AttachTooltip) then return nil end
    local hover = UI.Frame(block, {})
    F.call(hover, "SetAllPoints", block)
    if not F.call(hover, "SetMouseMotionEnabled", true) then F.call(hover, "EnableMouse", true) end
    F.call(hover, "SetMouseClickEnabled", false)
    UI.AttachTooltip(hover, { bodyFn = bodyFn })
    F.call(hover, "Hide")
    return hover
end

-- The whole of what the foot's age says, for its hover: the oldest price's, where they differ.
function F.sourceText(foot)
    if foot.age == nil then return nil end
    if foot.ages then
        return BBB.FormatLabel("VENDOR_DOCK_SOURCE_OLDEST",
            "Auction values: min buyout or market value · oldest price: %s", foot.age)
    end
    return BBB.FormatLabel("VENDOR_DOCK_SOURCE", "Auction values: min buyout or market value · %s", foot.age)
end

-- What a block's words take on one line, the kit's room for a wider face with it.
function F.wordsWidth(block)
    local width = F.callable(UI.TextWidth) and tonumber(UI.TextWidth(block.text)) or 0
    if width <= 0 then return 0 end
    return width + (F.callable(UI.FaceRoom) and UI.FaceRoom(width) or 2)
end

-- The foot's two parts in one line: how many stacks the list leaves out at the left, how old the
-- figures' oldest price is at the right, under them, in its shorter form where the first leaves
-- it no room.
function F.layFoot(foot)
    local whole = tonumber((select(2, F.call(foot, "GetWidth"))))
    if whole == nil or whole <= 0 then return end
    local left = foot.leftOut and F.wordsWidth(foot.text) or 0
    F.call(foot.text, "SetWidth", math.max(1, left))
    if left > 0 then F.call(foot.tip, "SetWidth", left) end
    if foot.source == nil then return end
    local room = whole - left - (left > 0 and 16 or 0)
    F.call(foot.source, "SetWidth", math.max(1, room))
    if foot.age == nil then return F.setBlock(foot.source, nil) end
    F.setBlock(foot.source, BBB.FormatLabel("VENDOR_DOCK_SOURCE_NET_CUT",
        "Auction prices after the cut: %s", foot.age))
    if F.wordsWidth(foot.source) > room then
        F.setBlock(foot.source, BBB.FormatLabel("VENDOR_DOCK_SOURCE_NET_SHORT",
            "Prices after AH cut: %s", foot.age))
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
        -- The figures stand and another way is best now: there is no price to name.
        if diff.was == nil and diff.now == nil then return F.TEXT.changed() end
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
    pane.view, pane.selected, pane.stamps, pane.order, pane.stood = "listed", {}, {}, {}, {}
    pane.hold = {}
    pane.autopick, pane.sigs = true, {}
    -- The group the page marked Ready's row in by itself; nil under a pick of the player's.
    pane.mine = nil

    -- `view`'s mark set to `id`, or let go; `group` is the row's where the page sets it by itself.
    local function mark(view, id, group)
        pane.selected[view] = id
        if view == "listed" then pane.mine = group end
    end

    local function tellHost()
        if F.callable(opts.onChange) then pcall(opts.onChange) end
    end

    -- The three views: one segmented control, placed by SetLoneTab as the Vendor's range chips.
    local chipRow = UI.Frame(host, { height = F.CHIP_ROW })
    pane.chipRow = chipRow
    pane.chips = UI.ChipGroup(pane, {
        chips = {
            { id = "listed", text = function()
                return BBB.FormatLabel("DESTROY_VIEW_LISTED", "Ready (%d)", pane.counts and pane.counts.listed or 0)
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
            pane.view, pane.said, pane.turned = id, nil, true
            pane.dismissed = F.ask("DestroyPressSaid")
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
    pane.offer = UI.Button(bar.slots.primary, { kind = "primary", width = 120, fit = true,
        key = "BAG_SPACE_OFFER_AGAIN", fallback = F.TEXT.offer(), onClick = function() pane:OnOffer() end })
    if F.callable(UI.AttachTooltip) then
        UI.AttachTooltip(pane.keep, { captionFn = function() return select(2, F.call(pane.keep, "GetText")) end,
            bodyFn = F.TEXT.keepTip })
    end
    -- The press's face: a kit button that draws; the press laid over it takes the click.
    pane.face = UI.Button(bar.slots.primary, { kind = "primary",
        width = UI.ACTION_BAR_PRIMARY_WIDTH or 150, key = "DESTROY_PRESS_DISENCHANT",
        fallback = F.PRESS.disenchant(), onClick = function() end })
    for _, press in ipairs({ pane.keep, pane.offer, pane.face }) do F.call(press, "Hide") end
    F.call(pane.face, "EnableMouse", false)
    F.call(bar, "SetPrimaryFamily", { pane.offer, pane.face, F.PRESS.disenchant, F.TEXT.cancel })

    -- The foot: how many stacks the list leaves out, the reasons on its hover, and the age of the
    -- oldest price behind the figures over it.
    local foot = UI.Frame(host, { height = F.FOOT })
    pane.foot = foot
    foot.source = UI.TextBlock(foot, { maxLines = 1, font = "small", color = "text.low", justify = "RIGHT" })
    F.call(foot.source, "SetPoint", "RIGHT", foot, "RIGHT", 0, 0)
    foot.sourceTip = F.hover(foot.source, function() return F.sourceText(foot) end)
    F.call(foot, "HookScript", "OnSizeChanged", function() F.layFoot(foot) end)
    foot.text = UI.TextBlock(foot, { maxLines = 1, font = "small", color = "text.low" })
    if foot.text ~= nil then
        F.call(foot.text, "SetPoint", "LEFT", foot, "LEFT", 0, 0)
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

    -- Whether the list is drawing the row `id` whole.
    local function inSight(id)
        local list = pane.list
        local provider = list:Provider()
        local at = provider ~= nil and provider:indexOfId(id) or nil
        local top = list:Offset()
        return at ~= nil and at > top and at <= top + math.max(1, list:VisibleRows())
    end

    -- The wheel, the scroll bar, a new size and a search move what the list shows: the line over the
    -- press follows, where the marked row comes into sight or leaves it and at every search.
    for _, name in ipairs({ "ScrollTo", "SetListSize", "SetFilter" }) do
        local real = pane.list[name]
        pane.list[name] = function(list, ...)
            local answer = real(list, ...)
            if pane.built and not pane.painting then
                local entry = pane:SelectedRow()
                if name == "SetFilter" or (entry ~= nil and inSight(entry.id) ~= pane.inSight) then
                    pane:PaintBar()
                end
            end
            return answer
        end
    end

    function pane:SearchBox() return pane.list and pane.list.search or nil end

    -- The views' own chips count what they hold: nothing stands beside the title.
    function pane:MetaText() return nil end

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

    -- A search that hides the pick drops it; it never moves the pick to another row. The bar is
    -- painted after it, by the search or the refill that asked.
    function pane:OnFiltered(provider)
        local view = pane.view
        if not F.callable(provider.Showing) then return end
        local order, showing = provider:Showing()
        if view == "listed" then pane.order = order end
        local id = pane.selected[view]
        if id == nil or showing[id] then return end
        mark(view, nil)
        pane.mirroring = true
        F.call(pane.list, "SetSelection", {})
        pane.mirroring = nil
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
            mark(pane.view, id)
            pane.autopick = false
            pane.dismissed = F.ask("DestroyPressSaid")
            pane.said = nil
            if id ~= nil and pane.view ~= "kept" then pane:Stamp(id) end
        end
        pane:PaintBar()
    end

    -- The press, built at the first paint its switch reads on and never with it off; a
    -- client without the template, and one whose build is known to refuse the press, is asked
    -- once. The press asks for a repaint after every click through the hook it is built with.
    function pane:MountPress()
        if pane.press ~= nil or pane.pressAbsent or not F.pressWanted() then return pane.press end
        local ok, press, word = pcall(BBB.DestroyPressBuild, BBB, pane.face, function()
            -- A new stop, and the row its click was made on.
            local said = F.ask("DestroyPressSaid")
            if said ~= pane.heard then pane.heard, pane.stopped = said, pane:SelectedRow() end
            pane:RequestPaint()
        end)
        if ok and type(press) == "table" then
            pane.press = press
        elseif ok and (word == "template_absent" or word == "latched") then
            pane.pressAbsent = true
        end
        return pane.press
    end

    function pane:Target()
        if pane.view == "kept" then return nil end
        local entry = pane:SelectedRow()
        if entry == nil or entry.row == nil then return nil end
        local target = {}
        for key, value in pairs(entry.row) do target[key] = value end
        target.shownAt = pane.stamps[entry.id]
        return target
    end

    -- The rows of the view on screen, as the model reads them.
    function pane:Rows() return pane.reading and pane.reading[pane.view] or {} end

    -- Those of them the list is showing, in its order.
    function pane:Shown()
        local out, provider = {}, pane.list:Provider()
        for i = 1, provider ~= nil and provider:count() or 0 do
            local model = provider:RowAtOrdinal(i)
            if model ~= nil and model.row ~= nil then out[#out + 1] = model.row end
        end
        return out
    end

    function pane:ByHand()
        local entry = pane:SelectedRow()
        local row = entry and entry.row or pane:Rows()[1]
        local spellId = row and row.spellId or 13262
        return BBB.FormatLabel("DESTROY_BY_HAND", "Cast %s, then click it in your bags.",
            F.spellName(spellId, row and row.method or "disenchant"))
    end

    -- The line with no row marked, over the rows the list is showing: that every one sells for more,
    -- or what to do. "The rest" only once a cast of this showing went before them and none is hidden;
    -- "to start" only where the first is one of those a pick starts the mark down. With no price held
    -- nothing is known of any of them, and it says that instead.
    function pane:PickText()
        if pane.reading.priced == false then return F.TEXT.noPrices() end
        if pane.view ~= "listed" or not F.yields() then return F.TEXT.pick() end
        local rows = pane:Shown()
        local sells = #rows > 0
        for _, row in ipairs(rows) do sells = sells and F.sellsForMore(row) end
        if sells then
            if #rows == 1 then return F.TEXT.oneSells() end
            return pane.cast and #rows == #pane:Rows() and F.TEXT.restSell() or F.TEXT.allSell()
        end
        if rows[1] ~= nil and rows[1].group == "unpriced" then return F.TEXT.pickUnpriced() end
        return F.TEXT.pick()
    end

    -- What the press does: the marked row's method, and with none marked Disenchant where the view
    -- holds a piece for it.
    local function methodFor(entry, rows)
        if entry ~= nil then return entry.row.method end
        for _, row in ipairs(rows) do
            if row.method == "disenchant" then return "disenchant" end
        end
        return rows[1].method
    end

    -- The press aimed at nothing and drawn so, so that a later ready stands the dwell anew: its state then,
    -- and whether that has stood.
    local function aimNothing()
        if pane.press == nil then return nil end
        F.ask("DestroyPressSetTarget", nil)
        return F.ask("DestroyPressState")
    end

    -- `again`: painted once more for a line that moved the marked row into sight or out of it.
    function pane:PaintBar(again)
        local view, rows, entry = pane.view, pane:Rows(), pane:SelectedRow()
        local line, primary, lineTip = pane.said, nil, nil
        local tertiary = {}
        local state, stood
        pane.painting = true
        pane.inSight = entry ~= nil and inSight(entry.id)
        if pane.noMethod then
            state, stood = aimNothing()
            line = nil
        elseif view == "kept" then
            state, stood = aimNothing()
            primary = pane.offer
            F.call(pane.offer, "SetUIEnabled", entry ~= nil)
        elseif #rows == 0 then
            state, stood = aimNothing()
        else
            if entry ~= nil then tertiary[1] = pane.keep end
            local method = methodFor(entry, rows)
            local press = F.PRESS[method] and F.pressWanted() and pane:MountPress() or nil
            if press ~= nil then
                F.ask("DestroyPressSetTarget", pane:Target())
                state, stood = F.ask("DestroyPressState")
                state = state or "none"
                local said = F.ask("DestroyPressSaid")
                -- Full bags are said for as long as they are full, by the state below.
                if line == nil and type(said) == "table" and said ~= pane.dismissed
                    and said.word ~= "bags_full" then
                    line = F.stopText(said, function() return pane:ByHand() end)
                    -- "Its price" is the marked row's, unless the page's mark has left that row since.
                    local stopped = said.word == "price_changed" and said == pane.heard and pane.stopped or nil
                    if stopped ~= nil and (entry == nil or entry.id ~= stopped.id) then
                        line = F.inkedName(stopped) .. BBB.JoinSeparator() .. line
                    end
                    if said.word == "left_out" and type(said.diff) == "table" then
                        local reason = said.diff.reason or ""
                        local why, out = F.WHY[reason], F.OUT_WORDS[reason]
                        lineTip = (why and why()) or (out and out(1)) or nil
                    end
                end
                if state == "off" then
                    line = pane:ByHand()
                    local _, word = F.ask("DestroyPressReady")
                    if word == "paused" and F.callable(BBB.ActionFamilyReleaseOffText) then
                        local ok, text = pcall(BBB.ActionFamilyReleaseOffText, BBB, "destroy", true)
                        if ok and type(text) == "string" and text ~= "" then line = text end
                    end
                elseif state == "latched" then
                    line = pane:ByHand()
                else
                    primary = pane.face
                    if state ~= "cursor" then
                        F.call(pane.face, "SetWords", F.PRESS[method])
                        F.call(pane.face, "SetKind", "primary")
                        F.call(pane.face, "SetUIEnabled", state == "ready")
                        if state == "combat" then
                            line = F.TEXT.combat()
                        elseif state == "full" then
                            line = F.TEXT.bagsFull()
                        elseif state == "none" then
                            line = line or pane:PickText()
                        elseif entry ~= nil and (state == "ready" or state == "dwell") then
                            line = line or F.sellsForMore(entry.row) and F.TEXT.oneSells() or nil
                            if not pane.inSight then
                                -- Nothing else on the screen says what the press breaks.
                                local name = F.inkedName(entry)
                                line = line and name .. BBB.JoinSeparator() .. line or name
                            end
                        end
                    end
                end
            else
                state, stood = aimNothing()
                line = line or pane:ByHand()
            end
        end
        -- What the press itself has to say comes before the view's own: a spell it left waiting breaks the
        -- next piece clicked in the bags, and an outcome nobody confirmed is to be looked for there.
        if state == "cursor" then
            primary, line, lineTip = pane.face, F.TEXT.cursor(), nil
            F.call(pane.face, "SetWords", F.TEXT.cancel)
            F.call(pane.face, "SetKind", "secondary")
            F.call(pane.face, "SetUIEnabled", stood == true)
        elseif state == "held" then
            line, lineTip = F.TEXT.unknown(), nil
        end
        if state == "dwell" or (state == "cursor" and stood ~= true) then
            pane:RepaintAfter("dwell", (tonumber(UI.CONFIRM_SETTLE_SECONDS) or 0.4) + 0.05)
        elseif state == "pending" then
            pane:RepaintAfter("settle", (tonumber(BBB.DESTROY_SETTLE_SECONDS) or 10) + 0.1)
        end
        F.call(bar, pane.noMethod and line == nil and "Hide" or "Show")
        if primary ~= pane.face then F.call(pane.face, "Hide") end
        if bar:Primary() ~= primary then bar:SetPrimary(primary) end
        bar:SetTertiary(tertiary)
        pane.lineTip = lineTip
        F.setBlock(pane.line, line)
        F.call(pane, "Reflow")
        pane.painting = nil
        if not again and entry ~= nil and inSight(entry.id) ~= pane.inSight then pane:PaintBar(true) end
    end

    -- ── The repaint ─────────────────────────────────────────────────────────

    -- The row of the stack `guid` as the page last drew it, whichever view holds it, or nil.
    local function drawnRow(guid)
        for _, view in ipairs({ "listed", "held" }) do
            for _, row in ipairs(guid ~= nil and pane.reading and pane.reading[view] or {}) do
                if row.guid == guid then return row end
            end
        end
        return nil
    end

    -- The id Ready's mark moves to once the cast on the row `from` is confirmed: of the rows the
    -- player saw below it, the first in `order`, the one Ready shows now, that stands in the group
    -- the piece was drawn in; `groups` is what each stands in now. Never one the list had not shown,
    -- and among the rest nothing marks itself.
    local function following(from, order, groups)
        if from.group ~= "best" and from.group ~= "unpriced" then return nil end
        local below, after = {}, false
        for _, id in ipairs(pane.order) do
            if after then below[id] = true end
            if id == from.guid then after = true end
        end
        for _, id in ipairs(order) do
            if below[id] and groups[id] == from.group then return id end
        end
        return nil
    end

    -- The first row the list is showing whose materials are its best way, or nil.
    local function firstBest(order)
        for _, id in ipairs(order) do
            if pane.byId[id].row.group == "best" then return id end
        end
        return nil
    end

    function pane:Refresh()
        pane.built, pane.dirty, pane.paintDue = true, nil, nil
        -- A cast ended since the last paint, and the row it was made on as that paint drew it.
        local outcome, broken = F.ask("DestroyPressSettle")
        local from, flying = drawnRow(broken), (F.ask("DestroyPressFlying"))
        if outcome == "confirmed" then pane.cast = true end
        local reading = F.rows(drawnRow(flying))
            or { loading = false, listed = {}, held = {}, out = {}, methods = {} }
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
        -- The model sorts: at an opening, as a view is turned and after the player's own cast. Between
        -- those a row keeps its place, so no price moves one under the pointer.
        if view ~= "kept" and not pane.turned and outcome ~= "confirmed" then
            rows = F.asTheyStood(rows, pane.stood)
        end
        pane.stood = {}
        for i, row in ipairs(rows) do pane.stood[i] = row.id end
        local byId = {}
        for _, row in ipairs(rows) do byId[row.id] = row end
        pane.byId, F.shown = byId, rows
        local provider = pane:ProviderFor(view, methods)
        local fresh = pane.list:Provider() ~= provider
        -- A provider the list takes anew starts unfiltered, so its last filter is not read.
        if fresh then provider.filter = nil end
        provider:Fill(rows)
        local order, showing = provider:Showing()
        -- Ready's rows, their groups and the order it shows them in, whichever view is on screen.
        local groups, ready = {}, view == "listed" and order or {}
        for i, row in ipairs(reading.listed) do
            groups[row.guid] = row.group
            if view ~= "listed" then ready[i] = row.guid end
        end
        -- The mark moves by itself only after a confirmed cast, in Ready, and only to a row the
        -- player saw; the first of the best is marked once a showing, before any pick, and once more
        -- where the page's own mark had to leave its row.
        local moved = false
        if outcome == "confirmed" and from ~= nil and pane.selected.listed == broken then
            local id = following(from, ready, groups)
            mark("listed", id, id and from.group)
            moved = true
        end
        local selected = pane.selected[view]
        if selected ~= nil and (not showing[selected]
            or (pane.turned and selected ~= flying and (view ~= "listed" or groups[selected] ~= "best"))) then
            selected = nil
            mark(view, nil)
        elseif view == "listed" and selected ~= nil and pane.mine ~= nil and groups[selected] ~= pane.mine then
            selected, pane.autopick = nil, true
            mark(view, nil)
        end
        if selected == nil and view == "listed" and pane.autopick then
            selected = firstBest(order)
            if selected ~= nil then
                mark(view, selected, "best")
                moved = true
            end
        end
        if view == "listed" then
            if selected ~= nil then pane.autopick = false end
            pane.order = order
        end
        -- A row marked just now, one whose figures or place moved and one shown anew stand the dwell.
        if view ~= "kept" and selected ~= nil
            and (pane.turned or pane.sigs[selected] ~= F.signature(byId[selected])) then
            pane:Stamp(selected)
        end
        local top = pane.turned
        pane.turned = nil
        -- Handed over at every refill, so the columns are as wide as what they hold now, and by `hold`
        -- never narrower than they were in this showing: a cast moves no column.
        for _, column in ipairs(provider.columns) do column.hold = pane.hold end
        pane.list:SetProvider(provider)
        if reading.loading then
            pane.list:SetState("loading", { titleResolver = F.TEXT.loading })
        elseif pane.noMethod then
            local who = F.yields() and F.ask("DestroyWhoCan") or nil
            pane.list:SetState("empty", { titleResolver = who ~= nil and F.TEXT.noSpellTitle or F.TEXT.title,
                becauseResolver = function()
                    if who ~= nil then return BBB.FormatLabel("DESTROY_OTHER_CAN", "%s can.", who) end
                    return F.methodsHeld() == 1 and F.TEXT.noSpellOne() or F.TEXT.noSpellAll()
                end })
        else
            pane.list:SetState(nil)
        end
        pane.mirroring = true
        pane.list:SetSelection(selected ~= nil and { selected } or {})
        pane.mirroring = nil
        pane.painting = true
        if top then pane.list:ScrollTo(1) end
        if selected ~= nil and (top or moved) then pane.list:RevealId(selected) end
        pane.painting = nil
        -- The foot counts what the list leaves out and dates its figures, on the list's own views.
        local reasons, total = nil, 0
        if view ~= "kept" and not pane.noMethod then reasons, total = F.leftOutReasons(reading.out) end
        foot.leftOut, foot.age = reasons ~= nil, view ~= "kept" and reading.age and reading.age[view] or nil
        foot.ages = foot.age ~= nil and reading.ages[view] == true
        F.setBlock(foot.text, reasons and BBB.FormatLabel("BAG_SPACE_LEFT_OUT", "%d left out", total) or nil)
        -- Its room stays when it says nothing, so the bar over it never moves.
        F.call(foot, "Show")
        F.call(foot.tip, reasons and "Show" or "Hide")
        F.call(foot.sourceTip, foot.age ~= nil and "Show" or "Hide")
        F.layFoot(foot)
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
            mark(pane.view, nil)
        end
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
    -- Neither a lock, a change to the kept list nor one of what is still needed moves a stack.
    -- Refresh the header too.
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
    if F.callable(BBB.NeedsWatch) then BBB:NeedsWatch(choicesChanged) end
    -- An opening is as the first one was: Ready, nothing picked, and the page marks its first.
    local function onShow()
        pane.view, pane.selected, pane.mine, pane.said = "listed", {}, nil, nil
        pane.cast, pane.turned, pane.autopick, pane.hold = nil, true, true, {}
        pane.dismissed = F.ask("DestroyPressSaid")
        if pane.built or pane.dirty then pane:Refresh() end
    end
    if not F.call(pane, "HookScript", "OnShow", onShow) then F.call(pane, "SetScript", "OnShow", onShow) end
    if not F.call(pane, "HookScript", "OnHide", function() F.ask("DestroyPressSetTarget", nil) end) then
        F.call(pane, "SetScript", "OnHide", function() F.ask("DestroyPressSetTarget", nil) end)
    end
    return pane
end
