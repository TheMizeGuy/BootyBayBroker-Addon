-- CraftOverlay.lua — cost, sell value, auction-house cut and profit drawn inside the
-- game's own profession windows: the core both window adapters (CraftOverlayClassic.lua,
-- CraftOverlayModern.lua) register with. It owns the paint verdict, one recipe's figures,
-- the words and money strings, the addon-owned widgets and keeping them honest while
-- shown, the load-on-demand watcher and the WoW Forever capture nudge.
-- Prices: this file and both adapters read none (tests/support/price_fence.lua keeps them
-- off its allowlist); every figure is CraftQueue.lua's `BBB:CraftMathForRecord`.
-- Read-only toward Blizzard: the Create button must run CraftRecipe / DoTradeSkill from
-- untainted code, so the overlay's frames are its own, parented to Blizzard regions and
-- held here in weak-keyed tables, never stored on a Blizzard frame.

local _, BBB = ...

local label = BBB.LocaleLabel

BBB.UI = BBB.UI or {}
local UI = BBB.UI

-- The release lever, not a player toggle (the overlay rides the tooltip's entitlement and
-- kill switch). False paints nothing but keeps each adapter's `capture` hooks, which fill
-- the crafting menu's recipe index on WoW Forever.
BBB.CRAFT_OVERLAY_ENABLED = true

-- ── Small guards ────────────────────────────────────────────────────────────

local function callable(value) return type(value) == "function" end

-- A method call on anything that may not be a frame, contained: answers `ok, result`.
local function call(object, method, ...)
    if type(object) ~= "table" then return false end
    local fn = object[method]
    if not callable(fn) then return false end
    return pcall(fn, object, ...)
end

local function overlayOff()
    return BBB.CRAFT_OVERLAY_ENABLED == false
end

-- The player's two display switches, `rows` (each recipe row's figure) and `detail` (the
-- selected recipe's block), read as the Settings page reads them (Preferences.lua): a
-- cell is on when it holds a true value, and an unreadable section hides both, as every
-- price surface fails closed. They only hide what the gates below would show.
local function readParts(addon)
    local section = addon:ProfileTable("craftOverlay")
    if type(section) ~= "table" then return false, false end
    return section.rows and true or false, section.detail and true or false
end

local function overlayParts(addon)
    if not callable(addon.ProfileTable) then return false, false end
    local ok, rows, detail = pcall(readParts, addon)
    if not ok then return false, false end
    return rows, detail
end

-- A FontString's whole string width through UI.TextWidth where the kit is loaded (a
-- modern client answers GetStringWidth with the width a region was cut to); the region's
-- own read otherwise. 0 for no text.
local function stringWidth(text)
    if callable(UI.TextWidth) then
        local ok, width = pcall(UI.TextWidth, text, 0)
        if ok and type(width) == "number" and width == width and width >= 0 then
            return width
        end
    end
    local ok, width = call(text, "GetStringWidth")
    width = ok and tonumber(width) or nil
    if width == nil or width ~= width or width < 0 then return 0 end
    return width
end

-- An addon-owned frame. UNNAMED, always: `CreateFrame` publishes a named frame as a
-- global, and nothing here has business being one.
local function createFrame(parent)
    local create = rawget(_G, "CreateFrame")
    if not callable(create) then return nil end
    local ok, frame = pcall(create, "Frame", nil, parent)
    if not ok or type(frame) ~= "table" then return nil end
    return frame
end

-- The game's own small fonts, which every flavor ships under these names, so the
-- figures read as part of the window they sit in rather than as the addon's panel. The
-- name over the block is at the size of the form's own headings ("Reagents:"), never
-- above the figures it introduces.
local FONT = {
    value = "GameFontHighlightSmall",
    label = "GameFontNormalSmall",
    source = "GameFontDisableSmall",
    title = "GameFontNormalSmall",
}

local function createText(frame, template)
    local ok, text = call(frame, "CreateFontString", nil, "OVERLAY", template)
    if not ok or type(text) ~= "table" then return nil end
    return text
end

local TONES = {
    profit = { 0.25, 1.0, 0.25 },
    loss = { 1.0, 0.32, 0.32 },
    cost = { 0.9, 0.9, 0.9 },
    value = { 1.0, 1.0, 1.0 },
    muted = { 0.62, 0.62, 0.62 },
    source = { 0.73, 0.71, 0.66 },
    -- The game's NORMAL_FONT_COLOR, which the item tooltip's branded row wears.
    brand = { 1.0, 0.82, 0 },
}

-- The verdict's hues and the source line's follow the addon's palette at paint time, so
-- the colour vision setting reaches the profession window as it reaches the crafting menu;
-- the literals above stand where the palette is not loaded. The source line takes the
-- window's text.mid rather than the game's disabled grey, which reads under 4.5:1.
local PALETTE = {
    profit = { "state", "ok" }, loss = { "state", "danger" }, source = { "token", "text.mid" },
}

local function toneRGB(tone)
    local color = TONES[tone] or TONES.value
    local r, g, b = color[1], color[2], color[3]
    local from = PALETTE[tone]
    if from ~= nil and callable(BBB.PaletteRGB) then
        local ok, pr, pg, pb = pcall(BBB.PaletteRGB, from[1], from[2], r, g, b)
        if ok and type(pr) == "number" and type(pg) == "number" and type(pb) == "number" then
            r, g, b = pr, pg, pb
        end
    end
    return r, g, b
end

local function paintTone(text, tone)
    call(text, "SetTextColor", toneRGB(tone))
end

-- ── Words ───────────────────────────────────────────────────────────────────

local COIN = "|TInterface\\MoneyFrame\\UI-%sIcon:0:0:2:0|t"
local MAX_COPPER = 2 ^ 52

-- One amount as its largest denomination, cut toward zero, for a row cell with room for a
-- figure and not a sentence: 12g 54s 35c is "12g", 99s 60c is "99s", so the row reads as the
-- start of the exact amount the selected recipe's block shows, never more than it.
local function compactMoney(copper)
    local n = tonumber(copper)
    if n == nil or n ~= n or n < 0 or n >= MAX_COPPER then return nil end
    n = math.floor(n)
    local units, denomination
    if n >= 10000 then
        units, denomination = math.floor(n / 10000), "Gold"
    elseif n >= 100 then
        units, denomination = math.floor(n / 100), "Silver"
    else
        units, denomination = n, "Copper"
    end
    local text = ("%d" .. COIN):format(units, denomination)
    if denomination == "Gold" and units >= 1000 and callable(BBB.GroupDigits) then
        local ok, grouped = pcall(BBB.GroupDigits, text)
        if ok and type(grouped) == "string" then text = grouped end
    end
    return text
