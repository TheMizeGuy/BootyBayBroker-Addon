-- UI/LootSessionFrame.lua — the loot session frame: what the character looted since login
-- or Reset, its worth, the coin picked up, gold per hour, the five items worth most and
-- the Reset press. Retail and WoW Forever only: `_Mainline.toc` alone lists this file.
--
-- It draws only what LootSession.lua's reading hands it and names no price reader. It
-- moves no money, searches nothing, sends nothing and prints nothing. Hidden until the
-- player opens it with `/bbb loot` or its Settings row, which are one switch.

local _, BBB = ...

-- The session's figure-carrying reads, taken off BBB as this file loads.
local shared = BBB._lootSessionShared
BBB._lootSessionShared = nil
if type(shared) ~= "table" then return end

local UI = BBB.UI
-- Captured as a function and resolved at call time: Locales\enUS.lua loads after this.
local label = BBB.LocaleLabel

-- The file's private functions and its state, in one table.
local F = { PAD = 10, ROW = 18, HEADER = 28, FOOT = 24, ICON = 16, ICON_GAP = 4, GAP = 12,
    STAMP_GAP = 2, LIST_GAP = 4, CLOSE = 24, WIDTH_MIN = 240, WIDTH_MAX = 420, ROWS = 5,
    NAME_BYTES = 64, MINUTE = 60, HOME_X = -24, HOME_Y = -240, gen = 0 }

function F.callable(value) return type(value) == "function" end

function F.call(object, method, ...)
    if type(object) ~= "table" then return false end
    local fn = object[method]
    if type(fn) ~= "function" then return false end
    return pcall(fn, object, ...)
end

function F.isShown(region)
    if region == nil then return false end
    local ok, shown = F.call(region, "IsShown")
    return ok and BBB.PlainValue(shown) == true
end

function F.shown() return F.isShown(F.frame) end

-- ── Words ───────────────────────────────────────────────────────────────────

F.TEXT = {
    title = function() return label("LOOT_SESSION_TITLE", "Loot session") end,
    time = function() return label("LOOT_SESSION_TIME", "Time") end,
    items = function() return label("LOOT_SESSION_ITEMS", "Items") end,
    coin = function() return label("LOOT_SESSION_COIN", "Coin") end,
    perHour = function() return label("LOOT_SESSION_PER_HOUR", "Per hour") end,
    reset = function() return label("LOOT_SESSION_RESET", "Reset") end,
    afterCut = function()
        return label("LOOT_SESSION_AFTER_CUT", "After the auction house's cut")
    end,
    anyVariant = function()
        return label("LOOT_SESSION_ANY_VARIANT", "Any variant: this one has no price of its own")
    end,
    timeHint = function()
        return label("LOOT_SESSION_TIME_HINT", "From your first loot; stops while you are"
            .. " away or at a merchant, mailbox, bank, trade or the auction house")
    end,
    vendor = function() return label("BAG_SPACE_VENDOR_PRICE", "vendor price") end,
    minBuyout = function() return label("UI_SOURCE_MIN_BUYOUT", "min buyout") end,
    market = function() return label("UI_SOURCE_MARKET", "market value") end,
    auction = function() return label("BAG_HOVER_AUCTION", "Auction house") end,
    vendorPart = function() return label("BAG_HOVER_VENDOR", "Vendor") end,
    anItem = function() return label("BAG_SPACE_AN_ITEM", "an item") end,
}

-- A lower-case source word standing as a line of its own.
function F.capital(text)
    if F.callable(UI.OpenOnCapital) then return UI.OpenOnCapital(text) or text end
    return text
end

function F.money(copper)
    if type(copper) ~= "number" or not F.callable(BBB.FormatMoneyIcons) then return nil end
    local ok, text = pcall(BBB.FormatMoneyIcons, BBB, copper)
    if ok and type(text) == "string" then return text end
    return nil
end

function F.nameArrived() F.requestPaint() end

