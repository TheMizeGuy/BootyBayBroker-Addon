-- UI/LootSessionFrame.lua — the loot window: what the character looted and makes an hour, small
-- enough to leave open. The title line says the rate, and a click on it folds the window to that
-- line and back. Under it stand two presses, Start, Pause or Resume, and Reset, which reads Undo for a
-- while after; then the time, what the items are worth, the coin and every kind looted (five rows, the
-- fifth the sum of the rest, which a click opens). Before the first loot its rows are the character's
-- last runs. Retail and WoW Forever only: `_Mainline.toc` alone lists this file.
--
-- It hangs by its top right corner and widens to the left. The arrow of its fold, the close button and
-- the two presses hang from that corner too, so no loot, fold or Reset moves one under the pointer.
--
-- It draws only what LootSession.lua and LootRuns.lua hand it and names no price reader. It moves no
-- money, searches nothing, sends nothing and prints nothing. Clicks and camera drags pass through
-- it: only the title, the rows and the presses take the mouse, and those leave the right button to
-- the camera. One switch for every character turns it on (`/bbb loot`, its Settings row, its close
-- button, a click on the minimap button with Shift held); then it comes with the first loot.

local _, BBB = ...

-- Taken off `BBB` at load, so nothing else can reach these figure-carrying reads.
local shared = BBB._lootSessionShared
BBB._lootSessionShared = nil
if type(shared) ~= "table" then return end

local UI = BBB.UI
-- Resolved at call time, because Locales\enUS.lua loads after this file.
local label = BBB.LocaleLabel

local F = { PAD = 10, ROW = 18, HEADER = 28, PRESS = 22, PRESS_GAP = 6, PRESS_LEAST = 64, ICON = 16,
    ICON_GAP = 4, GAP = 12, ARROW = 14, MARK = 12, MARK_ROOM = 16, STAMP_GAP = 2, LIST_GAP = 4,
    CLOSE = 24, WIDTH_MIN = 240, WIDTH_MAX = 420, TALLEST = 240, BESIDE = 8, NAME_BYTES = 64,
    ZONE_BYTES = 80,
    MINUTE = 60,
    -- The rows of the list before it is opened, the most it shows at once then, and the last runs.
    SHORT = 5, LONG = 15, RUNS = 5,
    -- From this many free bag slots down the folded line says so.
    FEW_SLOTS = 5,
    HOME_X = -24, HOME_Y = -240,
    -- The game's quest list where it is laid out nowhere yet: its column under the minimap.
    QUESTS = { width = 260, top = 260 },
    -- Which price counts, by the sidebar's own marks: Auctioning's, the Vendor's, Disenchant's.
    MARKS = { buyout = "navAuctioning", market = "navAuctioning", vendor = "navVendor",
        disenchant = "navDestroy" },
    first = 0, gen = 0, widest = {}, unpassed = {} }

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

function F.number(value)
    value = BBB.PlainValue(value)
    if type(value) ~= "number" or value ~= value then return nil end
    return value
end

function F.size(region, method)
    local ok, value = F.call(region, method)
    return ok and F.number(value) or nil
end

-- ── Words ───────────────────────────────────────────────────────────────────

F.TEXT = {
    name = function() return label("PREF_LOOT_SESSION", "Loot and gold per hour") end,
    time = function() return label("LOOT_SESSION_TIME", "Time") end,
    items = function() return label("LOOT_SESSION_ITEMS", "Items") end,
    coin = function() return label("LOOT_SESSION_COIN", "Coin") end,
    paused = function() return label("LOOT_SESSION_PAUSED", "Paused") end,
    start = function() return label("LOOT_SESSION_START", "Start") end,
    pause = function() return label("LOOT_SESSION_PAUSE", "Pause") end,
    resume = function() return label("LOOT_SESSION_RESUME", "Resume") end,
    reset = function() return label("LOOT_SESSION_RESET", "Reset") end,
    undo = function() return label("LOOT_SESSION_UNDO", "Undo") end,
    fewer = function() return label("LOOT_SESSION_FEWER", "Show fewer") end,
    lastRuns = function() return label("LOOT_SESSION_LAST_RUNS", "Last runs") end,
    removeRun = function() return label("LOOT_SESSION_REMOVE_RUN", "Remove this run") end,
    auctionPrice = function() return label("LOOT_SESSION_AUCTION_PRICE", "Auction price") end,
    disenchantValue = function()
        return label("LOOT_SESSION_DISENCHANT_VALUE", "Disenchant value")
    end,
    leaveOut = function() return label("LOOT_SESSION_LEAVE_OUT", "Leave out") end,
    choose = function() return label("LOOT_SESSION_CHOOSE", "Click: choose its price") end,
    afterCut = function()
        return label("LOOT_SESSION_AFTER_CUT", "After the auction house's cut")
    end,
    anyVariant = function()
        return label("LOOT_SESSION_ANY_VARIANT", "Any variant: this one has no price of its own")
    end,
    timeHint = function()
        return label("LOOT_SESSION_TIME_HINT", "Long waits, flights, death and time at a merchant,"
            .. " mailbox, bank or auction house are left out.")
    end,
    vendorOnly = function() return label("FARMS_STAMP_VENDOR", "Vendor value only") end,
    vendor = function() return label("BAG_SPACE_VENDOR_PRICE", "vendor price") end,
    minBuyout = function() return label("UI_SOURCE_MIN_BUYOUT", "min buyout") end,
    market = function() return label("UI_SOURCE_MARKET", "market value") end,
    auction = function() return label("BAG_HOVER_AUCTION", "Auction house") end,
    vendorPart = function() return label("BAG_HOVER_VENDOR", "Vendor") end,
    disenchantPart = function() return label("BAG_HOVER_DISENCHANT", "Disenchant") end,
    anItem = function() return label("BAG_SPACE_AN_ITEM", "an item") end,
    shiftClick = function()
        return label("UI_LAUNCHER_HINT_LOOT", "Shift-click: loot and gold per hour")
    end,
}

function F.capital(text)
    if F.callable(UI.OpenOnCapital) then return UI.OpenOnCapital(text) or text end
    return text
end

F.TEXT.vendorPrice = function() return F.capital(F.TEXT.vendor()) end