end

-- The exact amount with its three coins, the tooltip's own form.
local function fullMoney(copper)
    if not callable(BBB.FormatMoneyIcons) then return nil end
    local ok, text = pcall(BBB.FormatMoneyIcons, BBB, copper)
    if ok and type(text) == "string" then return text end
    return nil
end

--- The one line the detail block shows in place of figures, chosen by why none can
--- show (`BBB:CraftNoFiguresCause`): the addon's own switch, a realm with no market
--- prices at all, a client priced by what arrives, or one only a scan can price.
function BBB:CraftOverlayNoFiguresText(cause)
    if cause == nil and callable(self.CraftNoFiguresLapsedCause) then
        local ok, word = pcall(self.CraftNoFiguresLapsedCause, self)
        if ok then cause = word end
    end
    if cause == "lapsed" then
        return label("CRAFT_OVERLAY_NO_PRICES_LAPSED", "Your in-game prices have ended.")
    elseif cause == "lapsed_scan" then
        return label("CRAFT_NO_PRICES_LAPSED_SCAN",
            "Your in-game prices have ended. Scan the auction house again to bring them back.")
    end
    if cause == "off" then
        return label("CRAFT_OVERLAY_NO_PRICES_OFF", "Prices are switched off in the addon.")
    elseif cause == "no_pool" then
        return label("CRAFT_OVERLAY_NO_PRICES_NO_POOL", "This realm has no market prices.")
    elseif cause == "no_scan" or cause == "delivered" then
        return label("CRAFT_OVERLAY_NO_PRICES_NO_SCAN", "No market prices yet.")
    end
    return label("CRAFT_NO_PRICES",
        "No market prices here yet. Scan the auction house to see costs and profit.")
end

-- An item's name for a "no price for …" line: the crafting menu's own name ladder
-- (the client's cache, requested when cold), else the id rather than a blank.
local function itemName(itemId)
    if callable(BBB.CraftReagentName) then
        local ok, name = pcall(BBB.CraftReagentName, BBB, { itemId = itemId })
        if ok and type(name) == "string" and name ~= "" then return name end
    end
    return tostring(itemId)
end

local function figureWords(fn, value)
    if not callable(fn) then return nil end
    local ok, text = pcall(fn, BBB, value)
    if ok and type(text) == "string" and text ~= "" then return text end
    return nil
end

-- The oldest price behind a sum: the line's words ("oldest price: …"), the source and
-- age alone, and when that price was seen: the last two are what two lines are
-- compared by when the block lays them (Block:SetDetail).
local function oldestWords(sums)
    if not callable(BBB.CraftOldestText) then return nil, nil, nil end
    local ok, text, age, stamp = pcall(BBB.CraftOldestText, BBB, sums)
    if ok and type(text) == "string" and text ~= "" then
        return text, type(age) == "string" and age or text, tonumber(stamp)
    end
    return nil, nil, nil
end

-- When one figure's price was seen (`BBB:CraftFigureStamp`), or nil.
local function figureStamp(figure)
    if not callable(BBB.CraftFigureStamp) then return nil end
    local ok, stamp = pcall(BBB.CraftFigureStamp, BBB, figure)
    return ok and tonumber(stamp) or nil
end

-- ── A paint ─────────────────────────────────────────────────────────────────
-- One memo per paint and the figures stand or fall together (CraftQueue.lua's rule):
-- every row's `Math` first, then the texts, and if a source closed between reads no figure
-- in the pass shows. Another player's book (`BBB:CraftForeignWindow`) shows nothing.

local Paint = {}
Paint.__index = Paint

-- Whether any figure behind one recipe's money ticks (WoW Forever's continuous ages,
-- which count seconds and so need the 1 s refresh while shown).
local function mathTicks(result)
    if not callable(BBB.CraftFigureTicks) then return false end
    local function ticks(figure)
        if type(figure) ~= "table" then return false end
        local ok, answer = pcall(BBB.CraftFigureTicks, BBB, figure)
        return ok and answer == true
    end
    for _, part in ipairs(type(result.parts) == "table" and result.parts or {}) do
        if type(part) == "table" and ticks(part.figure) then return true end
    end
    return ticks(result.valueFigure)
end

-- Runeforging opens in the same modern window as a condensed mode (`compact` in
-- ProfessionsCraftingPageMixin) with no material list or product to price.
local function runeforging()
    local api = rawget(_G, "C_TradeSkillUI")
    local fn = type(api) == "table" and rawget(api, "IsRuneforging") or nil
    if not callable(fn) then return false end
    local ok, answer = pcall(fn)
    return ok and (answer == true or answer == 1)
end

--- A fresh paint: one memo, one read of whose window this is and of the player's two
--- switches over what it draws.
function BBB:CraftOverlayPaint()
    local paint = setmetatable({ foreign = false, ticking = false, drew = false,
        off = overlayOff() }, Paint)
    paint.rows, paint.detail = overlayParts(self)
    if callable(self.CraftQuoteMemo) then
        local ok, memo = pcall(self.CraftQuoteMemo, self)
        if ok and type(memo) == "table" then paint.memo = memo end
    end
    if callable(self.CraftForeignWindow) then
        local ok, foreign = pcall(self.CraftForeignWindow, self)
        paint.foreign = ok and foreign == true
    end
    if not paint.foreign and runeforging() then paint.foreign = true end
    return paint
end

--- Whether this paint draws the recipe rows' figures, and the selected recipe's block:
--- an adapter asks before it works out the money for a part that is switched off.
function Paint:ShowsRows() return self.rows == true end

function Paint:ShowsDetail() return self.detail == true end

--- One recipe record's money for ONE craft (`BBB:CraftMathForRecord`), or nil where
--- the record shows nothing: absent, not learnt, not a craft from a material list, a
--- window that is not this character's, or a paint with both parts switched off.
function Paint:Math(record)
    if self.off or self.foreign or self.memo == nil then return nil end
    if not (self.rows or self.detail) then return nil end
    if type(record) ~= "table" or not callable(BBB.CraftMathForRecord) then return nil end
    local ok, result = pcall(BBB.CraftMathForRecord, BBB, record, self.memo)
    if not ok or type(result) ~= "table" then return nil end
    if not self.ticking and mathTicks(result) then self.ticking = true end
    return result
end

--- Whether this paint's figures may show: some source answered, none that answered
--- earlier has closed since, and the window is this character's own.
function Paint:Usable()
    if self.off or self.foreign or self.memo == nil then return false end
    if not callable(BBB.CraftQuotesUsable) then return false end
    local ok, usable = pcall(BBB.CraftQuotesUsable, BBB, self.memo)
    return ok and usable == true
end

--- Whether a figure this paint read has a ticking age.
function Paint:Ticks() return self.ticking == true end

--- Whether this paint handed out a figure to be drawn.
function Paint:Drew() return self.drew == true end

--- A recipe row's compact figure `{ text, tone, copper, source }` (tone "profit", "loss"
--- or "cost"), or nil. Cost only for a recipe with nothing to sell; nothing where the
--- profit is unknown, since a cost there would read as one. The cell draws `text` with no
--- source or age, which the selected recipe's block names, or with the block switched off
--- the row's own hover; `source` is the oldest price behind it, in the block's words, for
--- that hover (`CraftOverlayRowEnter`). Nil while the rows are switched off, and with the
--- block off for a figure with no source words, which nothing would name.
function Paint:Cell(result)
    if not self.rows or type(result) ~= "table" or not self:Usable() then return nil end
    local copper, tone
    if type(result.profit) == "number" then
        if result.profit < 0 then
            copper, tone = -result.profit, "loss"
        else
            copper, tone = result.profit, "profit"
        end
    elseif result.noOutput and type(result.cost) == "number" then
        copper, tone = result.cost, "cost"
    else
        return nil
    end
    local money = compactMoney(copper)
    if money == nil then return nil end
    local text
    if tone == "loss" then
        text = BBB.FormatLabel("CRAFT_OVERLAY_CELL_LOSS", "-%s", money)
    elseif tone == "profit" then
        text = BBB.FormatLabel("CRAFT_OVERLAY_CELL_PROFIT", "+%s", money)
    else
        text = BBB.FormatLabel("CRAFT_OVERLAY_CELL_COST", "cost %s", money)
    end
    local source
    if tone == "cost" then
        source = oldestWords({ parts = result.parts })
    else
        source = oldestWords(result)
    end
    if not self.detail and (type(source) ~= "string" or source == "") then return nil end
    self.drew = true
    return { text = text, tone = tone, copper = copper, source = source }
