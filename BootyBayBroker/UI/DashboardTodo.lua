-- UI/DashboardTodo.lua — Retail and WoW Forever (`_Mainline.toc` alone lists it): the Dashboard's To
-- do card, under its tiles (UI/ViewDashboard.lua builds, paints and lays it, and lends it its
-- helpers): sale gold on its way, what is waiting, the player's auctions, and what earns gold now
-- (EarnNow.lua). Five lines at most, each the press to the page its figure comes from; with none
-- the card is not drawn. A figure here is that page's own, and no line is set against another.

local _, BBB = ...

BBB.UI = BBB.UI or {}
local UI = BBB.UI

-- NAME: where a line's words start; FOOT: what the card keeps under its last line, whose own row has
-- air of its own; the most lines there are, the most of them that wait, and the most sales a hover names.
local D = { MOST = 5, WAITING = 2, SALES = 12, ICON = 14, NAME = 24, EDGE = 4, GAP = 8, FOOT = 5 }
UI.DashboardTodo = D

local label = BBB.LocaleLabel

local function callable(value) return type(value) == "function" end

-- One of the addon's own calls, its answers; nil where it is absent or raised.
local function ask(name, ...)
    local fn = BBB[name]
    if not callable(fn) then return nil end
    local ok, a, b, c = pcall(fn, BBB, ...)
    if ok then return a, b, c end
    return nil
end

local function text(value)
    return type(value) == "string" and value ~= "" and value or nil
end

local W = {
    title = function() return label("UI_DASH_TODO_TITLE", "To do") end,
    coming = function() return label("UI_DASH_COMING_TITLE", "Gold on the way") end,
    net = function() return label("UI_DASH_COMING_TOTAL", "After the cut") end,
    sales = function() return label("UI_DASH_SOLD", "Sales") end,
    more = function(count) return BBB.FormatLabel("UI_DASH_TODO_MORE", "… and %d more", count) end,
    bags = function() return label("AUC_PANE_POST_BAGS", "Post from your bags") end,
    ready = function() return label("CRAFT_COOLDOWN_READY", "Ready") end,
    craft = function(name) return BBB.FormatLabel("UI_DASH_NOW_CRAFT", "Craft %s", name) end,
    each = function() return label("UI_DASH_NOW_PROFIT", "profit each") end,
    farm = function(name) return BBB.FormatLabel("UI_DASH_NOW_FARM", "Farm %s", name) end,
    hour = function() return label("FARMS_HERO_HOUR", "an active hour") end,
    runs = function() return label("FARMS_HERO_HOUR_RUNS", "an hour, resets included") end,
    listed = function() return label("UI_DASH_AUC_LISTED", "Listed") end,
    asked = function() return label("UI_DASH_AUCTIONS_ASKED", "Total buyout") end,
    sold = function() return label("UI_DASH_AUC_SOLD", "Sold in range") end,
    short = function() return label("UI_DASH_AUC_SHORT", "Ending soon") end,
    undercut = function() return label("AUC_OWNED_UNDERCUT", "Undercut") end,
    partial = function() return label("UI_DASH_AUC_PARTIAL", "part of the list") end,
}

function W.oldest(age) return BBB.FormatLabel("UI_DASH_VALUE_OLDEST", "oldest price: %s", age) end

-- `more`: there may be others than those counted.
function W.posted(count, undercut, more)
    local said = undercut > 0
        and BBB.FormatLabel("AUC_STATUS_POSTED_UNDERCUT", "%d posted · %d undercut", count, undercut)
        or BBB.FormatLabel("AUC_STATUS_POSTED", "%d posted", count)
    return more and (said:gsub(count, "%0+", 1)) or said
end

-- ── What the lines say ──────────────────────────────────────────────────────

local function reachable(id)
    return not callable(UI.SectionReachable) or UI.SectionReachable(id) == true
end

local function open(id)
    return reachable(id) and callable(UI.ShowSection) and UI.ShowSection(id) == true
end