function F.money(copper)
    if type(copper) ~= "number" or not F.callable(BBB.FormatMoneyIcons) then return nil end
    local ok, text = pcall(BBB.FormatMoneyIcons, BBB, copper)
    if ok and type(text) == "string" then return text end
    return nil
end

-- A figure for a line of words: to the silver, under a silver to the copper, from a hundred gold to
-- the gold, and no coin that counts nothing after the first.
function F.coins(copper)
    if type(copper) ~= "number" or copper ~= copper or copper < 0 then return nil end
    local step = copper >= 1000000 and 10000 or copper >= 100 and 100 or 1
    local text = F.money(math.floor(copper / step + 0.5) * step)
    if text == nil then return nil end
    text = text:gsub(" 0|TInterface\\MoneyFrame\\UI%-CopperIcon[^|]*|t$", "")
    text = text:gsub(" 0|TInterface\\MoneyFrame\\UI%-SilverIcon[^|]*|t$", "")
    return text
end

function F.rateText(copper)
    local coins = F.coins(copper)
    return coins and BBB.FormatLabel("LOOT_SESSION_RATE", "%s an hour", coins) or nil
end

-- "47 m", "1 h 12 m", and "0 m" in the first minute.
function F.span(seconds)
    return BBB.AgeSpanText(seconds, { units = 2 }) or BBB.DurationUnitText("minute", 0)
end

function F.slotsText(free)
    if type(free) ~= "number" or free > F.FEW_SLOTS then return nil end
    if free == 1 then return label("LOOT_SESSION_SLOT_FREE", "1 slot free") end
    return BBB.FormatLabel("LOOT_SESSION_SLOTS_FREE", "%d slots free", free)
end

function F.nameArrived() F.requestPaint() end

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

-- The title line: the rate; before it means anything what was looted so far; before any loot the
-- window's name. Folded it also says a pause, and `slots`, the bags about to be full.
function F.titleText(r, state, folded, slots)
    if not state.started then return F.TEXT.name() end
    local text
    if folded and state.paused then
        text = F.TEXT.paused()
    elseif r.figures == true then
        local looted = (tonumber(r.items) or 0) + (tonumber(r.coin) or 0)
        if type(r.perHour) == "number" and r.perHour > 0 then
            text = F.rateText(r.perHour)
        elseif looted > 0 then
            text = BBB.FormatLabel("LOOT_SESSION_LOOTED", "Looted %s", F.coins(looted))
        end
    end
    text = text or F.TEXT.name()
    return slots ~= nil and text .. BBB.JoinSeparator() .. slots or text
end

-- The oldest price behind the figures, or that none is.
function F.stampText(r)
    if r.oldest ~= nil then
        local age = shared.ageText(r.oldest)
        return age and BBB.FormatLabel("CRAFT_FIGURE_OLDEST", "oldest price: %s", age) or nil
    end
    return (tonumber(r.items) or 0) > 0 and F.TEXT.vendorOnly() or nil
end

