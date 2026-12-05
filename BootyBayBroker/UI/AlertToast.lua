-- UI/AlertToast.lua — the price alert toast: one note when a figure of the player's own
-- crosses a line the player set on a starred item (PriceAlerts.lua). Retail and WoW Forever
-- only: `_Mainline.toc` alone lists this file.
--
-- It draws only what the model's seam hands it and names no price reader. It plays no
-- sound and prints nothing; crossings that arrive while it stands join it, so one toast
-- stands at a time. Its one press puts the item on a Shopping list at the line, where Buy
-- next checks every purchase live; it buys nothing itself.

local _, BBB = ...

local UI = BBB.UI
if type(UI) ~= "table" then return end

-- The model's seam, handed over once by PriceAlerts.lua, which loads after this file.
local shared = nil
-- Captured as a function and resolved at call time.
local label = BBB.LocaleLabel

-- The file's private functions and its state, in one table.
local F = { PAD = 10, HEADER = 24, ROW = 20, ICON = 16, ICON_GAP = 6, GAP = 12, CLOSE = 22,
    WIDTH_MIN = 240, WIDTH_MAX = 340, NOTE_GAP = 2, PRESS_GAP = 6, PRESS = 22, NAME_BYTES = 80,
    HOME_Y = -132, STAND_SECONDS = 20, HOVER_WAIT = 2, HOVER_LIMIT = 10, gen = 0,
    pending = {} }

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

function F.money(copper)
    if type(copper) ~= "number" or not F.callable(BBB.FormatMoneyIcons) then return nil end
    local ok, text = pcall(BBB.FormatMoneyIcons, BBB, copper)
    if ok and type(text) == "string" then return text end
    return nil
end

function F.title(n)
    if n > 1 then return BBB.FormatLabel("ALERT_TOAST_TITLE_MANY", "%d price alerts", n) end
    return label("ALERT_TOAST_TITLE", "Price alert")
end

function F.basisWord(crossing)
    local word
    if crossing.basis == "market" then
        word = label("UI_SOURCE_MARKET", "market value")
    else
        word = label("UI_SOURCE_MIN_BUYOUT", "min buyout")
    end
    if F.callable(UI.OpenOnCapital) then return UI.OpenOnCapital(word) or word end
    return word
end

-- Which line was crossed, as the player set it: "Under 5g" / "Over 8g".
function F.lineText(crossing)
    local money = F.money(crossing.line)
    if money == nil then return nil end
    if crossing.side == "below" then
        return BBB.FormatLabel("ALERT_TOAST_UNDER", "Under %s", money)
    end
    return BBB.FormatLabel("ALERT_TOAST_OVER", "Over %s", money)
end

-- The line and the figure's source and age, joined; the line alone where the age cannot be
-- told.
function F.noteText(crossing)
    local line = F.lineText(crossing)
    local age = shared.ageText(crossing)
    if line == nil then return age end
    if age == nil then return line end
    return line .. BBB.JoinSeparator() .. age
end

function F.nameArrived() F.paint() end

function F.name(crossing)
    local name = shared.name(crossing, F.nameArrived)
    if type(name) == "string" and name ~= "" then
        local ok, safe = pcall(BBB.SafeEcho, name, F.NAME_BYTES)
        if ok and type(safe) == "string" and safe ~= "" then return safe end
    end
    return label("BAG_SPACE_AN_ITEM", "an item")
end

-- ── Hovers ──────────────────────────────────────────────────────────────────

-- The shared tooltip, owned by `owner`, or nil. Nothing is read back from it.
function F.tip(owner)
    local tip = _G.GameTooltip
    if type(tip) ~= "table" or not F.callable(tip.SetOwner) or not F.callable(UI.TooltipLine) then
        return nil
    end
    if not pcall(tip.SetOwner, tip, owner, "ANCHOR_BOTTOM") then return nil end
    return tip
end

function F.tipLeave(owner)
    local tip = _G.GameTooltip
    if type(tip) ~= "table" then return end
    local ok, current = F.call(tip, "GetOwner")
    if ok and BBB.PlainValue(current) == owner then F.call(tip, "Hide") end
end