-- A row's item name, sanitized: the link's own, else the client's, else "an item".
function F.name(model)
    local name = model.name
    if (type(name) ~= "string" or name == "") and F.callable(UI.ItemName) then
        name = UI.ItemName(model.id, F.nameArrived)
    end
    if type(name) == "string" and name ~= "" then
        local ok, safe = pcall(BBB.SafeEcho, name, F.NAME_BYTES)
        if ok and type(safe) == "string" and safe ~= "" then return safe end
    end
    return F.TEXT.anItem()
end

function F.itemText(model)
    return BBB.FormatLabel("VENDOR_DOCK_ITEM_COUNT", "%s ×%d", F.name(model), model.n)
end

function F.noneText(n)
    if n == 1 then return BBB.FormatLabel("BAG_NONE_PRICED_ONE", "no price for %d item", n) end
    return BBB.FormatLabel("BAG_NONE_PRICED_MANY", "no prices for %d items", n)
end

-- The oldest auction figure's words, or nil where the reading holds none.
function F.oldestText(r)
    local age = r.oldest and shared.ageText(r.oldest) or nil
    if age == nil then return nil end
    return BBB.FormatLabel("CRAFT_FIGURE_OLDEST", "oldest price: %s", age)
end

-- The stamp: the oldest auction figure, and how many items nothing prices where the
-- Items row does not already say it.
function F.stampText(r, none)
    local text = F.oldestText(r)
    local unpriced = tonumber(r.unpriced) or 0
    if unpriced > 0 and not none then
        local count = BBB.FormatLabel("BAG_UNPRICED_SHORT", " · %d unpriced", unpriced)
        if text ~= nil then
            text = text .. count
        else
            -- Its leading join is this client's own (BBB.JoinSeparator).
            local mark = BBB.JoinSeparator():match("^%s*(.-)%s*$")
            text = (count:gsub("^%s*" .. mark:gsub("%p", "%%%0") .. "%s*", ""))
        end
    end
    return text
end

-- ── Hovers ──────────────────────────────────────────────────────────────────

-- The shared tooltip, owned by `owner`, or nil. Nothing is read back from it: its reused
-- lines can be secret after a creature's tooltip in an instance.
function F.tip(owner)
    local tip = _G.GameTooltip
    if type(tip) ~= "table" or not F.callable(tip.SetOwner) or not F.callable(UI.TooltipLine) then
        return nil
    end
    if not pcall(tip.SetOwner, tip, owner, "ANCHOR_RIGHT") then return nil end
    return tip
end

function F.tipLeave(owner)
    local tip = _G.GameTooltip
    if type(tip) ~= "table" then return end
    local ok, current = F.call(tip, "GetOwner")
    if ok and BBB.PlainValue(current) == owner then F.call(tip, "Hide") end
end

-- An item row: what it is, its figure beside the figure's source, and that source's age.
function F.rowEnter(row)
    local model = row.model
    if type(model) ~= "table" then return end
    local tip = F.tip(row)
    if tip == nil then return end
    UI.TooltipLine(tip, "title", F.itemText(model))
    if model.basis == "vendor" then
        UI.TooltipLine(tip, "pair", F.capital(F.TEXT.vendor()), F.money(model.value))
    else
        local word = model.basis == "market" and F.TEXT.market() or F.TEXT.minBuyout()
        UI.TooltipLine(tip, "pair", F.capital(word), F.money(model.value))
        local age = shared.ageText(model)
        if age ~= nil then UI.TooltipLine(tip, "note", age) end
        UI.TooltipLine(tip, "note", F.TEXT.afterCut())
        if model.variant ~= nil and model.exact == false then
            UI.TooltipLine(tip, "note", F.TEXT.anyVariant())
        end
    end
    F.call(tip, "Show")
end