-- A finished run as one line: "Dec 20 · Felwood · 52 m".
function F.runText(run)
    local parts = {}
    local dated, day = pcall(UI.ShortDate, run.at)
    if dated and type(day) == "string" then parts[1] = day end
    if type(run.zone) == "string" then
        local ok, safe = pcall(BBB.SafeEcho, run.zone, F.ZONE_BYTES)
        if ok and type(safe) == "string" and safe ~= "" then parts[#parts + 1] = safe end
    end
    parts[#parts + 1] = F.span(run.seconds)
    return table.concat(parts, BBB.JoinSeparator())
end

function F.lastRuns()
    local ok, runs = pcall(shared.runs, F.RUNS)
    return ok and type(runs) == "table" and runs or {}
end

-- ── Hovers ──────────────────────────────────────────────────────────────────

-- Nothing is read back from the tooltip: its reused lines can be secret after a creature's tooltip
-- in an instance.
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

-- An item row: what one brings (so its head has no count), the way it counts first, each with its
-- source and age. Gear, greys and what the player chose a way for show the other ways too.
function F.rowEnter(row)
    local model = row.model
    local each = type(model) == "table" and shared.each(model) or nil
    local tip = each and F.tip(row) or nil
    if tip == nil then return end
    UI.TooltipLine(tip, "title", F.name(model))
    local ways = {
        buyout = function()
            local word = F.capital(each.basis == "market" and F.TEXT.market() or F.TEXT.minBuyout())
            local age = shared.ageText(each)
            return each.auction, age and word .. BBB.JoinSeparator() .. age or word, true
        end,
        vendor = function() return each.vendor, F.TEXT.vendorPrice() end,
        disenchant = function()
            local age = shared.ageText({ basis = "disenchant", at = each.disenchantAt })
            local word = F.TEXT.disenchantValue()
            return each.disenchant, age and word .. BBB.JoinSeparator() .. age or word, true
        end,
    }
    local counted = model.basis == "market" and "buyout" or model.basis
    local alone = counted ~= nil and model.kind == "plain" and model.way == nil
    local cut, listed = false, false
    for _, way in ipairs({ counted or false, "disenchant", "buyout", "vendor" }) do
        if way and ways[way] ~= nil and (way == counted or not alone) then
            local copper, word, taken = ways[way]()
            ways[way] = nil
            if copper ~= nil then
                UI.TooltipLine(tip, "pair", word, F.money(copper))
                cut, listed = cut or taken == true, listed or way == "buyout"
            end
        end
    end
    if cut then UI.TooltipLine(tip, "note", F.TEXT.afterCut()) end
    if listed and model.variant ~= nil and each.exact == false then
        UI.TooltipLine(tip, "note", F.TEXT.anyVariant())
    end
    if each.auction ~= nil or each.vendor ~= nil then UI.TooltipLine(tip, "line", F.TEXT.choose()) end
    F.call(tip, "Show")
end

-- A finished run: what its items were worth that day, and its coin.
function F.runEnter(row)
    local run = row.run
    local tip = type(run) == "table" and F.tip(row) or nil
    if tip == nil then return end
    UI.TooltipLine(tip, "title", F.runText(run))
    UI.TooltipLine(tip, "pair", F.TEXT.items(), F.money(run.items))
    UI.TooltipLine(tip, "pair", F.TEXT.coin(), F.money(run.coin))
    F.call(tip, "Show")
end

-- Items: the parts of the figure by where they come from, and what the auction part is read from.
function F.itemsEnter(row)
    local r = F.reading
    if type(r) ~= "table" or r.figures ~= true then return end
    local tip = F.tip(row)
    if tip == nil then return end
    local auction, vendor = tonumber(r.auction) or 0, tonumber(r.vendor) or 0
    local disenchant = tonumber(r.disenchant) or 0
    UI.TooltipLine(tip, "pair", F.TEXT.auction(), F.money(auction))
    if disenchant > 0 then UI.TooltipLine(tip, "pair", F.TEXT.disenchantPart(), F.money(disenchant)) end
    if auction + disenchant > 0 then
        UI.TooltipLine(tip, "note", F.stampText(r))
        UI.TooltipLine(tip, "note", F.TEXT.afterCut())
    end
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

-- The title: what the folded line leaves out, and the last runs beside this one. Nothing where the
-- open window says it all.
function F.titleEnter(header)
    local r, state = F.reading, F.state
    if type(r) ~= "table" or type(state) ~= "table" then return end
    local whole = F.folded and state.started
    local runs = (F.folded or state.started) and F.lastRuns() or {}
    if not whole and #runs == 0 then return F.tipLeave(header) end
    local tip = F.tip(header)
    if tip == nil then return end
    UI.TooltipLine(tip, "title", F.TEXT.name())
    if whole then
        UI.TooltipLine(tip, "pair", F.TEXT.time(), state.paused and F.TEXT.paused() or F.span(r.clock))
        if r.figures == true then
            UI.TooltipLine(tip, "pair", F.TEXT.items(), F.money(tonumber(r.items) or 0))
            UI.TooltipLine(tip, "note", F.stampText(r))
        end
        UI.TooltipLine(tip, "pair", F.TEXT.coin(), F.money(tonumber(r.coin) or 0))
    end
    if #runs > 0 then
        UI.TooltipLine(tip, "line", F.TEXT.lastRuns())
        for _, run in ipairs(runs) do UI.TooltipLine(tip, "pair", F.runText(run), F.rateText(run.rate)) end
    end
    F.call(tip, "Show")
end

-- ── The mouse ───────────────────────────────────────────────────────────────

-- The right button over a region of ours turns the camera, as it does over the world. The client
-- refuses the call in a fight, so one made there waits for its end.
function F.passRight(region)
    if region == nil or not F.callable(region.SetPassThroughButtons) then return end
    if BBB.ClientInCombat() then
        F.unpassed[#F.unpassed + 1] = region
        F.call(F.events, "RegisterEvent", "PLAYER_REGEN_ENABLED")
        return
    end
    pcall(region.SetPassThroughButtons, region, "RightButton")
end

function F.passWaiting()
    local waiting = F.unpassed
    F.unpassed = {}
    F.call(F.events, "UnregisterEvent", "PLAYER_REGEN_ENABLED")
    for _, region in ipairs(waiting) do F.passRight(region) end
end

-- What `region` says under the pointer, and what a left click on it does; with none it lets every
-- click through.
function F.answer(region, enter, click)
    F.call(region, "EnableMouse", true)
    F.call(region, "SetScript", "OnEnter", enter)
    F.call(region, "SetScript", "OnLeave", F.tipLeave)
    if click == nil then
        F.call(region, "SetMouseClickEnabled", false)
        return
    end
    F.call(region, "SetScript", "OnMouseUp", function(self, button, inside)
        if button == "LeftButton" and inside ~= false then click(self) end
    end)
    F.passRight(region)
end

function F.openMenu(row, entries)
    if #entries == 0 or not F.callable(UI.Menu) then return end
    F.tipLeave(row)
    if F.menu == nil then F.menu = UI.Menu(F.frame, {}) or false end
    if F.menu then F.menu:Open(entries) end
end

-- A click on an item row: how it counts from now on, for every character, the way in force marked.
-- The way it counts by itself is no choice, so picking that one takes the player's back. The item heads
-- the menu, since loot can move another one under the pointer as it is pressed.
function F.rowClick(row)
    local model = row.model
    local each = type(model) == "table" and shared.each(model) or nil
    if each == nil then return end
    local itself = shared.byItself(model)
    local now = model.way or itself
    local entries = {}
    local function offer(way, words)
        entries[#entries + 1] = { kind = "radio", text = words, checked = function() return now == way end,
            onPress = function()
                F.menu:Close()
                local pick = way
                if way == itself or (way == "out" and now == "out") then pick = nil end
                shared.setPick(model.key, pick)
            end }
    end
    if each.auction ~= nil then offer("auction", F.TEXT.auctionPrice) end
    if itself == "disenchant" then offer("disenchant", F.TEXT.disenchantValue) end
    if each.vendor ~= nil then offer("vendor", F.TEXT.vendorPrice) end
    if #entries > 0 or model.way == "out" then offer("out", F.TEXT.leaveOut) end
    if #entries > 0 then table.insert(entries, 1, { kind = "title", text = F.name(model) }) end
    F.openMenu(row, entries)
end

function F.runClick(row)
    local run = row.run
    if type(run) ~= "table" then return end
    F.openMenu(row, { { text = F.TEXT.removeRun, onPress = function()
        shared.dropRun(run.id)
        F.requestPaint()
    end } })
end

-- The rest of the kinds shown, or put away again.
function F.moreClick()
    F.all, F.first = not F.all or nil, 0
    F.paint()
end

function F.onWheel(_, delta)
    local first = F.first - (F.number(delta) or 0)
    first = math.max(0, math.min(first, F.most or 0))
    if first ~= F.first then
        F.first = first
        F.paint()
    end
end

-- ── Rows ────────────────────────────────────────────────────────────────────
function F.figureRow(frame, key, enter)
    local row = UI.Frame(frame, { height = F.ROW })
    if row == nil then return nil end
    local right = { "RIGHT", row, "RIGHT", -F.MARK_ROOM, 0 }
    row.label = UI.Label(row, { font = "body", color = "text.mid", point = { "LEFT", row, "LEFT", 0, 0 } })
    row.label:SetResolver(F.TEXT[key])
    row.value = UI.MoneyText(row, { pad = false, point = right })
    row.words = UI.Label(row, { font = "body", color = "text.hi", justify = "RIGHT", point = right })
    if enter then F.answer(row, enter) end
    F.call(row, "Hide")
    return row
end

-- The one text a row may cut, between its left end and its figure.
function F.nameLabel(row, left, ink)
    return UI.Label(row, { font = "body", color = ink, cell = true,
        point = { { "LEFT", row, "LEFT", left, 0 }, { "RIGHT", row, "RIGHT", -F.GAP, 0 } } })
end

-- An item row: the item's art (its own tooltip over it), its name and count, its figure and the mark
-- of the price that counts.
function F.itemRow(frame)
    local row = UI.Frame(frame, { height = F.ROW })
    if row == nil then return nil end
    F.answer(row, F.rowEnter, F.rowClick)
    local place = { "LEFT", row, "LEFT", 0, 0 }
    row.hover = F.callable(UI.ItemHover) and UI.ItemHover(row, { width = F.ICON, height = F.ICON,
        point = place }) or nil
    F.passRight(row.hover)
    -- A plain click on the art is the row's; one with a key held links or dresses the item.
    F.call(row.hover, "HookScript", "OnMouseUp", function(_, button, inside)
        local modified = rawget(_G, "IsModifiedClick")
        if button ~= "LeftButton" or inside == false or (F.callable(modified) and modified()) then return end
        F.rowClick(row)
    end)
    row.icon = F.callable(UI.ItemCell) and UI.ItemCell(row.hover or row, { size = F.ICON,
        width = F.ICON, height = F.ICON, showName = false, mouse = false, point = place }) or nil
    row.mark = F.callable(UI.Glyph) and UI.Glyph(row, nil, { size = F.MARK, token = "text.low",
        point = { "RIGHT", row, "RIGHT", 0, 0 } }) or nil
    row.value = UI.MoneyText(row, { pad = false, point = { "RIGHT", row, "RIGHT", -F.MARK_ROOM, 0 } })
    row.name = F.nameLabel(row, F.ICON + F.ICON_GAP, "text.hi")
    F.call(row, "Hide")
    return row
end

-- The row under the list: how many more kinds there are and their sum, or the way back.
function F.moreRow(frame)
    local row = UI.Frame(frame, { height = F.ROW })
    if row == nil then return nil end
    F.answer(row, nil, F.moreClick)
    row.arrow = F.callable(UI.Glyph) and UI.Glyph(row, "chevronDown", { size = F.ARROW,
        token = "text.mid", point = { "CENTER", row, "LEFT", F.ICON / 2, 0 } }) or nil
    row.value = UI.MoneyText(row, { pad = false, point = { "RIGHT", row, "RIGHT", -F.MARK_ROOM, 0 } })
    row.name = F.nameLabel(row, F.ICON + F.ICON_GAP, "text.mid")
    F.call(row, "Hide")
    return row
end

function F.runRow(frame)
    local row = UI.Frame(frame, { height = F.ROW })
    if row == nil then return nil end
    F.answer(row, F.runEnter, F.runClick)
    row.value = UI.Label(row, { font = "body", color = "text.hi", justify = "RIGHT",
        point = { "RIGHT", row, "RIGHT", 0, 0 } })
    row.name = F.nameLabel(row, 0, "text.mid")
    F.call(row, "Hide")
    return row
end

-- Row `i` of a pool, made the first time it is needed.
function F.pooled(list, i, make)
    if list[i] == nil then list[i] = make(F.frame) or false end
    return list[i] or nil
end

function F.clear(region)
    if region ~= nil then F.call(region, "Clear") end
end

function F.clearFigure(row)
    if row == nil then return end
    F.tipLeave(row)
    F.clear(row.value)
    F.clear(row.words)
    F.call(row, "Hide")
end

-- `copper` nil draws the dash of a figure nothing prices.
function F.setMoney(row, copper)
    if row == nil then return end
    F.clear(row.words)
    F.call(row.words, "Hide")
    row.value:SetCopper(copper)
    F.call(row.value, "Show")
    F.call(row, "Show")
end

function F.setWords(row, text)
    if row == nil then return end
    F.clear(row.value)
    F.call(row.value, "Hide")
    row.words:SetResolver(function() return text end)
    F.call(row.words, "Show")
    F.call(row, "Show")
end

function F.clearList(row)
    if not row then return end
    F.tipLeave(row)
    row.model, row.run = nil, nil
    F.call(row.icon, "SetItem", nil)
    F.call(row.hover, "SetItem", nil)
    F.clear(row.name)
    F.clear(row.value)
    F.call(row, "Hide")
end

function F.setItem(row, model)
    row.model = model
    local item, out = model.link or model.id, model.way == "out"
    F.call(row.icon, "SetItem", item)
    F.call(row.icon, "SetMuted", out)
    F.call(row.hover, "SetItem", item)
    row.name:SetInk(out and "text.low" or "text.hi")
    row.name:SetUntrusted(F.itemText(model))
    row.value:SetCopper(model.value)
    local mark = F.MARKS[model.basis or ""]
    if row.mark ~= nil then
        local drawn = mark ~= nil and F.callable(UI.SetGlyph) and UI.SetGlyph(row.mark, mark)
        F.call(row.mark, drawn and "Show" or "Hide")
    end
    F.call(row, "Show")
end

-- ── Painting ────────────────────────────────────────────────────────────────

function F.width(region)
    if region == nil or not F.isShown(region) or not F.callable(UI.TextWidth) then return 0 end
    return UI.TextWidth(region, 0)
end

-- A frame's left, right, top and bottom edges on the interface's own scale; nil where it has none.
function F.edges(frame)
    local left, right, top = F.size(frame, "GetLeft"), F.size(frame, "GetRight"), F.size(frame, "GetTop")
    if left == nil or right == nil or top == nil or right <= left then return nil end
    local own, whole = F.size(frame, "GetEffectiveScale") or 1, F.size(_G.UIParent, "GetEffectiveScale") or 1
    local k = whole > 0 and own / whole or 1
    return left * k, right * k, top * k, (F.size(frame, "GetBottom") or 0) * k
end

-- Its home: beside the game's quest list, level with its top, on the side toward the middle of the
-- screen, or past it where the list stands at the left. The Leveling step's banner has the same home:
-- while that is switched on, drawn yet or not, this one stands under the room it takes at its largest, or
-- over it near the foot of the screen. Answers its right edge and its top; nil for no room.
function F.home()
    local wide, high = F.size(_G.UIParent, "GetWidth"), F.size(_G.UIParent, "GetHeight")
    if wide == nil or high == nil then return nil end
    local left, right, top = F.edges(rawget(_G, "ObjectiveTrackerFrame"))
    if left == nil then left, right, top = wide - F.QUESTS.width, wide, high - F.QUESTS.top end
    local at
    if left - F.BESIDE >= F.WIDTH_MAX then
        at = math.floor(left - F.BESIDE)
    elseif wide - right - F.BESIDE >= F.WIDTH_MAX then
        at = math.ceil(right + F.BESIDE) + F.WIDTH_MAX
    else
        return nil
    end
    top = math.floor(math.max(math.min(top, high), F.HEADER))
    local bl, br, bt, bb
    if F.callable(UI.LevelingBannerRoom) then bl, br, bt, bb = UI.LevelingBannerRoom() end
    if bl ~= nil and bl < at and br > at - F.WIDTH_MAX and bb < top and bt > top - F.TALLEST then
        top = math.floor(bb - F.BESIDE)
        if top < F.TALLEST then top = math.ceil(bt + F.BESIDE) + F.TALLEST end
    end
    return at, top
end

-- Where the player left its corner, else its home.
function F.place()
    local frame, parent = F.frame, _G.UIParent
    local x, y = shared.place()
    if x == nil then x, y = F.home() end
    F.call(frame, "ClearAllPoints")
    if x ~= nil then
        F.call(frame, "SetPoint", "TOPRIGHT", parent, "BOTTOMLEFT", x, y)
    else
        F.call(frame, "SetPoint", "TOPRIGHT", parent, "TOPRIGHT", F.HOME_X, F.HOME_Y)
    end
end

-- Where the window stands now kept as the player's place for it.
function F.keepPlace()
    local right, top = F.size(F.frame, "GetRight"), F.size(F.frame, "GetTop")
    if right ~= nil and top ~= nil and shared.setPlace(right, top) then F.place() end
end

function F.anchor(region, y)
    local frame = F.frame
    F.call(region, "ClearAllPoints")
    F.call(region, "SetPoint", "TOPLEFT", frame, "TOPLEFT", F.PAD, -y)
    F.call(region, "SetPoint", "TOPRIGHT", frame, "TOPRIGHT", -F.PAD, -y)
end

-- The rows of the list on screen, top to bottom: the last runs, or the kinds and the row under them.
function F.listed()
    local frame, out = F.frame, {}
    for _, pool in ipairs({ frame._runRows, frame._itemRows, { frame.more } }) do
        for i = 1, #pool do
            if pool[i] and F.isShown(pool[i]) then out[#out + 1] = pool[i] end
        end
    end
    return out
end

-- Every label and figure measured, the window as wide as its widest row asks within its bounds (the
-- title line may ask for more) and never narrower than it was while it stands, and the rows stacked
-- under the two presses. Only a name is ever cut. Folded, it is its header alone.
function F.layout()
    local frame, header = F.frame, F.frame.header
    local title = F.width(header.title) + F.GAP + F.ARROW + F.ICON_GAP
        + (F.size(header.close, "GetWidth") or F.CLOSE)
    local widest = 0
    local figures, listed = {}, {}
    if not F.folded then
        for _, row in ipairs(frame._figureRows) do
            if F.isShown(row) then
                figures[#figures + 1] = row
                local figure = F.isShown(row.value) and row.value or row.words
                widest = math.max(widest, F.width(row.label) + F.GAP + F.width(figure) + F.MARK_ROOM)
            end
        end
        listed = F.listed()
        for _, row in ipairs(listed) do
            row.right = F.width(row.value) + F.GAP + (row.run and 0 or F.MARK_ROOM)
            row.left = row.run and 0 or F.ICON + F.ICON_GAP
            widest = math.max(widest, row.left + F.width(row.name) + row.right)
        end
        widest = math.max(widest, frame.reset.wide + F.PRESS_GAP + frame.clock.wide)
    end
    local kind = F.folded and "line" or "open"
    local width = math.max(F.folded and 0 or F.WIDTH_MIN, math.ceil(title + 2 * F.PAD),
        math.min(F.WIDTH_MAX, math.ceil(widest + 2 * F.PAD)), F.widest[kind] or 0)
    F.widest[kind] = width
    F.call(frame, "SetWidth", width)
    if F.folded then
        F.call(frame, "SetHeight", F.HEADER)
        return
    end
    local y = F.HEADER + F.PRESS + F.LIST_GAP
    for _, row in ipairs(figures) do
        F.anchor(row, y)
        y = y + F.ROW
    end
    if F.isShown(frame.stamp) then
        F.call(frame.stamp, "SetTextWidth", width - 2 * F.PAD)
        F.anchor(frame.stamp, y + F.STAMP_GAP)
        local ok, height = F.call(frame.stamp, "ContentHeight")
        y = y + F.STAMP_GAP + (ok and tonumber(height) or 0)
    end
    if #listed > 0 then y = y + F.LIST_GAP end
    for _, row in ipairs(listed) do
        F.anchor(row, y)
        F.call(row.name, "ClearAllPoints")
        F.call(row.name, "SetPoint", "LEFT", row, "LEFT", row.left, 0)
        F.call(row.name, "SetPoint", "RIGHT", row, "RIGHT", -row.right, 0)
        y = y + F.ROW
    end
    F.call(frame, "SetHeight", y + F.PAD)
end

-- The next repaint: on the session's next whole minute while its clock runs, which moves the time
-- and the rate; a minute on while it stands over a price whose age is drawn. No other window arms one.
function F.armTick(r, aged)
    local running = r.running == true and type(r.clock) == "number"
    if F.ticking or not (running or aged) or not F.callable(BBB.ClientAfter) then return end
    local gen = F.gen
    F.ticking = true
    local armed = BBB.ClientAfter(running and F.MINUTE - (r.clock % F.MINUTE) or F.MINUTE, function()
        if gen ~= F.gen then return end
        F.ticking = nil
        F.paint()
    end)
    if not armed then F.ticking = nil end
end

-- Undo comes a moment after a Reset and goes two minutes later: one paint at each, and none for a
-- Reset since taken back.
function F.armUndo(state)
    local at = state.undoAt
    if at == F.undoing then return end
    F.undoing = at
    if at == nil or not F.callable(BBB.ClientAfter) then return end
    local gen = F.gen
    local armed = BBB.ClientAfter(state.undoIn, function()
        if gen ~= F.gen or F.undoing ~= at then return end
        F.undoing = nil
        F.paint()
    end)
    if not armed then F.undoing = nil end
end

-- What the client has not read yet of an item arrives with its data.
function F.listenItems(on)
    on = on == true
    if F.events == nil or F.itemsHeard == on then return end
    F.itemsHeard = on
    F.call(F.events, on and "RegisterEvent" or "UnregisterEvent", "GET_ITEM_INFO_RECEIVED")
end

-- Loot, a price or a new zone can put another line under a pointer that holds still.
function F.refreshTip()
    local tip, frame = _G.GameTooltip, F.frame
    if not F.isShown(tip) then return end
    local ok, held = F.call(tip, "GetOwner")
    local owner = ok and BBB.PlainValue(held) or nil
    if not owner then return end
    if owner == frame.header then return F.titleEnter(owner) end
    if owner == frame.items then
        if F.isShown(owner) then F.itemsEnter(owner) end
        return
    end
    for _, row in ipairs(F.listed()) do
        if owner == row and row.model then return F.rowEnter(row) end
        if owner == row and row.run then return F.runEnter(row) end
    end
end

function F.now() return F.number(BBB.ClientCall(rawget(_G, "GetTime"))) end

function F.say(press, words)
    if press.said == words then return end
    press.turned = press.said ~= nil and F.now() or nil
    press.said = words
    press:SetWords(words)
end

-- Whether a click on `press` was aimed at the words it shows: one that comes just after they turned, as
-- the second of a double click does, was aimed at the ones before.
function F.meant(press)
    local at, now = press.turned, F.now()
    return at == nil or now == nil or now - at >= (tonumber(UI.CONFIRM_SETTLE_SECONDS) or 0.4)
end

function F.paintPresses(state)
    local frame, T = F.frame, F.TEXT
    F.say(frame.clock, not state.started and T.start or state.paused and T.resume or T.pause)
    F.call(frame.clock, "Show")
    F.say(frame.reset, state.undo and T.undo or T.reset)
    -- Nothing to reset before the first loot, but for the moment after a Reset.
    F.call(frame.reset, (state.started or state.undo ~= nil) and "Show" or "Hide")
end

-- The kinds of a session: all of them where five rows hold them, else four and the rest in one row;
-- opened, fifteen at a time.
function F.paintItems(rows)
    local frame = F.frame
    local count, first = #rows, 0
    local more, sum = nil, 0
    if #rows > F.SHORT then
        if F.all then
            count = math.min(#rows, F.LONG)
            F.most = #rows - count
            F.first = math.min(F.first, F.most)
            first, more = F.first, F.TEXT.fewer()
        else
            count = F.SHORT - 1
            for i = count + 1, #rows do sum = sum + (rows[i].value or 0) end
            more = BBB.FormatLabel("FARMS_ROW_OTHER", "%d more drops", #rows - count)
        end
    else
        F.all, F.first = nil, 0
    end
    local wheel = F.all == true and (F.most or 0) > 0
    if F.wheel ~= wheel then
        F.wheel = wheel
        F.call(frame, "EnableMouseWheel", wheel)
    end
    for i = 1, math.max(count, #frame._itemRows) do
        local model = i <= count and rows[first + i] or nil
        if model ~= nil then
            local row = F.pooled(frame._itemRows, i, F.itemRow)
            if row ~= nil then F.setItem(row, model) end
        else
            F.clearList(frame._itemRows[i])
        end
    end
    local row = frame.more
    if row == nil then return end
    if more == nil then return F.clearList(row) end
    row.name:SetResolver(function() return more end)
    if row.arrow ~= nil and F.callable(UI.SetGlyph) then
        UI.SetGlyph(row.arrow, F.all and "chevronUp" or "chevronDown")
    end
    if F.all then F.clear(row.value) else row.value:SetCopper(sum > 0 and sum or nil) end
    F.call(row, "Show")
end

function F.paintRuns(runs)
    local frame = F.frame
    for i = 1, math.max(#runs, #frame._runRows) do
        local run = runs[i]
        if run ~= nil then
            local row = F.pooled(frame._runRows, i, F.runRow)
            if row ~= nil then
                local rate = F.rateText(run.rate)
                row.run = run
                row.name:SetUntrusted(F.runText(run))
                row.value:SetResolver(function() return rate end)
                F.call(row, "Show")
            end
        else
            F.clearList(frame._runRows[i])
        end
    end
end

-- What stands for a session alone put away, its words and figures with it: a hidden region still
-- carries them.
function F.clearSession()
    local frame = F.frame
    for _, row in ipairs(frame._figureRows) do F.clearFigure(row) end
    for i = 1, #frame._itemRows do F.clearList(frame._itemRows[i]) end
    F.clearList(frame.more)
    F.clear(frame.stamp)
    F.call(frame.stamp, "Hide")
end

-- Everything under the title line put away.
function F.clearBody()
    F.clearSession()
    F.paintRuns({})
    F.call(F.frame.clock, "Hide")
    F.call(F.frame.reset, "Hide")
end

function F.paintBody(r, state)
    local frame, figures = F.frame, r.figures == true
    if not state.started then
        F.clearSession()
        F.paintRuns(F.lastRuns())
        return F.paintPresses(state)
    end
    F.paintRuns({})
    F.setWords(frame.time, state.paused and F.TEXT.paused() or F.span(r.clock))
    if figures then
        local items = tonumber(r.items) or 0
        F.setMoney(frame.items, (items > 0 or (tonumber(r.unpriced) or 0) == 0) and items or nil)
    else
        F.clearFigure(frame.items)
    end
    F.setMoney(frame.coin, tonumber(r.coin) or 0)
    local stamp = figures and F.stampText(r) or nil
    if stamp ~= nil then frame.stamp:SetResolver(function() return stamp end) else frame.stamp:Clear() end
    F.call(frame.stamp, stamp ~= nil and "Show" or "Hide")
    F.paintItems(figures and r.rows or {})
    F.paintPresses(state)
end

function F.paint()
    F.paintDue = nil
    if F.frame == nil or not F.shown() then return end
    local ok, r = pcall(shared.reading)
    if not ok or type(r) ~= "table" then return end
    local frame, state = F.frame, shared.state()
    F.reading, F.state, F.folded = r, state, shared.folded()
    F.slots = F.folded and F.slotsText(shared.freeSlots()) or nil
    local title = F.titleText(r, state, F.folded, F.slots)
    frame.header.title:SetResolver(function() return title end)
    if frame.header.arrow ~= nil and F.callable(UI.SetGlyph) then
        UI.SetGlyph(frame.header.arrow, F.folded and "chevronDown" or "chevronUp")
    end
    if F.folded then F.clearBody() else F.paintBody(r, state) end
    F.layout()
    F.refreshTip()
    local priced = r.oldest ~= nil
    if priced and F.callable(UI.ArmPriceRetraction) then
        UI.ArmPriceRetraction(frame, F.paint, true)
    elseif F.callable(UI.StandDownPriceRetraction) then
        UI.StandDownPriceRetraction(frame)
    end
    F.listenItems(r.unread == true)
    F.armTick(r, priced and not F.folded)
    F.armUndo(state)
end

-- One repaint per frame for whatever asked, and none where one was drawn since.
function F.requestPaint()
    if F.paintDue or F.frame == nil or not F.shown() then return end
    F.paintDue = true
    if F.callable(BBB.ClientAfter) and BBB.ClientAfter(0, F.paintAsked) then return end
    F.paint()
end

function F.paintAsked()
    if F.paintDue then F.paint() end
end

-- ── Building ────────────────────────────────────────────────────────────────

-- The title line: a drag moves the window, a click that was no drag folds it.
function F.buildHeader(frame)
    local header = UI.Frame(frame, { height = F.HEADER,
        point = { { "TOPLEFT", frame, "TOPLEFT", 0, 0 }, { "TOPRIGHT", frame, "TOPRIGHT", 0, 0 } } })
    if header == nil then return nil end
    F.answer(header, F.titleEnter, function()
        if not F.dragged then F.onFold() end
    end)
    F.call(header, "SetScript", "OnMouseDown", function() F.dragged = nil end)
    if F.call(frame, "SetMovable", true) and F.callable(header.RegisterForDrag) then
        pcall(header.RegisterForDrag, header, "LeftButton")
        F.call(header, "SetScript", "OnDragStart", function()
            F.dragged = true
            F.call(frame, "StartMoving")
        end)
        F.call(header, "SetScript", "OnDragStop", function()
            F.call(frame, "StopMovingOrSizing")
            F.call(frame, "SetUserPlaced", false)
            F.keepPlace()
        end)
    end
    header.title = UI.Label(header, { font = "head", color = "text.head",
        point = { "LEFT", header, "LEFT", F.PAD, 0 } })
    header.close = UI.Button(header, { kind = "ghost", native = true,
        templates = { "UIPanelCloseButton" }, caption = "CLOSE", sound = "windowClose",
        point = { "RIGHT", header, "RIGHT", -4, 0 }, onClick = F.onClose })
    if header.title == nil or header.close == nil then return nil end
    header.arrow = F.callable(UI.Glyph) and UI.Glyph(header, "chevronUp", { size = F.ARROW,
        token = "text.mid", point = { "RIGHT", header.close, "LEFT", -F.ICON_GAP, 0 } }) or nil
    F.passRight(header.close)
    if F.callable(UI.NativeTemplate) and UI.NativeTemplate(header.close) ~= nil then
        F.call(header.close, "SetCaption", nil)
        F.call(header.close.caption, "Hide")
        F.call(header.close, "SetSize", F.CLOSE, F.CLOSE)
    else
        F.call(header.close, "SetWidth", 64)
    end
    return header
end

-- A press as wide as the widest word it will ever show, so the one beside it never moves.
function F.press(frame, words, onClick)
    local press = UI.Button(frame, { kind = "ghost", height = F.PRESS, minWidth = F.PRESS_LEAST,
        onClick = onClick })
    if press == nil then return nil end
    F.passRight(press)
    press.wide = F.PRESS_LEAST
    for _, each in ipairs(words) do
        F.say(press, each)
        local ok, fit = F.call(press, "FitWidth")
        press.wide = math.max(press.wide, ok and F.number(fit) or 0)
    end
    press.said = nil
    F.call(press, "SetWidth", press.wide)
    F.call(press, "Hide")
    return press
end

function F.build()
    if F.frame ~= nil then return true end
    if not (F.callable(UI.Panel) and F.callable(UI.Frame) and F.callable(UI.Label)
        and F.callable(UI.MoneyText) and F.callable(UI.TextBlock) and F.callable(UI.Button)) then
        return false
    end
    local okEvents, events = pcall(_G.CreateFrame, "Frame")
    F.events = okEvents and events or nil
    F.call(F.events, "SetScript", "OnEvent", function(_, event)
        if event == "PLAYER_REGEN_ENABLED" then return F.passWaiting() end
        F.requestPaint()
    end)
    local frame = UI.Panel(_G.UIParent, { width = F.WIDTH_MIN, height = F.HEADER })
    if frame == nil then return false end
    F.call(frame, "Hide")
    F.call(frame, "EnableMouse", false)
    F.call(frame, "SetClampedToScreen", true)
    F.call(frame, "SetFrameStrata", "LOW")
    F.frame = frame
    local T = F.TEXT
    frame.header = F.buildHeader(frame)
    frame.clock = F.press(frame, { T.start, T.pause, T.resume }, F.onClock)
    frame.reset = F.press(frame, { T.reset, T.undo }, F.onReset)
    if frame.header == nil or frame.clock == nil or frame.reset == nil then
        F.frame = nil
        return false
    end
    F.call(frame.clock, "SetPoint", "TOPRIGHT", frame, "TOPRIGHT", -F.PAD, -F.HEADER)
    F.call(frame.reset, "SetPoint", "TOPRIGHT", frame.clock, "TOPLEFT", -F.PRESS_GAP, 0)
    frame.time = F.figureRow(frame, "time", F.timeEnter)
    frame.items = F.figureRow(frame, "items", F.itemsEnter)
    frame.coin = F.figureRow(frame, "coin")
    frame._figureRows = { frame.time, frame.items, frame.coin }
    frame.stamp = UI.TextBlock(frame, { maxLines = 2, font = "small", color = "text.low" })
    F.call(frame.stamp, "Hide")
    frame._itemRows, frame._runRows = {}, {}
    frame.more = F.moreRow(frame)
    F.call(frame, "SetScript", "OnMouseWheel", F.onWheel)
    F.call(frame, "EnableMouseWheel", false)
    F.wheel = false
    if not F.call(frame, "HookScript", "OnHide", F.onHide) then
        F.call(frame, "SetScript", "OnHide", F.onHide)
    end
    if not F.call(frame, "HookScript", "OnShow", F.onShow) then
        F.call(frame, "SetScript", "OnShow", F.onShow)
    end
    -- Prices moved: a data delivery, a paste, a peer's snapshot or the player's own scan.
    if F.callable(BBB.RegisterPriceSourcesListener) then
        pcall(BBB.RegisterPriceSourcesListener, BBB, F.requestPaint)
    end
    if F.callable(BBB.RegisterScanSnapshotListener) then
        pcall(BBB.RegisterScanSnapshotListener, BBB, F.requestPaint)
    end
    return true
end

-- ── Showing and hiding ──────────────────────────────────────────────────────

function F.bring()
    if not F.build() then return false end
    -- It stays up over a session the player resets, a /reload later too.
    shared.setUp(true)
    if not F.shown() then
        F.place()
        F.showing = true
        F.call(F.frame, "Show")
        F.showing = nil
    end
    F.paint()
    return true
end

-- The player's own word: on for every character, and on screen at once.
function F.show()
    if BBB.LOOT_SESSION_ENABLED == false or not F.build() or not shared.setOn(true) then return false end
    return F.bring()
end

function F.hide()
    shared.setOn(false)
    shared.setUp(false)
    if F.frame ~= nil then F.call(F.frame, "Hide") end
    return true
end

-- Whether the window belongs on screen now: switched on, and this character has looted, or the player
-- brought it before that.
function F.wanted() return BBB.LOOT_SESSION_ENABLED ~= false and shared.on() and shared.up() end

-- The interface was hidden and shown again, so the figures cleared by `onHide` are drawn anew.
function F.onShow()
    if F.showing then return end
    F.paint()
end

function F.onHide()
    F.gen = F.gen + 1
    F.ticking, F.undoing, F.paintDue, F.reading, F.state = nil, nil, nil, nil, nil
    F.all, F.first, F.widest = nil, 0, {}
    F.listenItems(false)
    F.tipLeave(F.frame.header)
    F.clear(F.frame.header.title)
    F.clearBody()
    if F.callable(UI.StandDownPriceRetraction) then UI.StandDownPriceRetraction(F.frame) end
end

-- Closing turns the Settings switch off.
function F.onClose()
    if F.callable(BBB.SetPreference) then
        local ok, done = pcall(BBB.SetPreference, BBB, "loot.session", false)
        if ok and done == true then return end
    end
    F.hide()
end

function F.onFold()
    shared.setFolded(not shared.folded())
    F.all, F.first = nil, 0
    F.paint()
end

-- Drawn in the click, so that the next one finds the words it turned.
function F.onClock()
    if not F.meant(F.frame.clock) then return end
    shared.pressClock()
    F.paint()
end

-- The press does what it says: a paint of Undo that has run out changes nothing.
function F.onReset()
    if not F.meant(F.frame.reset) then return end
    if F.frame.reset.said == F.TEXT.undo then
        shared.takeBack()
    elseif F.callable(BBB.LootSessionReset) then
        pcall(BBB.LootSessionReset, BBB)
    end
    F.all, F.first, F.widest = nil, 0, {}
    F.paint()
end

shared.onChange = function()
    if F.shown() then return F.requestPaint() end
    if F.wanted() then F.bring() end
end

-- The bags moved: a folded line whose words for them did is drawn again, which reads every price.
shared.onBags = function()
    if F.folded and F.shown() and F.slotsText(shared.freeSlots()) ~= F.slots then F.requestPaint() end
end

shared.onEnterWorld = function()
    if F.wanted() then F.bring() end
end

if F.callable(BBB.RegisterPreference) then
    BBB:RegisterPreference({
        id = "loot.session", page = "game", group = "bags", kind = "toggle", default = false,
        beside = "bags.space", command = "/bbb loot",
        offered = function() return BBB.LOOT_SESSION_ENABLED ~= false end,
        read = function() return shared.on() end,
        write = function(_, on)
            if on then return F.show() end
            return F.hide()
        end,
        label = function() return label("PREF_LOOT_SESSION_LABEL", "Loot") end,
        text = F.TEXT.name,
        hint = function()
            return label("PREF_LOOT_SESSION_HINT",
                "Adds up the value of your loot and coin this session.")
        end,
    })
end

--- The window once it was first shown, else nil: for a picture or a test to read.
function UI.LootSessionFrame()
    return F.frame
end

--- The Leveling step's banner came: at its home the window moves clear of it.
function BBB.LootSessionMakeRoom()
    if F.shown() then F.place() end
end

--- `/bbb loot`: the window shown, or hidden where it stands, through its Settings switch.
--- Answers whether it moved.
function BBB.LootSessionToggle()
    if BBB.LOOT_SESSION_ENABLED == false or not F.callable(BBB.SetPreference) then return false end
    local ok, done = pcall(BBB.SetPreference, BBB, "loot.session", not F.shown())
    return ok and done == true
end

--- A left click on the minimap button, or on our row of the game's addon list: with Shift held it is
--- the loot window's, and answers true. Any other click is the caller's.
function BBB.LootSessionShiftClick()
    local down = rawget(_G, "IsShiftKeyDown")
    if BBB.LOOT_SESSION_ENABLED == false or not F.callable(down) then return false end
    local ok, held = pcall(down)
    if not ok or BBB.PlainValue(held) ~= true then return false end
    BBB.LootSessionToggle()
    return true
end

--- The words for that click on the button's hover, or nil where the window is switched off.
function BBB.LootSessionHint()
    if BBB.LOOT_SESSION_ENABLED == false then return nil end
    return F.TEXT.shiftClick()
end