-- Every crossing the toast holds, newest batch first: the item, its figure, the line and
-- the figure's source and age.
function F.bodyEnter(region)
    F.hovered = true
    local tip = F.tip(region)
    if tip == nil then return end
    UI.TooltipLine(tip, "title", F.title(#F.pending))
    for i, crossing in ipairs(F.pending) do
        if i > F.HOVER_LIMIT then
            UI.TooltipLine(tip, "note", BBB.FormatLabel("ALERT_TOAST_MORE", "%d more",
                #F.pending - F.HOVER_LIMIT))
            break
        end
        UI.TooltipLine(tip, "pair", F.name(crossing), F.money(crossing.figure))
        local note = F.noteText(crossing)
        if note ~= nil then UI.TooltipLine(tip, "note", note) end
    end
    F.call(tip, "Show")
end

function F.bodyLeave(region)
    F.hovered = nil
    F.tipLeave(region)
end

-- ── Painting ────────────────────────────────────────────────────────────────

function F.width(region)
    if region == nil or not F.isShown(region) or not F.callable(UI.TextWidth) then return 0 end
    return UI.TextWidth(region, 0)
end

function F.anchor(region, y, left)
    local frame = F.frame
    F.call(region, "ClearAllPoints")
    F.call(region, "SetPoint", "TOPLEFT", frame, "TOPLEFT", F.PAD + (left or 0), -y)
    F.call(region, "SetPoint", "TOPRIGHT", frame, "TOPRIGHT", -F.PAD, -y)
end

-- The toast as wide as its widest line asks within its bounds; only the item's name is
-- ever cut, and the note wraps to two lines.
function F.layout()
    local frame = F.frame
    local okClose, close = F.call(frame.close, "GetWidth")
    close = okClose and BBB.PlainValue(close) or nil
    local closeWidth = type(close) == "number" and close or F.CLOSE
    local widest = F.width(frame.title) + F.GAP + closeWidth
    widest = math.max(widest, F.ICON + F.ICON_GAP + F.width(frame.name))
    widest = math.max(widest, F.width(frame.basis) + F.GAP + F.width(frame.figure))
    if F.isShown(frame.shop) then
        local okPress, press = F.call(frame.shop, "GetWidth")
        press = okPress and BBB.PlainValue(press) or nil
        if type(press) == "number" then widest = math.max(widest, press) end
    end
    local width = math.ceil(widest + 2 * F.PAD)
    width = math.max(F.WIDTH_MIN, math.min(F.WIDTH_MAX, width))
    F.call(frame, "SetWidth", width)
    local y = F.HEADER
    F.anchor(frame.item, y)
    F.call(frame.name, "ClearAllPoints")
    F.call(frame.name, "SetPoint", "LEFT", frame.item, "LEFT", F.ICON + F.ICON_GAP, 0)
    F.call(frame.name, "SetPoint", "RIGHT", frame.item, "RIGHT", 0, 0)
    y = y + F.ROW
    F.anchor(frame.figureRow, y)
    y = y + F.ROW
    if F.isShown(frame.note) then
        F.call(frame.note, "SetTextWidth", width - 2 * F.PAD)
        F.anchor(frame.note, y + F.NOTE_GAP)
        local ok, height = F.call(frame.note, "ContentHeight")
        y = y + F.NOTE_GAP + (ok and tonumber(height) or 0)
    end
    if F.isShown(frame.shop) then
        F.call(frame.shop, "ClearAllPoints")
        F.call(frame.shop, "SetPoint", "TOPLEFT", frame, "TOPLEFT", F.PAD, -(y + F.PRESS_GAP))
        y = y + F.PRESS_GAP + F.PRESS
    elseif F.isShown(frame.result) then
        F.call(frame.result, "SetTextWidth", width - 2 * F.PAD)
        F.anchor(frame.result, y + F.PRESS_GAP)
        local ok, height = F.call(frame.result, "ContentHeight")
        y = y + F.PRESS_GAP + (ok and tonumber(height) or 0)
    end
    F.call(frame, "SetHeight", y + F.PAD)
end

function F.setBlock(block, text)
    if type(text) == "string" and text ~= "" then
        block:SetResolver(function() return text end)
        F.call(block, "Show")
    else
        F.call(block, "Clear")
        F.call(block, "Hide")
    end
end

-- The first crossing is the one drawn: its item, its figure and its words, and the press
-- where one is offered and has not been pressed. The press acts on the crossing drawn.
function F.paint()
    if F.frame == nil or not F.shown() then return end
    local crossing = F.pending[1]
    if crossing == nil then return F.hide() end
    F.drawn = crossing
    local frame = F.frame
    frame.title:SetResolver(function() return F.title(#F.pending) end)
    F.call(frame.icon, "SetItem", crossing.itemId)
    F.call(frame.hover, "SetItem", crossing.itemId)
    frame.name:SetUntrusted(F.name(crossing))
    frame.basis:SetResolver(function() return F.basisWord(crossing) end)
    frame.figure:SetCopper(crossing.figure)
    F.setBlock(frame.note, F.noteText(crossing))
    local result = F.results[crossing]
    if result ~= nil then
        F.call(frame.shop, "Hide")
        F.setBlock(frame.result, result)
    elseif shared.canShop(crossing) then
        F.call(frame.result, "Clear")
        F.call(frame.result, "Hide")
        F.call(frame.shop, "Show")
    else
        F.call(frame.shop, "Hide")
        F.call(frame.result, "Clear")
        F.call(frame.result, "Hide")
    end
    F.layout()
    if F.callable(UI.ArmPriceRetraction) then UI.ArmPriceRetraction(frame, F.retract, true) end
end

-- A figure whose source no longer answers leaves the toast; one with nothing left hides it.
function F.retract()
    local kept = {}
    for _, crossing in ipairs(F.pending) do
        if shared.stillPriced(crossing) and shared.stillAlerted(crossing) then
            kept[#kept + 1] = crossing
        end
    end
    F.pending = kept
    if #kept == 0 then return F.hide() end
    F.paint()
end

-- ── Showing and hiding ──────────────────────────────────────────────────────

-- The toast stands STAND_SECONDS from its last batch, longer while the pointer is on it.
function F.armStand()
    if not F.callable(BBB.ClientAfter) then return end
    F.gen = F.gen + 1
    local gen = F.gen
    local function due()
        if gen ~= F.gen or not F.shown() then return end
        if F.hovered then
            BBB.ClientAfter(F.HOVER_WAIT, due)
            return
        end
        F.hide()
    end
    BBB.ClientAfter(F.STAND_SECONDS, due)
end

-- A batch of crossings from the model. A toast standing keeps the crossing it draws in
-- front, so nothing moves under the pointer, and the batch joins next, before the older
-- ones; a new toast leads with the batch.
function F.onFire(batch)
    if type(batch) ~= "table" or #batch == 0 or not F.build() then return end
    local merged = {}
    local drawn = F.shown() and F.pending[1] or nil
    if drawn ~= nil then merged[1] = drawn end
    for _, crossing in ipairs(batch) do merged[#merged + 1] = crossing end
    for i, crossing in ipairs(F.pending) do
        if not (i == 1 and drawn ~= nil) then merged[#merged + 1] = crossing end
    end
    F.pending = merged
    if not F.shown() then
        F.call(F.frame, "ClearAllPoints")
        F.call(F.frame, "SetPoint", "TOP", _G.UIParent, "TOP", 0, F.HOME_Y)
        F.call(F.frame, "Show")
    end
    F.armStand()
    F.paint()
end

function F.hide()
    F.gen = F.gen + 1
    F.pending, F.results, F.hovered = {}, setmetatable({}, { __mode = "k" }), nil
    F.drawn = nil
    if F.frame ~= nil then F.call(F.frame, "Hide") end
    return true
end

-- Every word goes with the toast: a hidden region still carries its text.
function F.onHide()
    local frame = F.frame
    F.tipLeave(frame)
    for _, region in ipairs({ frame.title, frame.name, frame.basis, frame.figure, frame.note,
        frame.result }) do
        F.call(region, "Clear")
    end
    F.call(frame.icon, "SetItem", nil)
    F.call(frame.hover, "SetItem", nil)
    if F.callable(UI.StandDownPriceRetraction) then UI.StandDownPriceRetraction(frame) end
end

-- The press: the drawn item onto a Shopping list at its line, then what the list said. A
-- line already holding it is only picked.
function F.onShop()
    local crossing = F.drawn
    if crossing == nil or crossing ~= F.pending[1] then return end
    local key, held, sentence = shared.shop(crossing)
    if key ~= nil then
        local list = shared.listName(key)
        if held then
            F.results[crossing] = BBB.FormatLabel("ALERT_TOAST_ALREADY_ON", "Already on %s",
                list or label("UI_NAV_SHOPPING", "Shopping"))
        elseif list ~= nil then
            F.results[crossing] = BBB.FormatLabel("ALERT_TOAST_ADDED_TO", "Added to %s", list)
        else
            F.results[crossing] = label("ALERT_TOAST_ADDED", "Added to Shopping")
        end
    elseif type(sentence) == "string" and sentence ~= "" then
        F.results[crossing] = sentence
    end
    F.paint()
end

-- A star or a line the player took away takes its crossings with it.
function F.onAlertsChanged()
    if not F.shown() then return end
    local kept = {}
    for _, crossing in ipairs(F.pending) do
        if shared.stillAlerted(crossing) then kept[#kept + 1] = crossing end
    end
    F.pending = kept
    if #kept == 0 then return F.hide() end
    F.paint()
end

-- ── Building ────────────────────────────────────────────────────────────────

function F.build()
    if F.frame ~= nil then return true end
    if not (F.callable(UI.Panel) and F.callable(UI.Frame) and F.callable(UI.Label)
        and F.callable(UI.MoneyText) and F.callable(UI.TextBlock) and F.callable(UI.Button)) then
        return false
    end
    local frame = UI.Panel(_G.UIParent, { width = F.WIDTH_MIN, height = 100 })
    if frame == nil then return false end
    F.call(frame, "Hide")
    F.call(frame, "SetFrameStrata", "HIGH")
    F.call(frame, "SetClampedToScreen", true)
    F.frame = frame
    -- The toast's own ground takes the hover that lists what it holds; its presses sit over
    -- it and keep their own.
    F.call(frame, "EnableMouse", true)
    F.call(frame, "SetScript", "OnEnter", F.bodyEnter)
    F.call(frame, "SetScript", "OnLeave", F.bodyLeave)
    frame.title = UI.Label(frame, { font = "head", color = "text.head",
        point = { "TOPLEFT", frame, "TOPLEFT", F.PAD, -((F.HEADER - 12) / 2) } })
    frame.close = UI.Button(frame, { kind = "ghost", native = true,
        templates = { "UIPanelCloseButton" }, caption = "CLOSE", sound = "windowClose",
        point = { "TOPRIGHT", frame, "TOPRIGHT", -2, -1 }, onClick = F.hide })
    if frame.close ~= nil and F.callable(UI.NativeTemplate)
        and UI.NativeTemplate(frame.close) ~= nil then
        F.call(frame.close, "SetCaption", nil)
        F.call(frame.close.caption, "Hide")
        F.call(frame.close, "SetSize", F.CLOSE, F.CLOSE)
    elseif frame.close ~= nil then
        F.call(frame.close, "SetWidth", 64)
    end
    frame.item = UI.Frame(frame, { height = F.ROW })
    frame.hover = F.callable(UI.ItemHover) and UI.ItemHover(frame.item, { width = F.ICON,
        height = F.ICON, point = { "LEFT", frame.item, "LEFT", 0, 0 } }) or nil
    frame.icon = F.callable(UI.ItemCell) and UI.ItemCell(frame.hover or frame.item,
        { size = F.ICON, width = F.ICON, height = F.ICON, showName = false, mouse = false,
            point = { "LEFT", frame.item, "LEFT", 0, 0 } }) or nil
    -- The one text the toast may cut: bounded by the toast's right edge.
    frame.name = UI.Label(frame.item, { font = "body", color = "text.hi" })
    frame.figureRow = UI.Frame(frame, { height = F.ROW })
    frame.basis = UI.Label(frame.figureRow, { font = "body", color = "text.mid",
        point = { "LEFT", frame.figureRow, "LEFT", 0, 0 } })
    frame.figure = UI.MoneyText(frame.figureRow, { pad = false,
        point = { "RIGHT", frame.figureRow, "RIGHT", 0, 0 } })
    frame.note = UI.TextBlock(frame, { maxLines = 2, font = "small", color = "text.low" })
    F.call(frame.note, "Hide")
    frame.shop = UI.Button(frame, { kind = "secondary", fit = true, minWidth = 64,
        key = "ALERT_TOAST_SHOP", fallback = label("ALERT_TOAST_SHOP", "Add to Shopping"),
        onClick = F.onShop })
    F.call(frame.shop, "Hide")
    frame.result = UI.TextBlock(frame, { maxLines = 2, font = "small", color = "text.mid" })
    F.call(frame.result, "Hide")
    F.results = setmetatable({}, { __mode = "k" })
    if not F.call(frame, "HookScript", "OnHide", F.onHide) then
        F.call(frame, "SetScript", "OnHide", F.onHide)
    end
    return true
end

--- PriceAlerts.lua's hand-over of its seam at its load: the toast keeps it, answers the
--- model's batches and hears its changes, and the call goes, so nothing else is handed it.
function UI.BindAlertToast(seam)
    UI.BindAlertToast = nil
    if type(seam) ~= "table" then return false end
    shared = seam
    shared.onFire = F.onFire
    shared.hide = F.hide
    if F.callable(BBB.RegisterAlertsChanged) then
        BBB:RegisterAlertsChanged("UI/AlertToast.lua", F.onAlertsChanged)
    end
    return true
end

--- The toast once it was first built, else nil: for a picture or a test to read.
function UI.AlertToast()
    return F.frame
end