-- Items: the auction part and the vendor part, and what the auction part is read from.
function F.itemsEnter(row)
    local r = F.reading
    if type(r) ~= "table" or r.figures ~= true then return end
    local tip = F.tip(row)
    if tip == nil then return end
    local auction, vendor = tonumber(r.auction) or 0, tonumber(r.vendor) or 0
    UI.TooltipLine(tip, "pair", F.TEXT.auction(), F.money(auction))
    local oldest = F.oldestText(r)
    if auction > 0 and oldest ~= nil then UI.TooltipLine(tip, "note", oldest) end
    if auction > 0 then UI.TooltipLine(tip, "note", F.TEXT.afterCut()) end
    UI.TooltipLine(tip, "pair", F.TEXT.vendorPart(), F.money(vendor))
    local only = tonumber(r.vendorOnly) or 0
    if only == 1 then
        UI.TooltipLine(tip, "note", BBB.FormatLabel("BAG_HOVER_VENDOR_ONLY_ONE",
            "%d item has no auction price here and is counted at vendor price.", only))
    elseif only > 1 then
        UI.TooltipLine(tip, "note", BBB.FormatLabel("BAG_HOVER_VENDOR_ONLY_MANY",
            "%d items have no auction price here and are counted at vendor price.", only))
    end
    local refused = tonumber(r.refused) or 0
    if refused > 0 then
        UI.TooltipLine(tip, "note", BBB.FormatLabel("LOOT_SESSION_REFUSED",
            "Not counted: %d more (the list is full)", refused))
    end
    F.call(tip, "Show")
end

function F.timeEnter(row)
    local tip = F.tip(row)
    if tip == nil then return end
    UI.TooltipLine(tip, "line", F.TEXT.timeHint())
    F.call(tip, "Show")
end

-- ── Rows ────────────────────────────────────────────────────────────────────

function F.hover(row, enter)
    F.call(row, "EnableMouse", true)
    F.call(row, "SetScript", "OnEnter", enter)
    F.call(row, "SetScript", "OnLeave", F.tipLeave)
end

-- A figure row: its label at the left and its figure (money, or words) at the right.
function F.figureRow(frame, key, words, enter)
    local row = UI.Frame(frame, { height = F.ROW })
    if row == nil then return nil end
    row.labelFn = F.TEXT[key]
    row.label = UI.Label(row, { font = "body", color = "text.mid",
        point = { "LEFT", row, "LEFT", 0, 0 } })
    row.value = UI.MoneyText(row, { pad = false, point = { "RIGHT", row, "RIGHT", 0, 0 } })
    if words then
        row.words = UI.Label(row, { font = "body", color = words, justify = "RIGHT",
            point = { "RIGHT", row, "RIGHT", 0, 0 } })
    end
    if enter then F.hover(row, enter) end
    F.call(row, "Hide")
    return row
end

-- An item row: the item's art (its own tooltip over it), its name and count, its figure.
function F.itemRow(frame)
    local row = UI.Frame(frame, { height = F.ROW })
    if row == nil then return nil end
    F.hover(row, F.rowEnter)
    row.hover = F.callable(UI.ItemHover) and UI.ItemHover(row, { width = F.ICON,
        height = F.ICON, point = { "LEFT", row, "LEFT", 0, 0 } }) or nil
    row.icon = F.callable(UI.ItemCell) and UI.ItemCell(row.hover or row, { size = F.ICON,
        width = F.ICON, height = F.ICON, showName = false, mouse = false,
        point = { "LEFT", row, "LEFT", 0, 0 } }) or nil
    row.value = UI.MoneyText(row, { pad = false, point = { "RIGHT", row, "RIGHT", 0, 0 } })
    -- The one text the frame may cut: bounded by the figure, which is placed each paint.
    row.name = UI.Label(row, { font = "body", color = "text.hi",
        point = { { "LEFT", row, "LEFT", F.ICON + F.ICON_GAP, 0 },
            { "RIGHT", row, "RIGHT", -F.GAP, 0 } } })
    F.call(row, "Hide")
    return row
end

function F.clear(region)
    if region ~= nil then F.call(region, "Clear") end
end

function F.clearRow(row)
    if row == nil then return end
    F.clear(row.label)
    F.clear(row.value)
    F.clear(row.words)
    F.call(row, "Hide")
end

function F.setMoney(row, copper)
    if row == nil then return end
    row.label:SetResolver(row.labelFn)
    F.clear(row.words)
    F.call(row.words, "Hide")
    row.value:SetCopper(copper)
    F.call(row.value, "Show")
    F.call(row, "Show")
end