end

-- `age` is the source and age the line's `source` words carry, without "oldest
-- price:", and `stamp` when the price behind them was seen: the block lays one source
-- line per distinct age (Block:SetDetail).
local function figureLine(kind, labelText, copper, source, tone, age, stamp)
    return { kind = kind, label = labelText, copper = copper, money = fullMoney(copper),
        source = source, tone = tone or "value", age = age or source, stamp = stamp }
end

local function missingLine(kind, labelText, itemId)
    return { kind = kind, label = labelText, missing = true, tone = "muted",
        money = BBB.FormatLabel("CRAFT_FIGURE_COST_MISSING", "no price for %s",
            itemName(itemId)) }
end

local function noteLine(text)
    return { kind = "note", text = text, tone = "muted" }
end

-- Whether any material the cost took has quality tiers beside it (Retail): the cost
-- is then CraftRowMath's cheapest priced tier of each, which the form's own "Use Best
-- Quality Reagents" allocation need not match, so the block says which it priced.
local function costsTiers(record, result)
    if type(result.cost) ~= "number" then return false end
    for _, entry in ipairs(type(record.reagents) == "table" and record.reagents or {}) do
        if type(entry) == "table" and type(entry.alternatives) == "table"
            and #entry.alternatives > 0 then
            return true
        end
    end
    return false
end