-- Whether a line may lead to a farm: Settings can switch farms off while their page stands.
local function farmsOn() return reachable("routes") and ask("FarmsOn") ~= false end

-- A price's own source and age, in words.
local function ageOf(quote, figure)
    return type(quote) == "table" and text(ask("PriceAgeText", quote, figure, true, true)) or nil
end

-- Whether the character knows a recipe not hidden from the Recipes tab: the craft line names no other.
local function crafts()
    local hidden = {}
    for _, key in ipairs(ask("CraftBomHidden") or {}) do hidden[key] = true end
    for _, known in ipairs(ask("CraftKnownRecipes") or {}) do
        if not hidden[known.key] then return true end
    end
    return false
end

--- How many of the three lines on what earns gold may come for the Dashboard's `model`, by what is
--- cheap to know before any of them is read.
function D.expected(model)
    local items = type(model.items) == "table" and model.items or {}
    local count = items.posts and reachable("auctioning") and 1 or 0
    if reachable("crafting") and crafts() then count = count + 1 end
    if callable(BBB.FarmsFirstJob) and farmsOn() then count = count + 1 end
    return count
end

-- Sale gold on its way to this character: what it brings after the cut and when the next comes. For
-- whoever hid My auctions it leads to the Ledger, where a sale is booked once its letter is read.
function D.coming(model)
    local coming = model.coming
    if type(coming) ~= "table" or (tonumber(coming.count) or 0) < 1 then return nil end
    return { kind = "coming", section = reachable("myauctions") and "myauctions" or "ledger", name = W.coming(),
        detail = text(ask("SaleNoticesDueText", coming)), copper = coming.copper,
        plus = coming.more == true, tip = function(tip, tips, money)
            tips.note(tip, W.net())
            tips.row(tip, W.sales(), tostring(coming.count))
            local entries = coming.entries or {}
            for i = 1, math.min(#entries, D.SALES) do
                local entry = entries[i]
                local net = money(entry.net)
                if net ~= nil and entry.some then net = net .. "+" end
                tips.row(tip, entry.some and entry.name or ("%d %s"):format(entry.qty, entry.name), net)
                local due = text(ask("SaleNoticesDueText", { nextDue = entry.due, nextExact = entry.exact,
                    now = coming.now }))
                if due then tips.note(tip, due, true) end
            end
            if #entries > D.SALES then tips.note(tip, W.more(#entries - D.SALES)) end
        end }
end

-- The crafts with a long cooldown that are ready again, as one line that opens the first of them.
-- `mine`: the page shows the character playing, `all` every character; `named`: the recipe the craft
-- line names, which says of itself that it is ready.
function D.cooldown(mine, all, named)
    if not mine or not reachable("crafting") then return nil end
    local ready = {}
    for _, row in ipairs(ask("CooldownRows") or {}) do
        if row.ready and (row.self and "s:" .. tostring(row.spell) ~= named or all and not row.self) then
            ready[#ready + 1] = row
        end
    end
    local first = ready[1]
    if first == nil then return nil end
    local detail = nil
    if #ready > 1 then
        detail = BBB.FormatLabel("UI_LAUNCHER_COOLDOWN_MORE", "+%d more", #ready - 1)
    elseif not first.self then
        detail = first.character
    end
    return { kind = "cooldown", section = "crafting", name = first.itemName,
        detail = detail, words = W.ready(),
        press = function()
            if first.self and first.spell ~= nil then
                return ask("ShowCraftRecipe", "s:" .. tostring(first.spell))
            end
            -- Another character's recipe and the Salt Shaker are on no list here, but the cooldowns' own.
            if open("crafting") then ask("SelectCraftingTab", "cooldowns") end
        end,
        tip = function(tip, tips)
            for _, row in ipairs(ready) do tips.row(tip, row.itemName, row.character) end
        end }
end

-- A section with work waiting, as its row in the sidebar says it. The Market's number counts its price
-- alerts reached: the line says that in the words of the row's hover, and opens them.
function D.waiting(row, plan)
    local market = row.section == "market" and callable(UI.Section) and UI.Section("market") or nil
    local alerts = market and callable(market.badgeText) and text(market.badgeText()) or nil
    if alerts ~= nil then
        return { kind = "section", section = "market", state = row.state, name = alerts,
            press = UI.MarketShowStarred }
    end
    local deadline = row.section == "tasks" and type(plan) == "table" and plan.status == "active"
        and tonumber(plan.expiresAt) or nil
    return { kind = "section", section = row.section, state = row.state,
        name = callable(UI.SectionLabel) and UI.SectionLabel(row.section) or row.section,
        words = row.count and tostring(row.count) or nil, deadline = deadline }
end

-- The player's auctions as last read. `undercut` is the sidebar's own badge, of the character playing,
-- where it has one and the page counts that character's.
function D.auctions(model, undercut)
    local a = type(model.auctions) == "table" and model.auctions or {}
    local count = a.state == "numbers" and tonumber(a.count) or 0
    if count < 1 or not reachable("myauctions") then return nil end
    local under = undercut ~= nil and undercut.state == "warn" and tonumber(undercut.count) or 0
    return { kind = "auctions", section = "myauctions", state = under > 0 and undercut.state or nil,
        name = callable(UI.SectionLabel) and UI.SectionLabel("myauctions") or "myauctions",
        detail = W.posted(count, under, a.partial), copper = a.asked, plus = a.partial == true,
        tip = function(tip, tips, money)
            tips.row(tip, W.listed(), tostring(count))
            if under > 0 then tips.row(tip, W.undercut(), tostring(under)) end
            tips.row(tip, W.asked(), money(a.asked or 0))
            tips.row(tip, W.sold(), tostring(a.sold or 0))
            tips.row(tip, W.short(), tostring(a.short or 0))
            local age = tonumber(a.at) and text(ask("ScanAgeText", a.at)) or nil
            local foot = age and BBB.FormatLabel("UI_DASH_AUC_READ", "read %s", age) or nil
            if a.partial then
                foot = (foot and foot .. BBB.JoinSeparator() or "") .. W.partial()
            end
            if foot then tips.note(tip, foot) end
        end }
end

function D.bags(held)
    if type(held) ~= "table" or not reachable("auctioning") then return nil end
    return { kind = "bags", section = "auctioning", name = W.bags(), copper = held.copper,
        at = held.at, age = function() return ageOf(held.quote, held.figure) end,
        several = held.stacks > 1 }
end

function D.craft(held)
    if type(held) ~= "table" or not reachable("crafting") then return nil end
    local name = text(ask("CraftBomRecipeName", held.row))
    if name == nil then return nil end
    -- A long cooldown that is over is said where how it sells stands, and the hover has both.
    local sells = text(ask("CraftSellsText", held.row.math))
    local ready = ask("CooldownReady", held.key) == true and W.ready() or nil
    return { kind = "craft", section = "crafting", name = W.craft(name), copper = held.profit,
        unit = W.each(), detail = ready or sells, tip = ready and function(tip, tips)
            tips.note(tip, ready)
            if sells ~= nil then tips.note(tip, sells) end
        end or nil,
        at = held.oldest and ask("CraftFigureStamp", held.oldest) or nil,
        age = function() return held.oldest and text(ask("CraftFigureAgeText", held.oldest)) or nil end,
        several = held.oldest ~= nil and not (callable(BBB.CraftFigureShipped)
            and BBB.CraftFigureShipped(held.oldest)),
        press = function() return ask("ShowCraftRecipe", held.key) end }
end

-- The farm by the farm page's own words. No drop stands beside it here, so its name says one: a kill area
-- keeps its drop's name, and a gathering zone, which that page names by the zone alone, has what it brings.
function D.farm(held, onArrive)
    local page = BBB.FARMS_VIEW and BBB.FARMS_VIEW.W or nil
    local row = type(held) == "table" and held.row or nil
    if row == nil or page == nil or not farmsOn() then return nil end
    local name = page.name(row, onArrive)
    if row.kind == "m" or row.kind == "h" then
        name = BBB.FormatLabel("FARMS_NAME", "%s · %s", name, page.leadName(row, onArrive))
    end
    local coins = page.exact(BBB.FarmRound(row.copper))
    if coins == nil then return nil end
    local stamp = type(held.stamp) == "table" and held.stamp or {}
    return { kind = "farm", section = "routes", name = W.farm(name),
        words = row.kind == "r" and page.upTo() .. " " .. coins
            or BBB.FormatLabel("FARMS_ABOUT", "About %s", coins),
        unit = row.kind == "d" and W.runs() or W.hour(), several = true,
        at = tonumber(stamp.at), age = function() return ageOf(stamp.quote, stamp.figure) end,
        press = function() return ask("FarmsShowRow", row) end }
end

--- The card's lines for the Dashboard's `model`, top to bottom. `held` is BBB:EarnNow's answer (nil
--- for none) and `pending` how many of its three may still come, each of which keeps its place. Sale
--- gold on its way, two things that wait, the bags and the craft always stand; the farm and auctions
--- of which none is undercut take what is left of the five. Undercut auctions wait first after a
--- ready cooldown, since they alone lose by it.
function D.lines(model, held, pending, onArrive)
    local all = model.scope == "all"
    local shown = type(model.characters) == "table" and model.characters[1] or nil
    local mine = all or (shown ~= nil and shown.current == true)
    local earn, craft = {}, nil
    if mine and held ~= nil then
        earn[1], craft = D.bags(held.bags), D.craft(held.craft)
        earn[#earn + 1] = craft
        earn[#earn + 1] = D.farm(held.farm, onArrive)
    end
    local out, waiting, badge = {}, {}, nil
    out[1] = mine and D.coming(model) or nil
    waiting[1] = D.cooldown(mine, all, craft and held.craft.key)
    local todo = type(model.todo) == "table" and model.todo or {}
    for _, row in ipairs(todo.rows or {}) do
        if row.section == "myauctions" then badge = row end
    end
    local auctions = D.auctions(model, mine and badge or nil)
    if badge ~= nil and auctions == nil then
        waiting[#waiting + 1] = D.waiting(badge)
    elseif auctions ~= nil and auctions.state ~= nil then
        waiting[#waiting + 1], auctions = auctions, nil
    end
    for _, row in ipairs(todo.rows or {}) do
        if row ~= badge then waiting[#waiting + 1] = D.waiting(row, todo.plan) end
    end
    local places = D.MOST - #out - math.min(D.WAITING, #waiting)
    while #earn > places do earn[#earn] = nil end
    for i = 1, math.min(D.WAITING, #waiting) do out[#out + 1] = waiting[i] end
    if places - #earn - (pending or 0) > 0 then out[#out + 1] = auctions end
    for _, line in ipairs(earn) do out[#out + 1] = line end
    return out
end

-- ── The card ────────────────────────────────────────────────────────────────

-- The words a line's hover says: its name whole, what stands behind its figure, its price's age.
local function hover(card, row)
    return function(tip)
        local line, kit = row.line, card.kit
        if line == nil then return false end
        local tips = kit.tips
        local function money(copper) return kit.money(copper, kit.numberSize("small")) end
        local figure = line.words
        if line.copper ~= nil then figure = money(line.copper) end
        if figure ~= nil and line.plus then figure = figure .. "+" end
        if figure ~= nil and line.unit ~= nil then figure = figure .. " " .. line.unit end
        tips.head(tip, line.name, figure)
        if line.tip ~= nil then line.tip(tip, tips, money) elseif line.detail ~= nil then tips.note(tip, line.detail) end
        local age = line.age ~= nil and line.age() or nil
        if age ~= nil then tips.note(tip, line.several and W.oldest(age) or age) end
        local day = line.deadline ~= nil and kit.shortDate(line.deadline, false) or nil
        if day ~= nil then
            tips.note(tip, BBB.FormatLabel("UI_DASH_SYNC_PLAN", "Task list good until %s", day))
        end
        return line.tip ~= nil or age ~= nil or day ~= nil or row.cut == true
    end
end

--- The card, built once: `kit` is the page's own helpers (UI/ViewDashboard.lua `lay.todoKit`).
function D.build(kit, surface)
    local card = kit.newCard(surface, W.title)
    if card == nil then return nil end
    card.kit, card.rows, card.slots = kit, {}, 0
    for i = 1, D.MOST do
        -- Borderless: a row of a list, not an outlined press.
        local row = UI.Button(card, { kind = "ghost", border = false, width = 180, height = kit.ROW_H,
            onClick = function(self)
                local line = self.line
                if line == nil then return end
                if line.press ~= nil then line.press() else open(line.section) end
            end })
        if row ~= nil then
            local at = { "LEFT", row, "LEFT", D.EDGE, 0 }
            row.glyph = kit.newLabel(row, "small", "text.hi", "LEFT", { width = 14 })
            kit.call(row.glyph, "SetPoint", "LEFT", row, "LEFT", D.EDGE, 0)
            row.mark = kit.glyphTexture(row, 12)
            kit.call(row.mark, "SetPoint", "LEFT", row, "LEFT", D.EDGE + 1, 0)
            row.icon = callable(UI.SectionMark)
                and UI.SectionMark(row, nil, { size = D.ICON, token = "text.mid", point = at }) or nil
            row.name = kit.newLabel(row, "body", "text.mid", "LEFT")
            row.detail = kit.newLabel(row, "small", "text.low", "LEFT")
            row.count = kit.newLabel(row, "num", "text.hi", "RIGHT")
            row.unit = kit.newLabel(row, "small", "text.low", "RIGHT")
            for _, region in ipairs({ row.name, row.detail, row.count, row.unit }) do
                kit.call(region, "SetWordWrap", false)
            end
            kit.hookTooltip(row, hover(card, row), true)
            kit.call(row, "HookScript", "OnLeave", function() D.left(card) end)
            kit.call(row, "Hide")
            card.rows[i] = row
            card["row" .. i] = row
        end
    end
    kit.call(card, "EnableMouse", true)
    kit.call(card, "HookScript", "OnLeave", function() D.left(card) end)
    return card
end

local function over(card)
    if not callable(card.IsMouseOver) then return false end
    local ok, is = pcall(card.IsMouseOver, card)
    return ok and BBB.PlainValue(is) == true
end

-- The pointer left the card, which had lines to change under it.
function D.left(card)
    if card.owed and not over(card) then
        card.owed = nil
        card.kit.repaint()
    end
end

-- The figure of one line, `tight` or with its coins spaced.
local function figure(kit, line, tight)
    if line.copper == nil then return line.words end
    local money = kit.money(line.copper, kit.numberSize("num"), tight)
    if money ~= nil and line.plus then money = money .. "+" end
    return money
end

--- Paint `card` for `model`; `held` and `pending` as D.lines takes them. Answers whether it holds
--- anything. A line drawn that would go or change places waits while the pointer is on the card; one
--- that comes under them all does not, and a figure whose price may no longer be shown goes at once.
function D.paint(card, model, held, pending)
    local kit, coming = card.kit, pending or 0
    local lines = D.lines(model, held, coming, kit.repaint)
    local key, was = {}, card.key
    for i, line in ipairs(lines) do key[i] = line.kind .. ":" .. line.section .. ":" .. line.name .. "\031" end
    key = table.concat(key)
    local ended = held == nil and D.priced(card)
    if was ~= nil and key:sub(1, #was) ~= was and not ended and over(card) then
        card.owed = true
        return card.filled == true
    end
    card.key, card.owed = key, nil
    card.lines, card.filled = lines, #lines + coming > 0
    -- The card never grows shorter while it is up, so nothing under it moves for a line that goes.
    card.slots = card.filled and math.max(card.slots, math.min(D.MOST, #lines + coming)) or 0
    for i, row in ipairs(card.rows) do
        local line = lines[i]
        row.line, row.section = line, line and line.section or nil
        if line ~= nil then
            kit.stateMark(row, line.state)
            if row.icon ~= nil and callable(UI.SetSectionMark) then
                local drawn = UI.SetSectionMark(row.icon, line.state == nil and line.section or nil)
                kit.show(row.icon, drawn)
            end
            kit.setValue(row.name, line.name)
            kit.setValue(row.detail, line.detail)
            kit.setValue(row.count, figure(kit, line))
            kit.setValue(row.unit, line.unit)
        end
        kit.show(row, line ~= nil)
    end
    return card.filled
end

-- One line across `width`: its figure whole at the right, its name before it, and between the two
-- the detail where there is room for all of it; else the hover alone says that.
local function layRow(kit, row, width)
    local line = row.line
    if line == nil then return end
    -- A face can draw a few units wider than it measures.
    local function need(region)
        local wide = kit.textWidth(region, 4 * width)
        return wide > 0 and math.ceil(wide) + UI.SectionTextSlack(wide) or 0
    end
    kit.setValue(row.count, figure(kit, line))
    local unitW, countW = line.unit and need(row.unit) or 0, need(row.count)
    local nameW, detailW = need(row.name), line.detail and need(row.detail) or 0
    local function room()
        return width - D.NAME - D.EDGE - countW - (unitW > 0 and unitW + D.EDGE or 0)
            - (countW > 0 and D.GAP or 0)
    end
    -- Money sets its coins tight before a name is cut.
    if nameW > room() and line.copper ~= nil then
        kit.setValue(row.count, figure(kit, line, true))
        countW = need(row.count)
    end
    local left = room()
    local detailed = detailW > 0 and nameW + D.GAP + detailW <= left
    local spare = left - nameW - (detailed and D.GAP + detailW or 0)
    local extra = math.min(kit.coinRoom(line.copper), math.max(0, spare))
    countW, left = countW + extra, left - extra
    row.cut = nameW > left or (detailW > 0 and not detailed)
    local edge = width - D.EDGE
    kit.middle(row.unit, row, edge - unitW, math.max(1, unitW))
    kit.show(row.unit, unitW > 0)
    if unitW > 0 then edge = edge - unitW - D.EDGE end
    kit.middle(row.count, row, edge - countW, math.max(1, countW))
    kit.middle(row.name, row, D.NAME, math.max(1, detailed and nameW or left))
    kit.middle(row.detail, row, D.NAME + nameW + D.GAP, math.max(1, detailW))
    kit.show(row.detail, detailed)
end

--- Lay the card for one width, its lines on the pitch of the card's beside it. Answers the height
--- they need.
function D.layout(card, width)
    local kit = card.kit
    local inner, rowH = width - 2 * kit.PAD, math.min(kit.rowH(), kit.LINE_H)
    local top = kit.PAD + kit.TITLE_H + 8
    for i, row in ipairs(card.rows) do
        kit.place(row, card, kit.PAD, top + (i - 1) * rowH, inner, rowH)
        layRow(kit, row, inner)
    end
    return top + card.slots * rowH + D.FOOT
end

--- The card came up anew: it takes the height this showing needs, and nothing was under the pointer yet.
function D.opened(card)
    card.slots, card.owed, card.key = 0, nil, nil
end

--- The oldest price behind the lines drawn: its stamp and its words, or nil.
function D.oldest(card)
    local found = nil
    for _, line in ipairs(card.lines or {}) do
        if line.at ~= nil and (found == nil or line.at < found.at) then found = line end
    end
    return found and found.at or nil, found and found.age() or nil
end

--- Whether the card draws a figure a price stands behind.
function D.priced(card)
    for _, line in ipairs(card.lines or {}) do
        if line.age ~= nil then return true end
    end
    return false
end