function F.setWords(row, text)
    if row == nil then return end
    if type(text) ~= "string" or text == "" or row.words == nil then return F.clearRow(row) end
    row.label:SetResolver(row.labelFn)
    F.clear(row.value)
    F.call(row.value, "Hide")
    row.words:SetResolver(function() return text end)
    F.call(row.words, "Show")
    F.call(row, "Show")
end

function F.clearItem(row)
    if row == nil then return end
    row.model = nil
    F.call(row.icon, "SetItem", nil)
    F.call(row.hover, "SetItem", nil)
    F.clear(row.name)
    F.clear(row.value)
    F.call(row, "Hide")
end

function F.setItem(row, model)
    if row == nil then return end
    row.model = model
    local item = model.link or model.id
    F.call(row.icon, "SetItem", item)
    F.call(row.hover, "SetItem", item)
    row.name:SetUntrusted(F.itemText(model))
    row.value:SetCopper(model.value)
    F.call(row, "Show")
end

-- ── Painting ────────────────────────────────────────────────────────────────

function F.width(region)
    if region == nil or not F.isShown(region) or not F.callable(UI.TextWidth) then return 0 end
    return UI.TextWidth(region, 0)
end

function F.place()
    local frame, parent = F.frame, _G.UIParent
    F.call(frame, "ClearAllPoints")
    local x, y = shared.place()
    if x ~= nil and y ~= nil then
        F.call(frame, "SetPoint", "TOPLEFT", parent, "BOTTOMLEFT", x, y)
    else
        F.call(frame, "SetPoint", "TOPRIGHT", parent, "TOPRIGHT", F.HOME_X, F.HOME_Y)
    end
end

function F.anchor(region, y)
    local frame = F.frame
    F.call(region, "ClearAllPoints")
    F.call(region, "SetPoint", "TOPLEFT", frame, "TOPLEFT", F.PAD, -y)
    F.call(region, "SetPoint", "TOPRIGHT", frame, "TOPRIGHT", -F.PAD, -y)
end

-- Every label and figure measured, the frame as wide as its widest row asks within its
-- bounds, and the rows stacked under the header. Only an item's name is ever cut.
function F.layout()
    local frame = F.frame
    local okClose, close = F.call(frame.header.close, "GetWidth")
    close = okClose and BBB.PlainValue(close) or nil
    local widest = F.width(frame.header.title) + F.GAP
        + (type(close) == "number" and close or F.CLOSE)
    for _, row in ipairs(frame._figureRows) do
        if F.isShown(row) then
            local figure = F.isShown(row.value) and row.value or row.words
            widest = math.max(widest, F.width(row.label) + F.GAP + F.width(figure))
        end
    end
    for _, row in ipairs(frame._itemRows) do
        if F.isShown(row) then
            widest = math.max(widest, F.ICON + F.ICON_GAP + F.width(row.name) + F.GAP
                + F.width(row.value))
        end
    end
    local okReset, resetWidth = F.call(frame.reset, "GetWidth")
    if okReset and type(resetWidth) == "number" then widest = math.max(widest, resetWidth) end
    local width = math.ceil(widest + 2 * F.PAD)
    width = math.max(F.WIDTH_MIN, math.min(F.WIDTH_MAX, width))
    F.call(frame, "SetWidth", width)
    local y = F.HEADER
    for _, row in ipairs(frame._figureRows) do
        if F.isShown(row) then
            F.anchor(row, y)
            y = y + F.ROW
        end
    end
    local stamp = frame.stamp
    if F.isShown(stamp) then
        F.call(stamp, "SetTextWidth", width - 2 * F.PAD)
        F.anchor(stamp, y + F.STAMP_GAP)
        local ok, height = F.call(stamp, "ContentHeight")
        y = y + F.STAMP_GAP + (ok and tonumber(height) or 0)
    end
    local listed = false
    for _, row in ipairs(frame._itemRows) do
        if F.isShown(row) then
            if not listed then
                y = y + F.LIST_GAP
                listed = true
            end
            F.anchor(row, y)
            F.call(row.name, "ClearAllPoints")
            F.call(row.name, "SetPoint", "LEFT", row, "LEFT", F.ICON + F.ICON_GAP, 0)
            F.call(row.name, "SetPoint", "RIGHT", row, "RIGHT", -(F.width(row.value) + F.GAP), 0)
            y = y + F.ROW
        end
    end
    y = y + F.LIST_GAP
    F.call(frame.reset, "ClearAllPoints")
    F.call(frame.reset, "SetPoint", "TOPLEFT", frame, "TOPLEFT", F.PAD, -y)
    y = y + F.FOOT
    F.call(frame, "SetHeight", y + F.PAD)