--- The selected recipe's block `{ title, lines }`; each line is a figure (`kind` cost,
--- value, cut, profit or loss, with `money`, `source`, `age`, `stamp`), a missing price
--- (`missing = true`, never a zero) or a `note`; nil where the recipe shows nothing or
--- the block is switched off. The verdict comes first: the legacy pane is 176 tall, so
--- it must sit above the fold.
function Paint:Detail(record, result)
    if self.off or self.foreign or not self.detail then return nil end
    if type(record) ~= "table" or record.learned ~= true or record.produces == "none" then
        return nil
    end
    -- NOTHING TO PRICE is not "no prices": a recipe with no material the game listed
    -- and no product it named made no price read at all, so the no-prices sentence
    -- would blame prices for what the recipe is. It shows nothing.
    if type(result) == "table" and result.noOutput == true
        and (type(result.parts) ~= "table" or #result.parts == 0) then
        return nil
    end
    local detail = { title = label("CRAFT_OVERLAY_TITLE", "BootyBayBroker"), lines = {} }
    local lines = detail.lines
    if type(result) ~= "table" or not self:Usable() then
        lines[1] = noteLine(BBB:CraftOverlayNoFiguresText())
        return detail
    end

    if type(result.profit) == "number" then
        local loss = result.profit < 0
        local source, age, stamp = oldestWords(result)
        lines[#lines + 1] = figureLine(loss and "loss" or "profit",
            loss and label("CRAFT_FIGURE_LOSS", "Loss") or label("CRAFT_FIGURE_PROFIT", "Profit"),
            loss and -result.profit or result.profit, source, loss and "loss" or "profit", age,
            stamp)
    end

    local costLabel = label("CRAFT_FIGURE_COST", "Cost per craft")
    if type(result.cost) == "number" then
        local source, age, stamp = oldestWords({ parts = result.parts })
        lines[#lines + 1] = figureLine("cost", costLabel, result.cost, source, nil, age, stamp)
    elseif result.missing ~= nil then
        lines[#lines + 1] = missingLine("cost", costLabel, result.missing)
    end

    if record.produces == "item" then
        local qty = tonumber(result.outputQty) or 1
        local valueLabel = qty > 1
            and BBB.FormatLabel("CRAFT_OVERLAY_VALUE_MANY", "Sells for · %d made", qty)
            or label("CRAFT_FIGURE_VALUE", "Sells for")
        if type(result.value) == "number" then
            lines[#lines + 1] = figureLine("value", valueLabel, result.value,
                figureWords(BBB.CraftFigureText, result.valueFigure), nil, nil,
                figureStamp(result.valueFigure))
            -- The rate the arithmetic assumed, in the crafting menu's own words.
            local cutLabel = figureWords(BBB.CraftCutRateLabel, result.cutBps)
                or BBB.FormatLabel("CRAFT_FIGURE_CUT", "AH cut · %s%%",
                    ("%.4g"):format((tonumber(result.cutBps) or 0) / 100))
            lines[#lines + 1] = figureLine("cut", cutLabel, result.cut or 0, nil)
        elseif tonumber(record.outputItemId) ~= nil and record.qtyUnknown ~= true then
            -- An unknown count leaves the product unvalued on purpose: its own note
            -- below says so, and a "no price" line would blame a quote that is there.
            lines[#lines + 1] = missingLine("value", valueLabel, tonumber(record.outputItemId))
        end
    end

    if costsTiers(record, result) then
        lines[#lines + 1] = noteLine(label("CRAFT_OVERLAY_CHEAPEST_TIER",
            "Cost uses the cheapest quality of each material."))
    end
    -- An optional or finishing slot is never costed: a reagent slotted there costs more.
    if record.optionalSlot == true and type(result.cost) == "number" then
        lines[#lines + 1] = noteLine(label("CRAFT_OVERLAY_OPTIONAL_UNCOSTED",
            "Cost leaves out optional materials."))
    end
    if record.readable == false then
        lines[#lines + 1] = noteLine(label("CRAFT_OVERLAY_MATS_UNREADABLE",
            "The game did not list what this takes."))
    end
    if record.produces == "item" and record.qtyUnknown == true then
        lines[#lines + 1] = noteLine(label("CRAFT_OVERLAY_QTY_UNKNOWN",
            "The game did not say how many this makes: cost only."))
    elseif record.produces == "target" then
        lines[#lines + 1] = noteLine(label("CRAFT_OVERLAY_COST_ONLY",
            "No item to sell: cost only."))
    elseif record.produces == "unknown" then
        lines[#lines + 1] = noteLine(label("CRAFT_OVERLAY_OUTPUT_UNKNOWN",
            "The game did not name what this makes."))
    end

    for _, line in ipairs(lines) do
        if line.copper ~= nil then
            self.drew = true
            break
        end
    end
    return detail
end

--- Keep what this paint drew honest while `owner` (an addon frame) is shown: the
--- retraction at the open window's end, and the 1 s refresh where an age ticks.
function Paint:Finish(owner, repaint)
    return BBB:CraftOverlayArm(owner, repaint, self:Drew(), self:Ticks())
end

-- ── Keeping figures honest while shown ──────────────────────────────────────
-- Both keepers hang on an addon-owned owner frame: the retraction (UI.ArmPriceRetraction)
-- repaints when the earliest open window ends, and for Forever's continuous source, whose
-- ages count seconds, a child frame's OnUpdate repaints once a second while it is shown.

local TICK_SECONDS = 1

local tickers = setmetatable({}, { __mode = "k" })

local function visible(frame)
    local ok, shown = call(frame, "IsVisible")
    return ok and shown == true
end

local function standDownTick(owner)
    local state = tickers[owner]
    if state == nil or not state.armed then return end
    call(state.frame, "SetScript", "OnUpdate", nil)
    state.armed = false
end

local function armTick(owner, repaint)
    local state = tickers[owner]
    if state == nil then
        local frame = createFrame(owner)
        if frame == nil then return false end
        call(frame, "SetSize", 1, 1)
        call(frame, "SetPoint", "TOPLEFT", owner, "TOPLEFT", 0, 0)
        -- A handle on the owner (always an addon frame), so the frame walk reaches it.
        owner.tick = frame
        state = { frame = frame, armed = false }
        tickers[owner] = state
    end
    state.repaint = repaint
    if state.armed then return true end
    local elapsed = 0
    local ok = call(state.frame, "SetScript", "OnUpdate", function(_, delta)
        elapsed = elapsed + (tonumber(delta) or 0)
        if elapsed < TICK_SECONDS then return end
        elapsed = 0
        if visible(owner) and callable(state.repaint) then pcall(state.repaint) end
    end)
    state.armed = ok and true or false
    return state.armed
end

--- Arm (or stand down) the two keepers for `owner`: the retraction when this paint
--- `drew` a figure, and the 1 s tick when one of them is `ticking` too. Answers
--- whether anything is armed.
function BBB:CraftOverlayArm(owner, repaint, drew, ticking)
    if drew and callable(self.CraftNoteFiguresShown) then self:CraftNoteFiguresShown() end
    if type(owner) ~= "table" then return false end
    local armed = false
    if drew and callable(repaint) then
        if callable(UI.ArmPriceRetraction) then
            local ok, answer = pcall(UI.ArmPriceRetraction, owner, repaint, ticking == true)
            armed = ok and answer == true
        end
    elseif callable(UI.StandDownPriceRetraction) then
        pcall(UI.StandDownPriceRetraction, owner)
    end
    if drew and ticking and callable(repaint) then
        armed = armTick(owner, repaint) or armed
    else
        standDownTick(owner)
    end
    return armed
end

--- Stand down both keepers for `owner` (the surface stopped drawing figures).
function BBB:CraftOverlayStandDown(owner)
    if type(owner) ~= "table" then return end
    if callable(UI.StandDownPriceRetraction) then pcall(UI.StandDownPriceRetraction, owner) end
    standDownTick(owner)
end

-- ── Widgets ─────────────────────────────────────────────────────────────────
-- The addon's own frames, parented to the Blizzard region they decorate and held here
-- weak-keyed by it; a recycled region keeps its one cell. A factory that cannot build
-- answers nil for the session.

local owners = setmetatable({}, { __mode = "k" })

