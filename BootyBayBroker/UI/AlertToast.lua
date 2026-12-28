-- UI/AlertToast.lua — the one card that tells the player something unasked: a figure of their
-- own crossed a line they set on a starred item (PriceAlerts.lua) or came down to a max price they
-- typed on a list (ListAlerts.lua), whose press opens that list on its line, or a craft's cooldown
-- ended (Cooldowns.lua). Retail and WoW Forever only: `_Mainline.toc` alone lists this file.
--
-- One card stands at a time and the two kinds wait for each other; both wait out a fight, a
-- cooldown's also an instance. The card draws only what a model's seam hands it, names no
-- price reader, plays no sound and prints nothing. A price alert's press puts the item on a
-- Shopping list at the line, where Buy next checks every purchase live; a cooldown's opens our
-- Crafting page on the craft and, by the game's own button laid over it (ProfessionOpen.lua), its
-- profession's window in the same click. Neither buys or makes anything.

local _, BBB = ...

local UI = BBB.UI
if type(UI) ~= "table" then return end

local label = BBB.LocaleLabel

-- `seams`: each kind's model. `waiting`: the entries no card draws now. `left`: the seconds a card
-- put away still had.
local F = { PAD = 10, HEADER = 24, ROW = 20, ICON = 16, ICON_GAP = 6, GAP = 12, CLOSE = 22,
    WIDTH_MIN = 240, WIDTH_MAX = 340, NOTE_GAP = 2, NOTE_LINES = 3, PRESS_GAP = 6, PRESS = 22,
    NAME_BYTES = 80,
    HOME_Y = -132, STAND_SECONDS = 20, LEAST_SECONDS = 3, HOVER_WAIT = 2, HOVER_LIMIT = 10,
    LOGIN_SECONDS = 8, ENTER_SECONDS = 2, NEXT_SECONDS = 1, DWELL_SECONDS = 0.4, PART_SECONDS = 3,
    gen = 0,
    KINDS = { "price", "cooldown" }, HOMES = { neighborhood = true, interior = true },
    seams = {}, pending = {}, left = {},
    waiting = { price = {}, cooldown = {} }, results = setmetatable({}, { __mode = "k" }) }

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

function F.seam() return F.seams[F.kind] end

function F.clock()
    return tonumber(BBB.PlainValue(BBB.ClientCall(rawget(_G, "GetTime")))) or 0
end

-- ── Words ───────────────────────────────────────────────────────────────────

function F.money(copper)
    if type(copper) ~= "number" or not F.callable(BBB.FormatMoneyIcons) then return nil end
    local ok, text = pcall(BBB.FormatMoneyIcons, BBB, math.abs(copper))
    if not ok or type(text) ~= "string" then return nil end
    return copper < 0 and "-" .. text or text
end

function F.title(n)
    if F.kind == "cooldown" then
        if n > 1 then
            return BBB.FormatLabel("COOLDOWN_CARD_TITLE_MANY", "%d cooldowns ready", n)
        end
        return label("COOLDOWN_CARD_TITLE", "Cooldown ready")
    end
    if n > 1 then return BBB.FormatLabel("ALERT_TOAST_TITLE_MANY", "%d price alerts", n) end
    return label("ALERT_TOAST_TITLE", "Price alert")
end

function F.capital(words)
    return F.callable(UI.OpenOnCapital) and UI.OpenOnCapital(words) or words
end

function F.basisWord(crossing)
    if crossing.basis == "market" then return F.capital(label("UI_SOURCE_MARKET", "market value")) end
    if F.seam().lone(crossing) then
        return F.capital(label("MARKET_DEAL_ONE_CHEAP", "one cheap listing"))
    end
    return F.capital(label("UI_SOURCE_MIN_BUYOUT", "min buyout"))
end