end

-- The next repaint on the session's next whole minute, while shown and while the session
-- has time: the Time row and the rate move with it, and the stamp's age.
function F.armTick(r)
    if F.ticking or type(r.clock) ~= "number" or not F.callable(BBB.ClientAfter) then return end
    local gen = F.gen
    F.ticking = true
    local armed = BBB.ClientAfter(F.MINUTE - (r.clock % F.MINUTE), function()
        if gen ~= F.gen then return end
        F.ticking = nil
        F.paint()
    end)
    if not armed then F.ticking = nil end
end

-- A vendor value the client has not read yet arrives with the item's data.
function F.listenItems(on)
    on = on == true
    if F.events == nil or F.itemsHeard == on then return end
    F.itemsHeard = on
    F.call(F.events, on and "RegisterEvent" or "UnregisterEvent", "GET_ITEM_INFO_RECEIVED")
end

-- Loot can reorder the rows or change a price without moving the pointer.
function F.refreshTip(frame)
    local tip = _G.GameTooltip
    if not F.isShown(tip) then return end
    local ok, held = F.call(tip, "GetOwner")
    local owner = ok and BBB.PlainValue(held) or nil
    if not owner then return end
    if owner == frame.items then
        if F.isShown(owner) then F.itemsEnter(owner) else F.tipLeave(owner) end
        return
    end
    for _, row in ipairs(frame._itemRows) do
        if owner == row then
            if row.model then F.rowEnter(row) else F.tipLeave(row) end
            return
        end
    end
end

function F.paint()
    F.paintDue = nil
    if F.frame == nil or not F.shown() then return end
    local ok, r = pcall(shared.reading)
    if not ok or type(r) ~= "table" then return end
    F.reading = r
    local frame = F.frame
    local figures = r.figures == true
    local span = type(r.clock) == "number" and BBB.AgeSpanText(r.clock, { units = 2 }) or nil
    F.setWords(frame.time, span)
    local unpriced = tonumber(r.unpriced) or 0
    local none = figures and (tonumber(r.items) or 0) == 0 and unpriced > 0
    if not figures then
        F.clearRow(frame.items)
    elseif none then
        F.setWords(frame.items, F.noneText(unpriced))
    else
        F.setMoney(frame.items, tonumber(r.items) or 0)
    end
    F.setMoney(frame.coin, tonumber(r.coin) or 0)
    if figures and type(r.perHour) == "number" then
        F.setMoney(frame.perHour, r.perHour)
    else
        F.clearRow(frame.perHour)
    end
    local stamp = figures and F.stampText(r, none) or nil
    if stamp ~= nil then
        frame.stamp:SetResolver(function() return stamp end)
        F.call(frame.stamp, "Show")
    else
        frame.stamp:Clear()
        F.call(frame.stamp, "Hide")
    end
    local auction = false
    local rows = type(r.rows) == "table" and r.rows or {}
    for i, row in ipairs(frame._itemRows) do
        local model = figures and rows[i] or nil
        if type(model) == "table" and type(model.value) == "number" then
            F.setItem(row, model)
            if model.basis ~= "vendor" then auction = true end
        else
            F.clearItem(row)
        end
    end
    F.layout()
    F.refreshTip(frame)
    if figures and (auction or (tonumber(r.auction) or 0) > 0) and F.callable(UI.ArmPriceRetraction) then
        UI.ArmPriceRetraction(frame, F.paint, true)
    elseif F.callable(UI.StandDownPriceRetraction) then
        UI.StandDownPriceRetraction(frame)
    end
    F.listenItems(r.unread == true)
    F.armTick(r)
end