--- An invisible addon frame under `host`, the owner a paint's keepers hang on for a
--- surface that is not one cell or block (a whole recipe list). One per host.
function BBB:CraftOverlayOwner(host)
    if type(host) ~= "table" then return nil end
    local held = owners[host]
    if held ~= nil then return held or nil end
    local frame = createFrame(host)
    if frame == nil then
        owners[host] = false
        return nil
    end
    call(frame, "SetSize", 1, 1)
    call(frame, "SetPoint", "TOPLEFT", host, "TOPLEFT", 0, 0)
    owners[host] = frame
    return frame
end

-- A row cell ─────────────────────────────────────────────────────────────────

local cells = setmetatable({}, { __mode = "k" })

local Cell = {}
Cell.__index = Cell

--- Anchor the cell on OUR frame: its RIGHT edge to `anchor`'s `relativePoint`.
function Cell:Place(anchor, point, relativePoint, x, y)
    call(self.frame, "ClearAllPoints")
    call(self.frame, "SetPoint", point or "RIGHT", anchor or self.host,
        relativePoint or "RIGHT", tonumber(x) or 0, tonumber(y) or 0)
end

--- The width the current figure needs, 0 with none.
function Cell:NeededWidth()
    if not self.shown then return 0 end
    return stringWidth(self.text)
end

--- Show `model` (a `paint:Cell` answer) or clear the cell for nil. With `room`, a figure
--- that does not fit is not shown rather than drawn over the game's words. Answers
--- whether the cell is showing.
function Cell:SetFigure(model, room)
    if type(model) ~= "table" or type(model.text) ~= "string" then
        self:Clear()
        return false
    end
    call(self.text, "SetText", model.text)
    paintTone(self.text, model.tone)
    self.shown = true
    self.model = model
    local limit = tonumber(room)
    local needed = self:NeededWidth()
    if limit ~= nil and needed > limit then
        self:Clear()
        return false
    end
    -- The frame takes its figure's width, so the cell covers exactly the words it
    -- draws: a right-justified text on a 1-wide frame would hang outside it.
    call(self.frame, "SetWidth", math.max(1, math.ceil(needed)))
    call(self.frame, "Show")
    return true
end

--- Clear and hide.
function Cell:Clear()
    call(self.text, "SetText", "")
    call(self.frame, "SetWidth", 1)
    call(self.frame, "Hide")
    self.shown = false
    self.model = nil
end

--- Whether the cell is showing a figure.
function Cell:Shown() return self.shown == true end

--- A recipe row's figure cell: an addon frame parented to `host` holding one
--- right-justified FontString, built on first ask. `opts`: anchor, point, relativePoint,
--- x, y, height, font. Methods: Place, SetFigure, NeededWidth, Clear, Shown.
function BBB:CraftOverlayRowCell(host, opts)
    if type(host) ~= "table" then return nil end
    local held = cells[host]
    if held ~= nil then return held or nil end
    opts = type(opts) == "table" and opts or {}
    local frame = createFrame(host)
    local text = frame and createText(frame, opts.font or FONT.value) or nil
    if frame == nil or text == nil then
        if frame then call(frame, "Hide") end
        cells[host] = false
        return nil
    end
    call(frame, "SetSize", 1, tonumber(opts.height) or 14)
    call(text, "SetJustifyH", "RIGHT")
    call(text, "SetWordWrap", false)
    call(text, "SetPoint", "RIGHT", frame, "RIGHT", 0, 0)
    local cell = setmetatable({ frame = frame, text = text, host = host, shown = false }, Cell)
    cell:Place(opts.anchor or host, opts.point or "RIGHT", opts.relativePoint or "RIGHT",
        opts.x or -4, opts.y or 0)
    cell:Clear()
    cells[host] = cell
    return cell
end