-- Which line was crossed, as the player set it: "Your price: 5g" for the one they wait to buy
-- at, "Over 8g" for the other. An item on Watch with no max price waited for any listing at all.
function F.lineText(crossing)
    if crossing.line == nil then return label("ALERT_TOAST_LISTED", "Now listed") end
    local money = F.money(crossing.line)
    if money == nil then return nil end
    if crossing.side == "below" then
        return BBB.FormatLabel("ALERT_TOAST_YOUR_PRICE", "Your price: %s", money)
    end
    return BBB.FormatLabel("ALERT_TOAST_OVER", "Over %s", money)
end

-- Under a price alert: when and where the figure was read, then the line it crossed. Under a
-- cooldown: the oldest price behind its profit, or whose cooldown it is. On the hover it is one
-- line, and names the figure where that is not simply the item's price.
function F.noteText(entry, hover)
    local parts = {}
    if F.kind == "cooldown" then
        if not entry.self then return F.whose(entry) end
        if entry.age == nil then return nil end
        if hover then parts[1] = label("CRAFT_COL_PROFIT", "Profit each") end
        parts[#parts + 1] = entry.dated
            and BBB.FormatLabel("CRAFT_FIGURE_OLDEST", "oldest price: %s", entry.age) or entry.age
    else
        if hover and F.seam().lone(entry) then parts[1] = F.basisWord(entry) end
        parts[#parts + 1] = F.seam().ageText(entry)
        parts[#parts + 1] = F.lineText(entry)
    end
    if #parts == 0 then return nil end
    return F.capital(table.concat(parts, hover and BBB.JoinSeparator() or "\n"))
end

function F.whose(card)
    return BBB.FormatLabel("COOLDOWN_CARD_ON", "On %s", card.character)
end

function F.nameArrived() F.paint() end

function F.name(entry, brief)
    local name = F.seam().name(entry, F.nameArrived, brief)
    if type(name) == "string" and name ~= "" then
        local ok, safe = pcall(BBB.SafeEcho, name, F.NAME_BYTES)
        if ok and type(safe) == "string" and safe ~= "" then return safe end
    end
    return label("BAG_SPACE_AN_ITEM", "an item")
end

function F.figure(entry)
    if F.kind == "cooldown" then return entry.profit end
    return entry.figure
end

-- ── Hovers ──────────────────────────────────────────────────────────────────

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

-- Everything the card holds, newest first.
function F.bodyEnter(region)
    F.hovered = true
    local tip = F.tip(region)
    if tip == nil or F.seam() == nil then return end
    UI.TooltipLine(tip, "title", F.title(#F.pending))
    for i, entry in ipairs(F.pending) do
        if i > F.HOVER_LIMIT then
            UI.TooltipLine(tip, "note", BBB.FormatLabel("ALERT_TOAST_MORE", "%d more",
                #F.pending - F.HOVER_LIMIT))
            break
        end
        UI.TooltipLine(tip, "pair", F.name(entry), F.money(F.figure(entry)))
        local note = F.noteText(entry, true)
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

function F.frameWidth(frame)
    local ok, width = F.call(frame, "GetWidth")
    width = ok and BBB.PlainValue(width) or nil
    return type(width) == "number" and width or nil
end

-- `short` is how much stays clear at the right.
function F.anchor(region, y, short)
    local frame = F.frame
    F.call(region, "ClearAllPoints")
    F.call(region, "SetPoint", "TOPLEFT", frame, "TOPLEFT", F.PAD, -y)
    F.call(region, "SetPoint", "TOPRIGHT", frame, "TOPRIGHT", -F.PAD - (short or 0), -y)
end

-- The anchors are cleared first, because an anchored block folds at its old width. Returns whether
-- `room` cuts the text, and its height.
function F.fold(block, room)
    F.call(block, "ClearAllPoints")
    F.call(block, "SetWidth", room)
    F.call(block, "SetTextWidth", room)
    local ok, cut = F.call(block, "IsTruncated")
    local okHeight, height = F.call(block, "ContentHeight")
    return ok and cut == true, okHeight and tonumber(height) or 0
end

-- The press, or the words in its place, with a cooldown's stop button at the right. Words the stop
-- would cut take a line of their own above it. Returns the height.
function F.layoutFoot(width, y)
    local frame, room, top = F.frame, width - 2 * F.PAD, y
    local stop = F.isShown(frame.stop) and F.frameWidth(frame.stop) or 0
    local beside, words = stop > 0 and stop + F.GAP or 0, nil
    if F.isShown(frame.result) then
        local cut, tall = F.fold(frame.result, room - beside)
        if cut and beside > 0 then
            tall = select(2, F.fold(frame.result, room))
            F.anchor(frame.result, y + F.PRESS_GAP)
            y = y + F.PRESS_GAP + tall
        else
            words = tall
        end
    end
    local height = 0
    for _, press in ipairs({ frame.shop, frame.show }) do
        if F.isShown(press) then
            F.call(press, "ClearAllPoints")
            F.call(press, "SetPoint", "TOPLEFT", frame, "TOPLEFT", F.PAD, -(y + F.PRESS_GAP))
            height = F.PRESS
        end
    end
    if stop > 0 then
        F.call(frame.stop, "ClearAllPoints")
        F.call(frame.stop, "SetPoint", "TOPRIGHT", frame, "TOPRIGHT", -F.PAD, -(y + F.PRESS_GAP))
        height = F.PRESS
    end
    if words ~= nil then
        height = math.max(height, words)
        -- Beside the stop, a single line stands on the stop's own middle.
        F.anchor(frame.result, y + F.PRESS_GAP + math.max(0, (height - words) / 2), beside)
    end
    return y - top + (height > 0 and height + F.PRESS_GAP or 0)
end

-- The card as wide as its widest line asks within its bounds; only the item's name is ever
-- cut. The words of the foot wrap to two lines, and so does the note, with a third in reserve.
function F.layout()
    local frame = F.frame
    local widest = F.width(frame.title) + F.GAP + (F.frameWidth(frame.close) or F.CLOSE)
    widest = math.max(widest, F.ICON + F.ICON_GAP + F.width(frame.name))
    if F.isShown(frame.figureRow) then
        widest = math.max(widest, F.width(frame.basis) + F.GAP + F.width(frame.figure))
    end
    local foot = F.isShown(frame.stop) and (F.frameWidth(frame.stop) or 0) + F.GAP or 0
    for _, press in ipairs({ frame.shop, frame.show }) do
        if F.isShown(press) then widest = math.max(widest, foot + (F.frameWidth(press) or 0)) end
    end
    if foot > 0 and F.isShown(frame.result) then
        widest = math.max(widest, foot + F.width(frame.result.text))
    end
    local width = math.ceil(widest + 2 * F.PAD)
    width = math.max(F.WIDTH_MIN, math.min(F.WIDTH_MAX, width))
    -- A note past two lines takes the card's whole width before it takes a third.
    if F.isShown(frame.note) then
        F.call(frame.note, "SetMaxLines", 2)
        if F.fold(frame.note, width - 2 * F.PAD) then width = F.WIDTH_MAX end
        F.call(frame.note, "SetMaxLines", F.NOTE_LINES)
    end
    F.call(frame, "SetWidth", width)
    local y = F.HEADER
    F.anchor(frame.item, y)
    F.call(frame.name, "ClearAllPoints")
    F.call(frame.name, "SetPoint", "LEFT", frame.item, "LEFT", F.ICON + F.ICON_GAP, 0)
    F.call(frame.name, "SetPoint", "RIGHT", frame.item, "RIGHT", 0, 0)
    y = y + F.ROW
    if F.isShown(frame.figureRow) then
        F.anchor(frame.figureRow, y)
        y = y + F.ROW
    end
    if F.isShown(frame.note) then
        local _, height = F.fold(frame.note, width - 2 * F.PAD)
        F.anchor(frame.note, y + F.NOTE_GAP)
        y = y + F.NOTE_GAP + height
    end
    y = y + F.layoutFoot(width, y)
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

function F.setShown(region, shown) F.call(region, shown and "Show" or "Hide") end

-- The press's words: a star's alert puts its item on a list, a list's goes to its line there.
function F.wordShop(shop, place)
    if shop == nil then return end
    if place == nil then
        shop:SetKey("ALERT_TOAST_SHOP", "Add to Shopping")
    elseif place == "watch" then
        shop:SetKey("ALERT_TOAST_SHOW_WATCH", "Show in Watch")
    else
        shop:SetKey("MARKET_SHOW_SHOPPING", "Show in Shopping")
    end
end

-- Whether the press can bring its page up now. While the game's own purchase or post keeps it away
-- ("house"), or Watch searches for deals ("deals"), the press is greyed with why, and looks each frame
-- whether that is over, since nothing says so.
function F.shopReady()
    local shop, crossing = F.frame.shop, F.drawn
    if shop == nil or F.kind ~= "price" or crossing == nil then return false end
    local held = F.seam().heldOff(crossing)
    if held and (shop:Reason() == nil or held ~= F.watching) then
        if held == "deals" then
            shop:SetReason("ALERT_TOAST_HELD_DEALS", "stop watching for deals first.")
        else
            shop:SetReason("ALERT_TOAST_HELD", "finish your purchase or post first.")
        end
    elseif not held and shop:Reason() ~= nil and F.settling == nil then
        shop:SetReason(nil)
        F.tipLeave(shop)
    end
    if held ~= F.watching then
        F.watching = held
        F.call(shop, "SetScript", "OnUpdate", held and F.shopReady or nil)
    end
    return not held
end

function F.paintPrice(frame, crossing)
    frame.basis:SetResolver(function() return F.basisWord(crossing) end)
    frame.figure:SetCopper(crossing.figure)
    F.call(frame.figureRow, "Show")
    F.setBlock(frame.note, F.noteText(crossing))
    local result = F.results[crossing]
    F.setBlock(frame.result, result)
    F.wordShop(frame.shop, crossing.place)
    F.setShown(frame.shop, result == nil and F.seam().canShop(crossing))
    F.shopReady()
    F.call(frame.show, "Hide")
    F.call(frame.stop, "Hide")
end

-- What the bags lack, or whose cooldown it is, stands in the press's place. Once these notes are
-- stopped, where to turn them back on stands for both presses.
function F.paintCooldown(frame, card)
    if card.profit ~= nil then
        frame.basis:SetResolver(function() return label("CRAFT_COL_PROFIT", "Profit each") end)
        frame.figure:SetSignedCopper(card.profit)
    end
    F.setShown(frame.figureRow, card.profit ~= nil)
    F.setBlock(frame.note, card.self and card.profit ~= nil and F.noteText(card) or nil)
    local words = card.self and F.seam().missing(card, F.nameArrived) or nil
    if not card.self then words = F.whose(card) end
    if F.parting then words = F.stopHint() end
    F.setBlock(frame.result, words)
    F.setShown(frame.show, words == nil and card.press == true)
    F.offerWindow(words == nil and card.press == true and card.profession or nil, tonumber(card.line))
    F.call(frame.shop, "Hide")
    F.setShown(frame.stop, not F.parting)
end

-- The game's button over Show, where the craft waits for its `profession`'s window: not in the card's
-- first moment, whose click was meant for what it came up over. Without it Show opens the page alone.
function F.offerWindow(profession, line)
    local show = F.frame.show
    if show == nil or not F.callable(show.Offer) then return end
    if profession ~= nil and F.settling == nil then
        show:Offer(profession, line)
    else
        show:Withdraw()
    end
end

function F.stopHint()
    return label("COOLDOWN_CARD_STOP_HINT", "Turn them back on in Settings, Sections.")
end

-- Draws the first entry, which is the one the presses act on.
function F.paint()
    if F.frame == nil or not F.shown() then return end
    local entry = F.pending[1]
    if entry == nil then return F.hide() end
    F.drawn = entry
    local frame = F.frame
    frame.title:SetResolver(function() return F.title(#F.pending) end)
    F.call(frame.icon, "SetItem", entry.itemId)
    F.call(frame.hover, "SetItem", entry.itemId)
    local name = F.name(entry)
    frame.name:SetUntrusted(name)
    if type(entry.variant) == "string" and (UI.TextWidth(frame.name, 0) + 2 * F.PAD + F.ICON + F.ICON_GAP
        > F.WIDTH_MAX or #name >= F.NAME_BYTES) then
        frame.name:SetUntrusted(F.name(entry, true))
    end
    if F.kind == "cooldown" then
        F.paintCooldown(frame, entry)
    else
        F.paintPrice(frame, entry)
    end
    F.layout()
    if F.figure(entry) == nil then
        F.unarm()
    elseif F.callable(UI.ArmPriceRetraction) then
        UI.ArmPriceRetraction(frame, F.retract, true)
    end
end

function F.unarm()
    if F.callable(UI.StandDownPriceRetraction) then UI.StandDownPriceRetraction(F.frame) end
end

-- A crossing holds while the player keeps its line and its figure still reads; a craft holds while
-- it is ready.
function F.holding(kind, list)
    local seam, kept = F.seams[kind], {}
    for _, entry in ipairs(seam ~= nil and list or {}) do
        if seam.holds(entry) then kept[#kept + 1] = entry end
    end
    return kept
end

-- Prices or bags changed under the card: an entry that no longer holds leaves it, and a craft's
-- profit is worked out again.
function F.retract()
    if F.drawn == nil then return end
    F.pending = F.holding(F.kind, F.pending)
    if #F.pending == 0 then return F.hide() end
    if F.kind == "cooldown" then
        for _, card in ipairs(F.pending) do pcall(F.seam().refresh, card) end
    end
    F.paint()
end

-- ── The queue and its gate ──────────────────────────────────────────────────

-- A player's house on Retail is an instance to the client too, but holds nothing back.
function F.held(kind)
    if F.fight or BBB.ClientInCombat() then return true end
    if kind ~= "cooldown" then return false end
    local ok, inside, place = BBB.ClientCallAll(rawget(_G, "IsInInstance"))
    return ok and BBB.PlainValue(inside) == true and not F.HOMES[BBB.PlainValue(place) or ""]
end

-- A cooldown's card that waited is worked out anew, since bags and prices moved meanwhile. The
-- seconds it had left count only when nothing new joined it; otherwise it gets its whole time.
function F.take(kind)
    local list, seam = F.holding(kind, F.waiting[kind]), F.seams[kind]
    local put = #list
    F.waiting[kind] = {}
    if kind == "cooldown" and seam ~= nil then
        for _, card in ipairs(list) do pcall(seam.renew, card) end
        for _, card in ipairs(seam.due()) do list[#list + 1] = card end
    end
    if put == 0 or #list > put then F.left[kind] = nil end
    return list
end

-- What waits joins the standing card of its kind, else opens a new one, a price alert before a
-- cooldown.
function F.next()
    if F.shown() then
        if not F.held(F.kind) then F.join(F.take(F.kind)) end
        return
    end
    for _, kind in ipairs(F.KINDS) do
        if F.seams[kind] ~= nil and not F.held(kind) then
            local list = F.take(kind)
            if #list > 0 then return F.open(kind, list) end
        end
    end
end

function F.open(kind, list)
    if not F.build() then return end
    F.kind, F.pending = kind, list
    F.call(F.frame, "ClearAllPoints")
    F.call(F.frame, "SetPoint", "TOP", _G.UIParent, "TOP", 0, F.HOME_Y)
    F.call(F.frame, "Show")
    F.settle()
    F.armStand(F.left[kind] or F.STAND_SECONDS)
    F.left[kind] = nil
    F.told(list)
    F.paint()
end

-- A click meant for what was under the card can land as it appears, so for its first moment no
-- press on it, its close included, takes one.
function F.settle()
    local token, frame = {}, F.frame
    F.settling = token
    local function enable(on)
        for _, press in ipairs({ frame.shop, frame.show, frame.stop }) do F.call(press, "SetUIEnabled", on) end
    end
    local function ready()
        if F.settling ~= token then return end
        F.settling = nil
        enable(true)
        if F.kind == "cooldown" then F.paint() else F.shopReady() end
    end
    enable(false)
    if not BBB.ClientAfter(F.DWELL_SECONDS, ready) then ready() end
end

-- The entry on show stays first, so nothing changes under the pointer; the new batch comes next,
-- before the older ones.
function F.join(list)
    if #list == 0 then return end
    local merged = { F.pending[1] }
    for _, entry in ipairs(list) do merged[#merged + 1] = entry end
    for i = 2, #F.pending do merged[#merged + 1] = F.pending[i] end
    F.pending = merged
    F.armStand(F.STAND_SECONDS)
    F.told(list)
    F.paint()
end

function F.told(list)
    local seam = F.seam()
    if F.callable(seam.told) then pcall(seam.told, list) end
end

-- Over one of its presses the client says the pointer left the card, hence the second check.
function F.pointed()
    if F.hovered then return true end
    local ok, over = F.call(F.frame, "IsMouseOver")
    return ok and BBB.PlainValue(over) == true
end

-- The card stays longer while the pointer is on it, except after the stop press, which leaves the
-- pointer there.
function F.armStand(seconds)
    if not F.callable(BBB.ClientAfter) then return end
    F.gen = F.gen + 1
    local gen = F.gen
    F.standsUntil = F.clock() + seconds
    local function due()
        if gen ~= F.gen or not F.shown() then return end
        if F.pointed() and not F.parting then
            BBB.ClientAfter(F.HOVER_WAIT, due)
            return
        end
        F.hide()
    end
    BBB.ClientAfter(seconds, due)
end

function F.close()
    F.gen = F.gen + 1
    F.pending, F.hovered, F.drawn, F.parting = {}, nil, nil, nil
    if F.frame ~= nil then
        F.call(F.frame.show, "Withdraw")
        F.call(F.frame, "Hide")
    end
end

-- What waits comes a moment later, never under the click that closed this card.
function F.hide()
    F.close()
    BBB.ClientAfter(F.NEXT_SECONDS, F.next)
    return true
end

-- A fight or an instance began: the card is put away as it stands, and comes back for the time it
-- had left.
function F.suspend()
    if not F.shown() or not F.held(F.kind) then return end
    if F.parting then return F.close() end
    local kind, list = F.kind, F.pending
    F.left[kind] = math.max(F.LEAST_SECONDS, F.standsUntil - F.clock())
    F.close()
    for _, entry in ipairs(F.waiting[kind]) do list[#list + 1] = entry end
    F.waiting[kind] = list
end

-- For a kind the player switched off or whose model stands down. A card whose own press did that
-- stays, to say so first.
function F.drop(kind)
    F.waiting[kind], F.left[kind] = {}, nil
    if F.kind == kind and F.shown() and not F.parting then F.hide() end
end

-- `batch` comes newest first.
function F.onFire(batch)
    if type(batch) ~= "table" or #batch == 0 then return end
    for _, crossing in ipairs(F.waiting.price) do batch[#batch + 1] = crossing end
    F.waiting.price, F.left.price = batch, nil
    F.next()
end

-- `fn` now, or as a fight that holds the card ends.
function F.afterFight(fn)
    if F.held("price") then F.owed = fn else fn() end
end

-- A hidden region still carries its text, so every word is cleared with the card.
function F.onHide()
    local frame = F.frame
    F.tipLeave(frame)
    for _, region in ipairs({ frame.title, frame.name, frame.basis, frame.figure, frame.note,
        frame.result }) do
        F.call(region, "Clear")
    end
    F.call(frame.icon, "SetItem", nil)
    F.call(frame.hover, "SetItem", nil)
    F.unarm()
end

-- ── The presses ─────────────────────────────────────────────────────────────

-- The drawn item onto a Shopping list at its line, then what the list said. A line that still
-- wants some of it is only picked.
function F.onShop()
    local crossing, seam = F.drawn, F.seam()
    if F.kind ~= "price" or crossing == nil or crossing ~= F.pending[1] or F.settling ~= nil then return end
    if crossing.place ~= nil then return F.showLine(crossing) end
    local key, held, sentence = seam.shop(crossing)
    if key ~= nil then
        local list = seam.listName(key)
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

-- A list's line brought up on its page: its note is done with, and what stood behind it comes on a
-- card of its own a moment later. A line gone since only leaves the card, and a page the game's own
-- purchase or post keeps away leaves the press, greyed with why.
function F.showLine(crossing)
    if not F.shopReady() then return UI.RefreshTooltip(F.frame.shop, true) end
    if not F.seam().show(crossing) then return F.retract() end
    local rest = {}
    for i = 2, #F.pending do rest[#rest + 1] = F.pending[i] end
    F.hide()
    for _, waiting in ipairs(F.waiting.price) do rest[#rest + 1] = waiting end
    F.waiting.price = rest
end

function F.onShow()
    if F.kind ~= "cooldown" or F.drawn == nil or F.settling ~= nil then return end
    if F.seam().show(F.drawn) then F.hide() end
end

-- For a moment the press gives way to words that say where these notes come back.
function F.onStop()
    if F.kind ~= "cooldown" or F.settling ~= nil or F.parting then return end
    F.parting = true
    if not F.seam().stop() then
        F.parting = nil
        return
    end
    F.tipLeave(F.frame.stop)
    F.armStand(F.PART_SECONDS)
    F.paint()
end

function F.onClose()
    if F.settling == nil then F.hide() end
end

-- A crossing goes with the star or the line the player took away.
function F.onAlertsChanged()
    if not F.shown() or F.kind ~= "price" then return end
    local seam, kept = F.seam(), {}
    for _, crossing in ipairs(F.pending) do
        if seam.stillAlerted(crossing) then kept[#kept + 1] = crossing end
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
    -- The card itself takes the hover that lists what it holds; its presses sit above it and keep
    -- their own.
    F.call(frame, "EnableMouse", true)
    F.call(frame, "SetScript", "OnEnter", F.bodyEnter)
    F.call(frame, "SetScript", "OnLeave", F.bodyLeave)
    frame.title = UI.Label(frame, { font = "head", color = "text.head",
        point = { "TOPLEFT", frame, "TOPLEFT", F.PAD, -((F.HEADER - 12) / 2) } })
    frame.close = UI.Button(frame, { kind = "ghost", native = true,
        templates = { "UIPanelCloseButton" }, caption = "CLOSE", sound = "windowClose",
        point = { "TOPRIGHT", frame, "TOPRIGHT", -2, -1 }, onClick = F.onClose })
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
    -- The only text the card may cut.
    frame.name = UI.Label(frame.item, { font = "body", color = "text.hi" })
    frame.figureRow = UI.Frame(frame, { height = F.ROW })
    frame.basis = UI.Label(frame.figureRow, { font = "body", color = "text.mid",
        point = { "LEFT", frame.figureRow, "LEFT", 0, 0 } })
    frame.figure = UI.MoneyText(frame.figureRow, { pad = false,
        point = { "RIGHT", frame.figureRow, "RIGHT", 0, 0 } })
    frame.note = UI.TextBlock(frame, { maxLines = F.NOTE_LINES, font = "small", color = "text.low" })
    F.call(frame.note, "Hide")
    frame.shop = UI.Button(frame, { kind = "secondary", fit = true, minWidth = 64,
        key = "ALERT_TOAST_SHOP", fallback = label("ALERT_TOAST_SHOP", "Add to Shopping"),
        onClick = F.onShop })
    -- Asked as the pointer comes to it, before its hover reads the reason.
    if frame.shop ~= nil then frame.shop._hintFn = function() F.shopReady() end end
    F.call(frame.shop, "Hide")
    frame.show = UI.Button(frame, { kind = "secondary", fit = true, minWidth = 64,
        key = "COOLDOWN_CARD_SHOW", fallback = label("COOLDOWN_CARD_SHOW", "Show"),
        onClick = F.onShow })
    if frame.show ~= nil and F.callable(BBB.ProfessionOpenPress) then
        BBB:ProfessionOpenPress(nil, { face = frame.show, changed = F.paint, pressed = F.onShow })
    end
    F.call(frame.show, "Hide")
    frame.stop = UI.Button(frame, { kind = "ghost", fit = true, minWidth = 64,
        key = "COOLDOWN_CARD_STOP", fallback = label("COOLDOWN_CARD_STOP", "Stop these notes"),
        onClick = F.onStop })
    F.call(frame.stop, "Hide")
    if F.callable(UI.AttachTooltip) and frame.stop ~= nil then
        UI.AttachTooltip(frame.stop, { bodyFn = F.stopHint })
    end
    frame.result = UI.TextBlock(frame, { maxLines = 2, font = "small", color = "text.mid" })
    F.call(frame.result, "Hide")
    if not F.call(frame, "HookScript", "OnHide", F.onHide) then
        F.call(frame, "SetScript", "OnHide", F.onHide)
    end
    return true
end

-- ── The models and the world ────────────────────────────────────────────────

--- Each model hands over its seam as it loads. This function goes away with the second, so nothing
--- else can bind.
function UI.BindAlertToast(kind, seam)
    if F.waiting[kind] == nil or F.seams[kind] ~= nil or type(seam) ~= "table" then return false end
    F.seams[kind] = seam
    seam.hide = function() F.drop(kind) end
    seam.moved = function()
        if F.kind == kind and F.shown() then F.retract() end
    end
    if kind == "price" then
        seam.onFire, seam.afterFight = F.onFire, F.afterFight
        if F.callable(BBB.RegisterAlertsChanged) then
            BBB:RegisterAlertsChanged("UI/AlertToast.lua", F.onAlertsChanged)
        end
    else
        seam.wake = F.next
    end
    if F.seams.price ~= nil and F.seams.cooldown ~= nil then UI.BindAlertToast = nil end
    return true
end

--- For tests and captured pictures; nil until the card is first built.
function UI.AlertToast()
    return F.frame
end

-- A player with no alert and no cooldown arms no timer.
function F.awaited()
    for _, kind in ipairs(F.KINDS) do
        local seam = F.seams[kind]
        if #F.waiting[kind] > 0 or (seam ~= nil and seam.awaits()) then return true end
    end
    return false
end

-- A few seconds after the first entry into the world, once the login's prices stand, each model
-- catches up on what changed while the character was away.
function F.login()
    for _, kind in ipairs(F.KINDS) do
        local seam = F.seams[kind]
        if seam ~= nil and F.callable(seam.login) then pcall(seam.login) end
    end
    F.next()
end

function F.heard(_, event)
    if event == "PLAYER_REGEN_DISABLED" then
        F.fight = true
        F.suspend()
    elseif event == "PLAYER_REGEN_ENABLED" then
        F.fight = false
        local owed = F.owed
        F.owed = nil
        if owed ~= nil then pcall(owed) end
        F.next()
    elseif event == "AUCTION_HOUSE_SHOW" or event == "AUCTION_HOUSE_CLOSED" then
        -- A price alert's press comes and goes with its page, once every listener has heard of the house.
        if F.kind == "price" and F.shown() then BBB.ClientAfter(0, F.paint) end
    elseif event == "PLAYER_ENTERING_WORLD" then
        F.suspend()
        local first = not F.entered
        F.entered = true
        if F.awaited() then
            BBB.ClientAfter(first and F.LOGIN_SECONDS or F.ENTER_SECONDS, first and F.login or F.next)
        end
    end
end

do
    local create = rawget(_G, "CreateFrame")
    if F.callable(create) then
        local ok, frame = pcall(create, "Frame")
        if ok and type(frame) == "table" and F.callable(frame.SetScript)
            and F.callable(frame.RegisterEvent) then
            frame:SetScript("OnEvent", function(...) pcall(F.heard, ...) end)
            for _, event in ipairs({ "PLAYER_REGEN_DISABLED", "PLAYER_REGEN_ENABLED",
                "PLAYER_ENTERING_WORLD", "AUCTION_HOUSE_SHOW", "AUCTION_HOUSE_CLOSED" }) do
                pcall(frame.RegisterEvent, frame, event)
            end
        end
    end
end