-- One repaint per frame for whatever asked.
function F.requestPaint()
    if F.paintDue or F.frame == nil or not F.shown() then return end
    F.paintDue = true
    if F.callable(BBB.ClientAfter) and BBB.ClientAfter(0, F.paint) then return end
    F.paint()
end

-- ── Building ────────────────────────────────────────────────────────────────

function F.onDragStop(frame)
    F.call(frame, "StopMovingOrSizing")
    F.call(frame, "SetUserPlaced", false)
    local _, left = F.call(frame, "GetLeft")
    local _, top = F.call(frame, "GetTop")
    left, top = BBB.PlainValue(left), BBB.PlainValue(top)
    if type(left) == "number" and type(top) == "number" and shared.setPlace(left, top) then
        F.place()
    end
end

function F.buildHeader(frame)
    local header = UI.Frame(frame, { height = F.HEADER,
        point = { { "TOPLEFT", frame, "TOPLEFT", 0, 0 }, { "TOPRIGHT", frame, "TOPRIGHT", 0, 0 } } })
    if header == nil then return nil end
    F.call(header, "EnableMouse", true)
    if F.call(frame, "SetMovable", true) and F.callable(header.RegisterForDrag) then
        pcall(header.RegisterForDrag, header, "LeftButton")
        F.call(header, "SetScript", "OnDragStart", function() F.call(frame, "StartMoving") end)
        F.call(header, "SetScript", "OnDragStop", function() F.onDragStop(frame) end)
    end
    header.title = UI.Label(header, { font = "head", color = "text.head",
        point = { "LEFT", header, "LEFT", F.PAD, 0 } })
    if header.title then header.title:SetResolver(F.TEXT.title) end
    header.close = UI.Button(header, { kind = "ghost", native = true,
        templates = { "UIPanelCloseButton" }, caption = "CLOSE", sound = "windowClose",
        point = { "RIGHT", header, "RIGHT", -4, 0 }, onClick = F.onClose })
    if header.close ~= nil and F.callable(UI.NativeTemplate)
        and UI.NativeTemplate(header.close) ~= nil then
        F.call(header.close, "SetCaption", nil)
        F.call(header.close.caption, "Hide")
        F.call(header.close, "SetSize", F.CLOSE, F.CLOSE)
    elseif header.close ~= nil then
        F.call(header.close, "SetWidth", 64)
    end
    return header
end

function F.build()
    if F.frame ~= nil then return true end
    if not (F.callable(UI.Panel) and F.callable(UI.Frame) and F.callable(UI.Label)
        and F.callable(UI.MoneyText) and F.callable(UI.TextBlock) and F.callable(UI.Button)) then
        return false
    end
    local frame = UI.Panel(_G.UIParent, { width = F.WIDTH_MIN, height = 120 })
    if frame == nil then return false end
    F.call(frame, "Hide")
    F.call(frame, "EnableMouse", true)
    F.call(frame, "SetClampedToScreen", true)
    F.call(frame, "SetFrameStrata", "LOW")
    F.frame = frame
    frame.header = F.buildHeader(frame)
    if frame.header == nil then
        F.frame = nil
        return false
    end
    frame.time = F.figureRow(frame, "time", "text.hi", F.timeEnter)
    frame.items = F.figureRow(frame, "items", "text.low", F.itemsEnter)
    frame.coin = F.figureRow(frame, "coin")
    frame.perHour = F.figureRow(frame, "perHour")
    frame._figureRows = { frame.time, frame.items, frame.coin, frame.perHour }
    frame.stamp = UI.TextBlock(frame, { maxLines = 2, font = "small", color = "text.low" })
    F.call(frame.stamp, "Hide")
    frame._itemRows = {}
    for i = 1, F.ROWS do
        local row = F.itemRow(frame)
        frame["item" .. i] = row
        frame._itemRows[i] = row
    end
    frame.reset = UI.Button(frame, { kind = "ghost", fit = true, minWidth = 64,
        key = "LOOT_SESSION_RESET", fallback = F.TEXT.reset(), onClick = F.onReset })
    local okEvents, events = pcall(_G.CreateFrame, "Frame")
    F.events = okEvents and events or nil
    F.call(F.events, "SetScript", "OnEvent", function() F.requestPaint() end)
    if not F.call(frame, "HookScript", "OnHide", F.onHide) then
        F.call(frame, "SetScript", "OnHide", F.onHide)
    end
    if not F.call(frame, "HookScript", "OnShow", F.onShow) then
        F.call(frame, "SetScript", "OnShow", F.onShow)
    end
    -- A delivery, a paste, a peer snapshot or the player's own sweep moved prices.
    if F.callable(BBB.RegisterPriceSourcesListener) then
        pcall(BBB.RegisterPriceSourcesListener, BBB, F.requestPaint)
    end
    if F.callable(BBB.RegisterScanSnapshotListener) then
        pcall(BBB.RegisterScanSnapshotListener, BBB, F.requestPaint)
    end
    return true