-- ── A row figure, on the row's own hover ────────────────────────────────────
-- A figure with no room beside a long name (a translated client's, mostly) is not drawn
-- over the game's words; the row's hover says it instead. With the block switched off,
-- the hover of a row whose figure is drawn says it too, since nothing else names its
-- source and age. Each adapter hooks its own rows once and hands their hover here; the
-- figure is kept in a weak table and the switches are read at hover time.

local hoverFigures = setmetatable({}, { __mode = "k" })

local function gameTooltip()
    local tip = rawget(_G, "GameTooltip")
    return type(tip) == "table" and tip or nil
end

--- A game row's hover began: add its figure, where the row had no room for it or the
--- block is switched off, and under it the source and age behind it. A figure with no
--- source words is not shown: off the row cell, every figure names them. Nothing while
--- the rows are switched off.
function BBB:CraftOverlayRowEnter(frame)
    local held = type(frame) == "table" and hoverFigures[frame] or nil
    local tip = gameTooltip()
    if held == nil or tip == nil then return end
    held.said = false
    local model = held.model
    if type(model.source) ~= "string" or model.source == "" then return end
    local rows, detail = overlayParts(self)
    if not rows or (held.drawn and detail) then return end
    held.said = true
    local okOwned, owned = call(tip, "IsOwned", frame)
    if not (okOwned and owned) then call(tip, "SetOwner", frame, "ANCHOR_RIGHT") end
    -- The item tooltip's own register: the branded label in the game's gold, the figure
    -- in its hue, the source and age in the source line's ink.
    local rr, rg, rb = toneRGB(model.tone)
    local sr, sg, sb = toneRGB("source")
    call(tip, "AddDoubleLine", label("CRAFT_OVERLAY_TITLE", "BootyBayBroker"), model.text,
        TONES.brand[1], TONES.brand[2], TONES.brand[3], rr, rg, rb)
    call(tip, "AddLine", model.source, sr, sg, sb, true)
    call(tip, "Show")
end

--- A game row's hover ended: take down a tooltip the figure opened.
function BBB:CraftOverlayRowLeave(frame)
    local held = type(frame) == "table" and hoverFigures[frame] or nil
    if held == nil or not held.said then return end
    held.said = false
    local tip = gameTooltip()
    local okOwned, owned = call(tip, "IsOwned", frame)
    if okOwned and owned then call(tip, "Hide") end
end

--- Say `model` (a `paint:Cell` answer) on the game row `frame`'s own hover
--- (`CraftOverlayRowEnter`), or nothing for nil. `drawn` is true where the row's cell
--- shows the figure: its hover then says it only while the block is switched off.
function BBB:CraftOverlayRowHover(frame, model, drawn)
    if type(frame) ~= "table" then return false end
    hoverFigures[frame] = type(model) == "table" and { model = model, drawn = drawn == true }
        or nil
    return true
end

-- The detail block ───────────────────────────────────────────────────────────

local BLOCK = {
    WIDTH = 280, TITLE = 16, LINE = 14, SOURCE = 12, INDENT = 10, GAP = 6, SLOTS = 10,
}

local blocks = setmetatable({}, { __mode = "k" })

local Block = {}
Block.__index = Block

function Block:Place(anchor, point, relativePoint, x, y)
    call(self.frame, "ClearAllPoints")
    call(self.frame, "SetPoint", point or "TOPLEFT", anchor or self.host,
        relativePoint or "BOTTOMLEFT", tonumber(x) or 0, tonumber(y) or 0)
end

local function textHeight(text, fallback)
    local ok, height = call(text, "GetStringHeight")
    height = ok and tonumber(height) or nil
    if height == nil or height ~= height or height <= 0 then return fallback end
    return math.ceil(height)
end

-- One slot of the block's pool: the four regions a line can use, built on first use.
function Block:Slot(index)
    local slot = self.slots[index]
    if slot then return slot end
    if index > BLOCK.SLOTS then return nil end
    slot = {
        label = createText(self.frame, self.fonts.label),
        value = createText(self.frame, self.fonts.value),
        source = createText(self.frame, self.fonts.source),
        note = createText(self.frame, self.fonts.value),
    }
    if not (slot.label and slot.value and slot.source and slot.note) then return nil end
    call(slot.label, "SetJustifyH", "LEFT")
    call(slot.label, "SetWordWrap", false)
    call(slot.value, "SetJustifyH", "RIGHT")
    call(slot.value, "SetWordWrap", false)
    call(slot.source, "SetJustifyH", "LEFT")
    -- Wrapped: the scan-fresh wording at a two-digit age outruns both blocks' widths in
    -- some languages, and a cut line lost its "ago" or the whole age.
    call(slot.source, "SetWordWrap", true)
    call(slot.note, "SetJustifyH", "LEFT")
    call(slot.note, "SetWordWrap", true)
    self.slots[index] = slot
    return slot
end

local function hideSlot(slot)
    for _, key in ipairs({ "label", "value", "source", "note" }) do
        call(slot[key], "SetText", "")
        call(slot[key], "Hide")
    end
end

local function put(text, frame, x, y, width)
    call(text, "ClearAllPoints")
    call(text, "SetPoint", "TOPLEFT", frame, "TOPLEFT", x, y)
    if width then call(text, "SetWidth", width) end
    call(text, "Show")
end

-- Lay one figure line at `y` (negative, from the top): label left, money right, the source
-- under the label unless `bare`. `row` is the headline form, laid beside the title; with
-- `row.aged`, the label carries the source line's own words where both fit, and no source
-- line follows. Answers the height it took, and whether the source rode in the label.
local function layFigure(block, slot, line, y, bare, row)
    local width = block.width
    local left = row and row.left or 0
    local drop = row and row.drop or 0
    call(slot.value, "SetText", line.money or "")
    paintTone(slot.value, line.tone)
    call(slot.value, "ClearAllPoints")
    call(slot.value, "SetPoint", "TOPRIGHT", block.frame, "TOPRIGHT", 0, y - drop)
    call(slot.value, "Show")
    local valueWidth = stringWidth(slot.value)
    -- The label gets what the money leaves, and truncates rather than running under
    -- it: a translated label is the long one.
    local labelWidth = width - left - valueWidth - BLOCK.GAP
    if labelWidth < 1 then labelWidth = 1 end
    local aged = false
    -- The whole source words ("oldest price: …"), not the bare age: the fold says what
    -- the line it replaces says.
    if row and row.aged and type(line.source) == "string" and line.source ~= "" then
        call(slot.label, "SetText", BBB.FormatLabel("CRAFT_OVERLAY_HEADLINE_AGED", "%s · %s",
            line.label or "", line.source))
        aged = stringWidth(slot.label) <= labelWidth
    end
    if aged then
        bare = true
    else
        call(slot.label, "SetText", line.label or "")
    end
    -- On the title's row the brand holds the label column, and the verdict's label stands
    -- with its figure rather than trailing the brand's name.
    call(slot.label, "SetJustifyH", row and "RIGHT" or "LEFT")
    put(slot.label, block.frame, left, y - drop, labelWidth)
    local lineHeight = row and row.height or BLOCK.LINE
    local height = lineHeight
    if not bare and type(line.source) == "string" and line.source ~= "" then
        call(slot.source, "SetText", line.source)
        paintTone(slot.source, "source")
        put(slot.source, block.frame, BLOCK.INDENT, y - lineHeight, width - BLOCK.INDENT)
        -- As tall as it folds to, and never under the one line it always had.
        local sourceHeight = textHeight(slot.source, BLOCK.SOURCE)
        if sourceHeight < BLOCK.SOURCE then sourceHeight = BLOCK.SOURCE end
        height = height + sourceHeight
    else
        call(slot.source, "SetText", "")
        call(slot.source, "Hide")
    end
    call(slot.note, "Hide")
    return height, aged
end

local function layNote(block, slot, line, y)
    call(slot.note, "SetText", line.text or "")
    paintTone(slot.note, line.tone)
    put(slot.note, block.frame, 0, y, block.width)
    for _, key in ipairs({ "label", "value", "source" }) do call(slot[key], "Hide") end
    return textHeight(slot.note, BLOCK.LINE)
end

--- Show `detail` (a `paint:Detail` answer), or hide for nil; answers the height taken.
--- The verdict sits on the title's own row. One source line per run of one age: a figure
--- whose age (and price stamp, where both have one) matches the last laid source line lays
--- none, so every figure's age is named and none is read as another figure's. There is no
--- shorter form: a block with no room moves (the adapter's placement) rather than drop a
--- figure's source and age, which only the recipe rows may leave to the block.
function Block:SetDetail(detail)
    if type(detail) ~= "table" or type(detail.lines) ~= "table" or #detail.lines == 0 then
        self:Clear()
        return 0
    end
    -- The source and age of the source line last laid, and its stamp (see above).
    local lastAge, lastStamp = nil, nil
    local first = detail.lines[1]
    local headline = type(first) == "table"
        and (first.kind == "profit" or first.kind == "loss") and first.copper ~= nil
    call(self.title, "SetText", detail.title or "")
    paintTone(self.title, "muted")
    -- On the verdict's row the name shares the verdict's line.
    put(self.title, self.frame, 0, headline and -(BLOCK.TITLE - BLOCK.LINE) or 0, self.width)
    local y = -BLOCK.TITLE
    local used = 0
    for index, line in ipairs(detail.lines) do
        local slot = self:Slot(index)
        if slot == nil then break end
        used = index
        local height
        local hasSource = type(line.source) == "string" and line.source ~= ""
        local age = hasSource and (line.age or line.source) or nil
        local stamp = hasSource and tonumber(line.stamp) or nil
        local repeated = hasSource and age == lastAge
            and (stamp == nil or lastStamp == nil or stamp == lastStamp)
        if line.kind == "note" then
            height = layNote(self, slot, line, y)
        elseif index == 1 and headline then
            y = 0
            -- `ageInHeadline` (the legacy pane, whose fold can cut the line under the
            -- verdict): the verdict names its age on its own row where both fit.
            height = layFigure(self, slot, line, y, false, {
                left = math.ceil(stringWidth(self.title)) + BLOCK.GAP,
                drop = BLOCK.TITLE - BLOCK.LINE, height = BLOCK.TITLE,
                aged = self.ageInHeadline == true })
        else
            height = layFigure(self, slot, line, y, repeated)
        end
        if hasSource then lastAge, lastStamp = age, stamp end
        y = y - height
    end
    for index = used + 1, #self.slots do hideSlot(self.slots[index]) end
    self.height = -y
    self.detail = detail
    call(self.frame, "SetHeight", self.height)
    call(self.frame, "Show")
    return self.height
end

--- Clear and hide.
function Block:Clear()
    call(self.title, "SetText", "")
    for _, slot in ipairs(self.slots) do hideSlot(slot) end
    call(self.frame, "Hide")
    self.height = 0
    self.detail = nil
end

--- The height the block takes now, 0 hidden.
function Block:Height() return self.height or 0 end

--- The selected recipe's block: an addon frame parented to `host` with a title and a
--- pool of figure lines, one per host. `opts`: width, anchor, point, relativePoint, x, y,
--- fonts, ageInHeadline. Methods: Place, SetDetail, Height, Clear.
function BBB:CraftOverlayDetailBlock(host, opts)
    if type(host) ~= "table" then return nil end
    local held = blocks[host]
    if held ~= nil then return held or nil end
    opts = type(opts) == "table" and opts or {}
    local fonts = {}
    local given = type(opts.fonts) == "table" and opts.fonts or {}
    for key, template in pairs(FONT) do fonts[key] = given[key] or template end
    local frame = createFrame(host)
    local title = frame and createText(frame, fonts.title) or nil
    if frame == nil or title == nil then
        if frame then call(frame, "Hide") end
        blocks[host] = false
        return nil
    end
    local width = tonumber(opts.width) or BLOCK.WIDTH
    call(frame, "SetSize", width, BLOCK.TITLE)
    call(title, "SetJustifyH", "LEFT")
    call(title, "SetWordWrap", false)
    local block = setmetatable({ frame = frame, title = title, host = host, width = width,
        fonts = fonts, slots = {}, height = 0, ageInHeadline = opts.ageInHeadline == true },
        Block)
    block:Place(opts.anchor or host, opts.point or "TOPLEFT",
        opts.relativePoint or "BOTTOMLEFT", opts.x or 0, opts.y or 0)
    block:Clear()
    blocks[host] = block
    return block
end

-- ── The registry and the load watcher ──────────────────────────────────────
-- Blizzard's profession UIs are load-on-demand addons. The core offers each adapter the
-- addons it names: at `BBB:InitCraftOverlay()` those already loaded, then on each one's
-- ADDON_LOADED (on a private frame; it fires before the window first draws) until the
-- adapter answers true.

local adapters, order, installed = {}, {}, {}
local watcher = nil
local initialized = false

local function onWatcherEvent(_, event, name)
    if event ~= "ADDON_LOADED" or type(name) ~= "string" then return end
    BBB:CraftOverlaySweep(name)
end

-- The private frame that hears ADDON_LOADED, built once: at the core's init where an
-- adapter had registered, or at the first registration after it.
local function ensureWatcher()
    if watcher ~= nil then return watcher ~= false end
    watcher = false
    local frame = createFrame(nil)
    if frame == nil then return false end
    call(frame, "SetScript", "OnEvent", onWatcherEvent)
    call(frame, "RegisterEvent", "ADDON_LOADED")
    watcher = frame
    return true
end

-- Whether the game has loaded the addon `name` (Blizzard's own included), asked the
-- way each client spells it.
local function addonLoaded(name)
    if type(name) ~= "string" or name == "" then return false end
    local ns = rawget(_G, "C_AddOns")
    local fn = type(ns) == "table" and ns.IsAddOnLoaded or nil
    if not callable(fn) then fn = rawget(_G, "IsAddOnLoaded") end
    if not callable(fn) then return false end
    local ok, loaded = pcall(fn, name)
    return ok and (loaded == true or loaded == 1)
end

-- adapter id -> { [addon name] = true } for the capture-only installs the release
-- lever leaves in (the `capture` hooks), apart from the full installs above.
local captured = {}

-- What the core offers an adapter right now: the full `install` with the lever on,
-- only its `capture` with the lever off (nothing for an adapter that has none).
local function offerKind(adapter)
    if not overlayOff() then return "install", installed end
    if callable(adapter.capture) then return "capture", captured end
    return nil
end

local function offer(adapter, name)
    local kind, ledger = offerKind(adapter)
    if kind == nil then return false end
    local done = ledger[adapter.id]
    if done[name] then return true end
    local ok, answer = pcall(adapter[kind], adapter, name)
    if ok and answer == true then done[name] = true end
    return done[name] == true
end

local function sweepAdapter(adapter, only)
    local kind, ledger = offerKind(adapter)
    if kind == nil then return end
    for _, name in ipairs(adapter.addons) do
        if (only == nil or only == name) and not ledger[adapter.id][name]
            and addonLoaded(name) then
            offer(adapter, name)
        end
    end
end

-- Whether any registered adapter would be offered anything right now.
local function anyOffer()
    for _, id in ipairs(order) do
        if offerKind(adapters[id]) ~= nil then return true end
    end
    return false
end

--- Offer every registered adapter each watched addon the game has loaded (or only
--- `name`). Idempotent: an installed pair is never offered again.
function BBB:CraftOverlaySweep(name)
    for _, id in ipairs(order) do sweepAdapter(adapters[id], name) end
end

--- Register a window adapter: `{ id, addons, install, capture?, repaint? }` (see the
--- header; `repaint` paints its windows on screen now, `CraftOverlayRepaint`). A second
--- registration under the same id replaces the first and keeps what it installed.
function BBB:CraftOverlayRegister(adapter)
    if type(adapter) ~= "table" then return false, "not_a_table" end
    if type(adapter.id) ~= "string" or adapter.id == "" then return false, "no_id" end
    if not callable(adapter.install) then return false, "no_install" end
    if adapter.capture ~= nil and not callable(adapter.capture) then
        return false, "bad_capture"
    end
    if adapter.repaint ~= nil and not callable(adapter.repaint) then
        return false, "bad_repaint"
    end
    if type(adapter.addons) ~= "table" or #adapter.addons == 0 then
        return false, "no_addons"
    end
    for _, name in ipairs(adapter.addons) do
        if type(name) ~= "string" or name == "" then return false, "bad_addon" end
    end
    if adapters[adapter.id] == nil then order[#order + 1] = adapter.id end
    adapters[adapter.id] = adapter
    installed[adapter.id] = installed[adapter.id] or {}
    captured[adapter.id] = captured[adapter.id] or {}
    if initialized and offerKind(adapter) ~= nil then
        ensureWatcher()
        sweepAdapter(adapter)
    end
    return true
end

-- The ids registered, in registration order (`BBB._introspect`).
BBB._seams.CraftOverlayAdapters = function()
    local out = {}
    for index, id in ipairs(order) do out[index] = id end
    return out
end

--- Repaint every profession window on screen now, through each adapter that installed
--- its painting (Preferences.lua, after a switch over the overlay changed). Safe with no
--- window open and in combat: a paint touches only the addon's own frames.
function BBB:CraftOverlayRepaint()
    for _, id in ipairs(order) do
        local adapter = adapters[id]
        if callable(adapter.repaint) and next(installed[id]) ~= nil then
            pcall(adapter.repaint, adapter)
        end
    end
end

--- Core.lua's OnInitialize wiring: the load watcher (built only when an adapter has
--- something to be offered) and a sweep over what is loaded. Idempotent; answers whether
--- the watcher is listening.
function BBB:InitCraftOverlay()
    initialized = true
    if not anyOffer() then return false end
    local listening = ensureWatcher()
    self:CraftOverlaySweep()
    return listening
end

-- ── The WoW Forever capture nudge ───────────────────────────────────────────
-- Forever's Professions key opens an overview that fires no TRADE_SKILL_* event, so the
-- crafting menu's recipe walk never starts; the modern adapter calls this whenever the
-- recipe list is on screen. It walks only an unread (or still empty) line, never another
-- player's window, at most once a second while nothing changed.

local NUDGE_SECONDS = 1
local nudged = { line = nil, at = nil }

local function frameTime()
    local fn = rawget(_G, "GetTime")
    if not callable(fn) then return nil end
    local ok, at = pcall(fn)
    if ok and type(at) == "number" and at == at then return at end
    return nil
end

--- Start the crafting menu's walk of the open profession window where none has run
--- for its line. Answers true when it asked for one.
function BBB:CraftKnownNudge()
    if not callable(self.CraftKnownCapture) or not callable(self.CraftLiveLine) then
        return false
    end
    -- Another player's book is never walked; the refusal is recorded once per predicate
    -- and line (the list asks on every scroll pass), since a misfiring predicate here
    -- leaves the Crafting menu empty.
    if callable(self.CraftForeignRead) then
        local ok, read = pcall(self.CraftForeignRead, self)
        if ok and type(read) == "string" then
            if callable(self.CraftNoteCaptureRefused) then
                local prior = callable(self.CraftCaptureRefusal) and self:CraftCaptureRefusal()
                    or nil
                local line = nil
                if callable(self.CraftOpenLine) then
                    local okLine, name = pcall(self.CraftOpenLine, self)
                    if okLine then line = name end
                end
                if not (type(prior) == "table" and prior.read == read and prior.line == line) then
                    pcall(self.CraftNoteCaptureRefused, self, read, "overlay")
                end
            end
            return false
        end
    elseif callable(self.CraftForeignWindow) then
        local ok, foreign = pcall(self.CraftForeignWindow, self)
        if ok and foreign == true then return false end
    end
    local open
    if callable(self.CraftOpenLine) then
        local ok, name = pcall(self.CraftOpenLine, self)
        if ok and type(name) == "string" and name ~= "" then open = name end
    end
    local okLine, liveLine = pcall(self.CraftLiveLine, self)
    local okRows, rows = false, nil
    if callable(self.CraftLiveRows) then okRows, rows = pcall(self.CraftLiveRows, self) end
    local walked = okRows and type(rows) == "table" and #rows > 0
    if walked and (open == nil or (okLine and liveLine == open)) then return false end
    local at = frameTime()
    if at ~= nil and nudged.at ~= nil and nudged.line == open
        and at - nudged.at < NUDGE_SECONDS and at >= nudged.at then
        return false
    end
    nudged.line, nudged.at = open, at
    local ok, answered = pcall(self.CraftKnownCapture, self, "TRADE_SKILL_LIST_UPDATE")
    -- The consented professions lane misses the same window event
    -- (`CaptureProfessionsNudged` asks its own consent); only where the menu's walk ran.
    if ok and answered == true and callable(self.CaptureProfessionsNudged) then
        pcall(self.CaptureProfessionsNudged, self)
    end
    return ok and answered == true
end