end

-- ── Showing and hiding ──────────────────────────────────────────────────────

function F.show()
    if BBB.LOOT_SESSION_ENABLED == false or not F.build() then return false end
    if not shared.setOpen(true) then return false end
    if not F.shown() then
        F.place()
        F.showing = true
        F.call(F.frame, "Show")
        F.showing = nil
    end
    F.paint()
    return true
end

function F.hide()
    shared.setOpen(false)
    if F.frame ~= nil then F.call(F.frame, "Hide") end
    return true
end

-- Shown again with its parent (the interface hidden and shown): drawn afresh.
function F.onShow()
    if F.showing then return end
    F.paint()
end

-- Every figure goes with the frame: a hidden region still carries its words.
function F.onHide()
    local frame = F.frame
    F.gen = F.gen + 1
    F.ticking, F.paintDue, F.reading = nil, nil, nil
    F.listenItems(false)
    for _, row in ipairs(frame._figureRows) do
        F.tipLeave(row)
        F.clearRow(row)
    end
    for _, row in ipairs(frame._itemRows) do
        F.tipLeave(row)
        F.clearItem(row)
    end
    F.clear(frame.stamp)
    F.call(frame.stamp, "Hide")
    if F.callable(UI.StandDownPriceRetraction) then UI.StandDownPriceRetraction(frame) end
end

-- The close button is the Settings row's switch.
function F.onClose()
    if F.callable(BBB.SetPreference) then
        local ok, done = pcall(BBB.SetPreference, BBB, "loot.session", false)
        if ok and done == true then return end
    end
    F.hide()
end

function F.onReset()
    if F.callable(BBB.LootSessionReset) then pcall(BBB.LootSessionReset, BBB) end
    F.requestPaint()
end

shared.onChange = function() F.requestPaint() end

-- Left open, it comes back with the world: after a reload, a zone change or a login.
shared.onEnterWorld = function()
    if shared.open() then F.show() end
end

if F.callable(BBB.RegisterPreference) then
    BBB:RegisterPreference({
        -- On the bag space switch's line.
        id = "loot.session", page = "game", group = "bags", kind = "toggle", default = false,
        beside = "bags.space", command = "/bbb loot",
        offered = function() return BBB.LOOT_SESSION_ENABLED ~= false end,
        read = function() return shared.open() end,
        write = function(_, on)
            if on then return F.show() end
            return F.hide()
        end,
        label = function() return label("PREF_LOOT_SESSION_LABEL", "Loot session") end,
        text = function() return label("PREF_LOOT_SESSION", "Loot session window") end,
        hint = function()
            return label("PREF_LOOT_SESSION_HINT",
                "Values what you loot and the coin you pick up since you logged in.")
        end,
    })
end

--- The frame once it was first shown, else nil: for a picture or a test to read.
function UI.LootSessionFrame()
    return F.frame
end

--- `/bbb loot`: the frame shown, or hidden where it stands, through its Settings switch.
--- Answers whether it moved.
function BBB.LootSessionToggle()
    if BBB.LOOT_SESSION_ENABLED == false or not F.callable(BBB.SetPreference) then return false end
    local ok, done = pcall(BBB.SetPreference, BBB, "loot.session", not F.shown())
    return ok and done == true
end
