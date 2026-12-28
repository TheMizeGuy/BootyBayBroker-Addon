-- CraftOverlay.lua: cost, sell value and profit inside the game's profession windows; what the
-- adapters CraftOverlayClassic.lua and CraftOverlayModern.lua share. The Create button must run
-- from untainted code, so our frames are only parented to Blizzard's and nothing is stored on one.

local _, BBB = ...

local label = BBB.LocaleLabel

BBB.UI = BBB.UI or {}
local UI = BBB.UI

-- A release switch, not a player's setting. When it is off nothing is painted, but the adapters'
-- `capture` hooks stay: on WoW Forever they fill the crafting menu's recipe index.
BBB.CRAFT_OVERLAY_ENABLED = true

-- ── Small guards ────────────────────────────────────────────────────────────

local function callable(value) return type(value) == "function" end

local function call(object, method, ...)
    if type(object) ~= "table" then return false end
    local fn = object[method]
    if not callable(fn) then return false end
    return pcall(fn, object, ...)
end

local function overlayOff()
    return BBB.CRAFT_OVERLAY_ENABLED == false
end

-- The player's switches: each row's figure, the selected recipe's block and the best recipes. Must
-- read them as Preferences.lua does: `best` is on unless it holds false. Settings that cannot be
-- read hide all three.
local function readParts(addon)
    local section = addon:ProfileTable("craftOverlay")
    if type(section) ~= "table" then return false, false, false end
    return section.rows and true or false, section.detail and true or false,
        section.best ~= false
end

local function overlayParts(addon)
    if not callable(addon.ProfileTable) then return false, false, false end
    local ok, rows, detail, best = pcall(readParts, addon)
    if not ok then return false, false, false end
    return rows, detail, best
end

-- Market value unless the player chose "buyout". Settings that cannot be read, and the Classic
-- editions, keep "buyout".
local function readBasis(addon)
    local section = addon:ProfileTable("craftOverlay")
    if type(section) ~= "table" then return nil, false end
    return section.basis, true
end

local function overlayBasis(addon)
    if BBB.FIRST_OPEN ~= true or not callable(addon.ProfileTable) then return "buyout" end
    local ok, basis, readable = pcall(readBasis, addon)
    if not ok or not readable or basis == "buyout" then return "buyout" end
    return "market"
end

--- What the profession window's figures are priced by: "buyout" or "market".
function BBB:CraftOverlayBasis()
    return overlayBasis(self)
end

-- A current client answers `GetStringWidth` with the width the text was cut to, so the kit's reader
-- goes first.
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

-- Never named: a named frame becomes a global.
local function createFrame(parent)
    local create = rawget(_G, "CreateFrame")
    if not callable(create) then return nil end
    local ok, frame = pcall(create, "Frame", nil, parent)
    if not ok or type(frame) ~= "table" then return nil end
    return frame
end

-- The game's own small fonts, so the figures read as part of its window.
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
    -- The game's `NORMAL_FONT_COLOR`.
    brand = { 1.0, 0.82, 0 },
}

-- These follow the palette, and with it the colour vision setting; the literals above serve where
-- it is not loaded. The source line avoids the game's disabled grey, which is too faint to read.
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
local MAX_COPPER = 10 ^ 12

-- The largest coin alone, cut toward zero ("12g" for 12g 54s 35c), so a row never shows more than
-- the exact amount in the block.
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

function BBB:CraftOverlayMoney(copper) return compactMoney(copper) end

local function fullMoney(copper)
    if not callable(BBB.FormatMoneyIcons) then return nil end
    local ok, text = pcall(BBB.FormatMoneyIcons, BBB, copper)
    if ok and type(text) == "string" then return text end
    return nil
end

--- Why no figure shows, in words.
function BBB:CraftOverlayNoFiguresText()
    local cause = nil
    if callable(self.CraftNoFiguresLapsedCause) then
        local ok, word = pcall(self.CraftNoFiguresLapsedCause, self)
        if ok then cause = word end
    end
    if cause == "lapsed" or cause == "lapsed_shut" then
        return label("CRAFT_OVERLAY_NO_PRICES_LAPSED", "Your prices have expired.")
    elseif cause == "lapsed_scan" then
        return label("CRAFT_NO_PRICES_LAPSED_SCAN",
            "Your prices have expired. Scan the auction house again to refresh them.")
    end
    if cause == "off" then
        return label("CRAFT_OVERLAY_NO_PRICES_OFF", "Prices are switched off in the addon.")
    elseif cause == "identity" and callable(self.IdentityNoFiguresText) then
        return self:IdentityNoFiguresText()
    elseif cause == "no_pool" then
        return label("CRAFT_OVERLAY_NO_PRICES_NO_POOL", "This realm has no market prices.")
    elseif cause == "no_scan" or cause == "delivered" or cause == "shut" then
        return label("CRAFT_OVERLAY_NO_PRICES_NO_SCAN", "No market prices yet.")
    end
    return label("CRAFT_NO_PRICES",
        "No market prices here yet. Scan the auction house to see costs and profit.")
end

-- "loading…" while the client has no name yet.
local function itemName(itemId)
    if callable(BBB.CraftReagentName) then
        local ok, name = pcall(BBB.CraftReagentName, BBB, { itemId = itemId })
        if ok and type(name) == "string" and name ~= "" then return name end
    end
    return tostring(itemId)
end

local function figureWords(fn, value, ...)
    if not callable(fn) then return nil end
    local ok, text = pcall(fn, BBB, value, ...)
    if ok and type(text) == "string" and text ~= "" then return text end
    return nil
end

-- Retail and WoW Forever write an age bare and in whole minutes ("16 m ago"); the Classic editions
-- keep its verb and its seconds.
local function bareAges() return BBB.FIRST_OPEN == true end

-- The line's words, the source and age alone, and when the price was seen. By the last two
-- `Block:SetDetail` tells whether two lines name the same price.
local function oldestWords(sums, still)
    if not callable(BBB.CraftOldestText) then return nil, nil, nil end
    local bare = bareAges()
    local ok, text, age, stamp = pcall(BBB.CraftOldestText, BBB, sums, still or bare, bare)
    if ok and type(text) == "string" and text ~= "" then
        return text, type(age) == "string" and age or text, tonumber(stamp)
    end
    return nil, nil, nil
end

local function figureStamp(figure)
    if not callable(BBB.CraftFigureStamp) then return nil end
    local ok, stamp = pcall(BBB.CraftFigureStamp, BBB, figure)
    return ok and tonumber(stamp) or nil
end

-- ── A paint ───────────────────────────────────────────────────────────────────
--
-- A paint's figures stand or fall together: read every row's `Math` first and the texts after, so a
-- source that closes in between leaves no figure. In another player's book only the cost of the
-- recipe on show is drawn, on Retail and WoW Forever (`paint.book`).

local Paint = {}
Paint.__index = Paint

-- WoW Forever's continuous ages count seconds, so they need a repaint every second.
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
    return ticks(BBB.CraftSaleFigure(result))
end

-- A figure's hover words where the product counts at what a vendor pays or its materials bring: said first.
local function outletWords(result, source)
    local way = type(result) == "table" and BBB.CraftSaleWord(result) or nil
    if way == nil then return source end
    if type(source) ~= "string" or source == "" then return way end
    return BBB.FormatLabel("CRAFT_FIGURE_BASIS_AGED", "%s · %s", way, source)
end

-- Runeforging opens in the same modern window, with no materials or product to price.
local function runeforging()
    local api = rawget(_G, "C_TradeSkillUI")
    local fn = type(api) == "table" and rawget(api, "IsRuneforging") or nil
    if not callable(fn) then return false end
    local ok, answer = pcall(fn)
    return ok and (answer == true or answer == 1)
end

-- A player's or a guild member's book, not one of the game's own crafters.
local function crafterBook()
    if not callable(BBB.CraftForeignRead) then return false end
    local ok, read = pcall(BBB.CraftForeignRead, BBB)
    return ok and type(read) == "string" and not read:find("IsNPCCrafting", 1, true)
end

--- Reads the switches, the basis and whose window this is once, for the whole paint.
function BBB:CraftOverlayPaint()
    local paint = setmetatable({ foreign = false, ticking = false, drew = false,
        off = overlayOff(), basis = overlayBasis(self) }, Paint)
    paint.rows, paint.detail, paint.best = overlayParts(self)
    paint.best = paint.best and paint.detail and BBB.FIRST_OPEN == true
    if callable(self.CraftQuoteMemo) then
        local ok, memo = pcall(self.CraftQuoteMemo, self, paint.basis, nil, true)
        if ok and type(memo) == "table" then paint.memo = memo end
    end
    if callable(self.CraftForeignWindow) then
        local ok, foreign = pcall(self.CraftForeignWindow, self)
        paint.foreign = ok and foreign == true
    end
    if paint.foreign then
        paint.rows, paint.best = false, false
        paint.book = BBB.FIRST_OPEN == true and crafterBook()
        -- What this character could make for less is not the crafter's cost.
        if paint.book and paint.memo ~= nil then paint.memo.make = false end
    elseif runeforging() then
        paint.foreign = true
    end
    return paint
end

--- An adapter asks before it works out figures for a part that is switched off.
function Paint:ShowsRows() return self.rows == true end

function Paint:ShowsDetail() return self.detail == true end

function Paint:ShowsBest() return self.best == true end

function Paint:Basis() return self.basis end

local function shut(paint) return paint.off or (paint.foreign and not paint.book) end

--- One craft's money, or nil where the recipe shows none.
function Paint:Math(record)
    if shut(self) or self.memo == nil then return nil end
    if not (self.rows or self.detail) then return nil end
    if type(record) ~= "table" or not callable(BBB.CraftMathForRecord) then return nil end
    -- What a crafter's book lists, its crafter can make.
    if self.book then record.learned = true end
    if not self.book and record.qualityRecipe and record.learned and callable(BBB.CraftQualityRead) then
        local plan = BBB:CraftQualityRead(record.key, self.memo, nil, record.form, record.recipeLevel)
        if plan then
            record.reagents, record.optionalSlot, record.allocation = plan.reagents, false, plan
            record.outputItemId, record.outputQty, record.readable = plan.output, plan.makes, true
        else
            -- An incomplete transaction cannot quote a different set of materials as the current craft.
            record.outputItemId, record.readable = nil, false
        end
    end
    local ok, result = pcall(BBB.CraftMathForRecord, BBB, record, self.memo)
    if not ok or type(result) ~= "table" then return nil end
    if not self.ticking and mathTicks(result) then self.ticking = true end
    return result
end

--- False once a source that answered has closed: its figures must not show.
function Paint:Usable()
    if shut(self) or self.memo == nil then return false end
    if not callable(BBB.CraftQuotesUsable) then return false end
    local ok, usable = pcall(BBB.CraftQuotesUsable, BBB, self.memo)
    return ok and usable == true
end

function Paint:Ticks() return self.ticking == true end

function Paint:Drew() return self.drew == true end

--- A recipe with nothing to sell shows its cost; one with an unknown profit shows nothing, since a
--- cost there would read as profit. The cell draws no source or age: the block names them, or the
--- row's hover while the block is off, so a figure without source words is then not handed out.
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
    -- The row's hover is filled once and never ticks, so its age must not either.
    local source
    if tone == "cost" then
        source = oldestWords({ parts = result.parts }, true)
    else
        source = oldestWords(result, true)
        if not self.detail and (type(source) ~= "string" or source == "") then return nil end
        source = outletWords(result, source)
    end
    if not self.detail and (type(source) ~= "string" or source == "") then return nil end
    self.drew = true
    return { text = text, tone = tone, copper = copper, source = source }
end

--- A recipe row's whole model: its figure (`Cell`), before it the chance of a skill point
--- (`chance`, a `Teach:Chance` answer or nil), and for the row's hover, unless the craft earns, what
--- a point costs (`point`, `pointLess` what was taken off it for the product, "vendor" or "disenchant")
--- with the oldest price it is worked from (`pointSource`): the materials', and the dust's where that was
--- taken off. A row with no figure says its chance alone.
function Paint:Row(result, chance)
    local model = self:Cell(result)
    if not self.rows or type(chance) ~= "table" then return model end
    model = model or {}
    model.chance = chance
    if model.tone ~= "profit" and type(result) == "table" and self:Usable()
        and callable(BBB.CraftOverlayPointCost) then
        local ok, point, less = pcall(BBB.CraftOverlayPointCost, BBB, result, chance.p)
        local source = oldestWords({ parts = result.parts or {}, sale = ok and less or nil,
            dustFigure = result.dustFigure }, true)
        if ok and type(point) == "number" and type(source) == "string" and source ~= "" then
            model.point, model.pointLess, model.pointSource = point, less, source
            self.drew = true
        end
    end
    return model
end

--- Only a craft that earns, and only with source words: nothing else would name the price's age.
--- `go` is absent where the player hid the Crafting page.
function Paint:BestLine(record, result)
    if not self.best or type(record) ~= "table" or type(result) ~= "table" then return nil end
    if type(result.profit) ~= "number" or result.profit <= 0 or not self:Usable() then
        return nil
    end
    -- Never a product nobody or next to nobody lists now, nor a craft cooling: the Recipes tab's own rule.
    if callable(BBB.CraftMayLead) and not BBB:CraftMayLead(record.key, result) then return nil end
    local money = fullMoney(result.profit)
    local source = oldestWords(result, true)
    if money == nil or type(source) ~= "string" or source == "" then return nil end
    source = outletWords(result, source)
    local name = record.name
    if type(name) ~= "string" or name == "" then
        name = record.outputItemId ~= nil and itemName(record.outputItemId)
            or tostring(record.recipeID)
    end
    self.drew = true
    local reached = callable(UI.SectionReachable) and UI.SectionReachable("crafting") == true
    return { recipeID = record.recipeID, name = name, copper = result.profit, money = money,
        source = source, go = reached and "recipe" or nil, key = record.recipeID }
end

-- `age` is the source and age without "oldest price:" before them; the block lays one source line
-- per distinct age.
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

-- On Retail the cost takes the cheapest priced quality of each material, which the form's own
-- choice need not match, so the block says so.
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

-- The shopping pane's words for the same two figures.
local function basisWord(basis)
    if basis == "market" then return label("SHOP_MARKET_VALUE", "Market value") end
    return label("SHOP_LOWEST_BUYOUT", "Min buyout")
end

-- True where the item had no price by the chosen basis, or a newer scan of the player's gave the
-- other one. A vendor's price and a made one never count.
local function otherBasis(paint, figure)
    return BBB.FIRST_OPEN == true and type(figure) == "table" and figure.basis ~= "vendor"
        and figure.basis ~= "made" and figure.basis ~= paint.basis
end

-- The basis comes first where it is not the chosen one.
local function sourceWords(paint, figure)
    local bare = bareAges()
    local words = figureWords(BBB.CraftFigureText, figure, bare, bare)
    if not otherBasis(paint, figure) then return words end
    local word = basisWord(figure.basis)
    if words == nil then return word end
    return BBB.FormatLabel("CRAFT_FIGURE_BASIS_AGED", "%s · %s", word, words)
end

-- On Retail these slots are priced at their cheapest quality, which the game's own row need not
-- show.
local function tieredItems(record)
    local out = {}
    for _, entry in ipairs(type(record.reagents) == "table" and record.reagents or {}) do
        if type(entry) == "table" and type(entry.alternatives) == "table"
            and #entry.alternatives > 0 and entry.itemId ~= nil then
            out[entry.itemId] = true
        end
    end
    return out
end

-- The materials, in the cost's order. `money` is for all that one craft takes and `each` for one of
-- them; for a single one, `each` only says what priced it. `aged` tells whether the figure can name
-- its own source and age, `tiered` marks a slot priced at its cheapest quality.
local function partModels(paint, record, result)
    local out = {}
    local tiered = tieredItems(record)
    for index, part in ipairs(type(result.parts) == "table" and result.parts or {}) do
        local qty = tonumber(part.qty) or 1
        local figure = type(part.figure) == "table" and part.figure or nil
        local id = figure and part.pricedId or part.itemId
        local model = { itemId = part.itemId, pricedId = id, qty = qty, name = itemName(id),
            tiered = tiered[part.itemId] == true }
        local unit = figure and fullMoney(figure.copper) or nil
        local total = figure and fullMoney(figure.copper * qty) or nil
        if unit == nil or total == nil then
            model.missing = true
            model.money = label("TOOLTIP_VARIANT_UNPRICED", "no price")
            model.label = qty > 1
                and BBB.FormatLabel("CRAFT_OVERLAY_PART_UNPRICED", "%d × %s", qty, model.name)
                or model.name
        else
            model.copper, model.money = figure.copper * qty, total
            model.source, model.stamp = sourceWords(paint, figure), figureStamp(figure)
            model.aged = figureWords(BBB.CraftFigureText, figure) ~= nil
            local by = nil
            if figure.basis == "vendor" then
                by = label("CRAFT_FIGURE_VENDOR", "vendor")
            elseif otherBasis(paint, figure) then
                by = basisWord(figure.basis)
            end
            if qty > 1 then
                model.each = by
                    and BBB.FormatLabel("CRAFT_OVERLAY_PART_EACH_BY", "%s each · %s", unit, by)
                    or BBB.FormatLabel("CRAFT_OVERLAY_PART_EACH", "%s each", unit)
                -- The name before the price of one: a line with no room is cut from its end.
                model.label = BBB.FormatLabel("CRAFT_OVERLAY_PART", "%d × %s · %s", qty,
                    model.name, model.each)
            else
                model.each, model.label = by, model.name
            end
        end
        out[index] = model
    end
    return out
end

local function basisOffered()
    if not callable(BBB.PreferenceUsable) then return false end
    local ok, usable = pcall(BBB.PreferenceUsable, BBB, "craft.market")
    return ok and usable == true
end

--- The verdict comes first: the legacy pane is only 176 tall, so it must stand above the fold. A
--- missing price is a line of its own, never a zero. Nil where the recipe shows nothing.
function Paint:Detail(record, result)
    if shut(self) or not self.detail then return nil end
    if type(record) ~= "table" or (record.learned ~= true and not self.book)
        or record.produces == "none" then
        return nil
    end
    -- A recipe with no materials and no product read no price, so "no market prices" would blame
    -- the wrong thing. It shows nothing.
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

    if type(result.profit) == "number" and not self.book then
        local loss = result.profit < 0
        local source, age, stamp = oldestWords(result)
        lines[#lines + 1] = figureLine(loss and "loss" or "profit",
            loss and label("CRAFT_FIGURE_LOSS", "Loss") or label("CRAFT_FIGURE_PROFIT", "Profit"),
            loss and -result.profit or result.profit, source, loss and "loss" or "profit", age,
            stamp)
    end

    local costLabel = label("CRAFT_FIGURE_COST", "Cost per craft")
    local costAged = false
    if type(result.cost) == "number" then
        local source, age, stamp = oldestWords({ parts = result.parts })
        costAged = type(source) == "string" and source ~= ""
        lines[#lines + 1] = figureLine("cost", costLabel, result.cost, source, nil, age, stamp)
    elseif result.missing ~= nil then
        lines[#lines + 1] = missingLine("cost", costLabel, result.missing)
    end

    if record.produces == "item" and not self.book then
        local qty = tonumber(result.outputQty) or 1
        local valueLabel = qty > 1
            and BBB.FormatLabel("CRAFT_OVERLAY_VALUE_MANY", "Sells for · %d made", qty)
            or label("CRAFT_FIGURE_VALUE", "Sells for")
        if result.sale == "vendor" then
            -- What a vendor pays has no age and no auction cut.
            lines[#lines + 1] = figureLine("value", valueLabel, result.vendor, BBB.CraftSaleWord(result))
        elseif result.sale == "disenchant" then
            -- What its materials bring, the cut taken.
            lines[#lines + 1] = figureLine("value", valueLabel, result.dust,
                outletWords(result, sourceWords(self, result.dustFigure)), nil, nil,
                figureStamp(result.dustFigure))
        elseif type(result.value) == "number" then
            lines[#lines + 1] = figureLine("value", valueLabel, result.value,
                sourceWords(self, result.valueFigure), nil, nil,
                figureStamp(result.valueFigure))
            local cutLabel = figureWords(BBB.CraftCutRateLabel, result.cutBps)
                or BBB.FormatLabel("CRAFT_FIGURE_CUT", "AH cut · %s%%",
                    ("%.4g"):format((tonumber(result.cutBps) or 0) / 100))
            lines[#lines + 1] = figureLine("cut", cutLabel, result.cut or 0, nil)
        elseif tonumber(record.outputItemId) ~= nil and record.qtyUnknown ~= true then
            -- An unknown count leaves the product unvalued on purpose, and the note below says so.
            lines[#lines + 1] = missingLine("value", valueLabel, tonumber(record.outputItemId))
        end
    end

    if record.allocation then
        lines[#lines + 1] = noteLine(BBB:CraftQualityText(record.allocation))
    end
    if costsTiers(record, result) then
        lines[#lines + 1] = noteLine(label("CRAFT_OVERLAY_CHEAPEST_TIER",
            "Cost uses the cheapest quality of each material."))
    end
    -- A book without an allocation can show only the required slots.
    if record.optionalSlot == true and type(result.cost) == "number" then
        lines[#lines + 1] = noteLine(label("CRAFT_OVERLAY_OPTIONAL_UNCOSTED",
            "Cost leaves out optional materials."))
    end
    if record.readable == false then
        lines[#lines + 1] = noteLine(label("CRAFT_OVERLAY_MATS_UNREADABLE",
            "The game did not list what this takes."))
    end
    local alone = nil
    if record.produces == "item" and record.qtyUnknown == true then
        alone = label("CRAFT_OVERLAY_QTY_UNKNOWN",
            "The game did not say how many this makes: cost only.")
    elseif record.produces == "target" then
        alone = label("CRAFT_OVERLAY_COST_ONLY", "No item to sell: cost only.")
    elseif record.produces == "unknown" then
        alone = label("CRAFT_OVERLAY_OUTPUT_UNKNOWN", "The game did not name what this makes.")
    end
    if alone ~= nil and not self.book then lines[#lines + 1] = noteLine(alone) end

    if BBB.FIRST_OPEN == true then
        detail.basis = self.basis
        detail.parts = partModels(self, record, result)
        -- An adapter may draw the materials as bare figures beside the game's own rows only where
        -- the cost line and every material can state an age.
        detail.costed = costAged
        for _, part in ipairs(detail.parts) do
            if not part.missing and not part.aged then detail.costed = false end
        end
        detail.control = not self.book and basisOffered()
        -- `below`: the lines under the verdict already name its age.
        local first, named = lines[1], costAged
        for _, line in ipairs(lines) do
            if line.kind == "value" and (line.source or "") == "" then named = false end
        end
        if first ~= nil and (first.kind == "profit" or first.kind == "loss") then first.below = named end
        if not self.book and callable(BBB.CraftOverlayShop) then
            local ok, shop = pcall(BBB.CraftOverlayShop, BBB, record)
            if ok and type(shop) == "table" then
                shop.matchesForm = record.matchesForm
                shop.token = record.allocation and record.allocation.token
                shop.recipeLevel = record.recipeLevel
                shop.set = function(count) return BBB:CraftOverlayShopSet(record, count) end
                detail.shop = shop
            end
        end
    end

    for _, line in ipairs(lines) do
        if line.copper ~= nil then
            self.drew = true
            break
        end
    end
    return detail
end

--- Lists the materials under the cost line, for a window with no room beside its own rows. Once per
--- detail.
function Paint:PartLines(detail)
    if type(detail) ~= "table" or detail.partLines or type(detail.parts) ~= "table"
        or type(detail.lines) ~= "table" then
        return detail
    end
    local at = nil
    for index, line in ipairs(detail.lines) do
        if line.kind == "cost" then at = index end
    end
    if at == nil then return detail end
    for offset, part in ipairs(detail.parts) do
        local source = part.source
        if part.copper ~= nil and not part.aged then
            -- A figure that cannot state its own age says so.
            local unknown = label("TOOLTIP_FOREVER_ITEM_AGE_UNKNOWN", "age unknown")
            source = source and (source .. BBB.JoinSeparator() .. unknown) or unknown
        end
        table.insert(detail.lines, at + offset, { kind = "part", label = part.label,
            item = part.pricedId,
            copper = part.copper, money = part.money, missing = part.missing,
            source = source, age = source, stamp = part.stamp,
            tone = part.missing and "muted" or "value", indent = true })
        -- This figure needs the keepers armed even where the block's own lines carry none.
        if part.copper ~= nil then self.drew = true end
    end
    detail.partLines = true
    return detail
end

--- Call after drawing: arms the keepers below for what this paint drew.
function Paint:Finish(owner, repaint)
    return BBB:CraftOverlayArm(owner, repaint, self:Drew(), self:Ticks())
end

-- ── Keeping figures honest while shown ────────────────────────────────────────
--
-- A figure must leave the screen when its price's time ends, and WoW Forever's ages count seconds.
-- So the shown owner frame gets a retraction (`UI.ArmPriceRetraction`) and, where an age ticks, a
-- repaint every second.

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
        -- On the owner, which is always our own frame, so the frame walk reaches it.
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

--- Answers whether anything is armed.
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

function BBB:CraftOverlayStandDown(owner)
    if type(owner) ~= "table" then return end
    if callable(UI.StandDownPriceRetraction) then pcall(UI.StandDownPriceRetraction, owner) end
    standDownTick(owner)
end

-- ── Widgets ───────────────────────────────────────────────────────────────────
--
-- Our own frames, held in weak tables by the Blizzard region they decorate, so a recycled region
-- keeps its one. A factory that cannot build answers nil for the session.

local owners = setmetatable({}, { __mode = "k" })

--- An invisible frame that carries the keepers of a surface that is not one cell or block, such as
--- a whole recipe list.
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

-- ── A row cell ────────────────────────────────────────────────────────────────

local cells = setmetatable({}, { __mode = "k" })

local Cell = {}
Cell.__index = Cell

function Cell:Place(anchor, point, relativePoint, x, y)
    call(self.frame, "ClearAllPoints")
    call(self.frame, "SetPoint", point or "RIGHT", anchor or self.host,
        relativePoint or "RIGHT", tonumber(x) or 0, tonumber(y) or 0)
end

function Cell:NeededWidth()
    if not self.shown then return 0 end
    return stringWidth(self.text)
end

-- The fullest first, each `{ words, whether the figure is in them }`. The chance may also stand in
-- for a cost, whose word a long name leaves no room for.
local function cellWords(model)
    local text, chance = model.text, type(model.chance) == "table" and model.chance or nil
    if chance == nil then return { { text, true } } end
    local lead = ("|cff%02x%02x%02x%s|r"):format(math.floor(chance.r * 255 + 0.5),
        math.floor(chance.g * 255 + 0.5), math.floor(chance.b * 255 + 0.5), chance.text)
    if text == nil then return { { lead, false } } end
    local out = { { lead .. "  " .. text, true }, { text, true } }
    if model.tone == "cost" then out[3] = { lead, false } end
    return out
end

--- With `room`, words that do not fit are dropped, not drawn over the game's; the chance goes
--- first. Answers whether the figure shows.
function Cell:SetFigure(model, room)
    local limit = tonumber(room)
    for _, words in ipairs(type(model) == "table" and cellWords(model) or {}) do
        if type(words[1]) == "string" then
            call(self.text, "SetText", words[1])
            self.shown = true
            local needed = self:NeededWidth()
            if limit == nil or needed <= limit then
                paintTone(self.text, model.tone or "muted")
                self.model = model
                -- As wide as its words: right-aligned text would hang outside a frame 1 wide.
                call(self.frame, "SetWidth", math.max(1, math.ceil(needed)))
                call(self.frame, "Show")
                return words[2]
            end
        end
    end
    self:Clear()
    return false
end

function Cell:Clear()
    call(self.text, "SetText", "")
    call(self.frame, "SetWidth", 1)
    call(self.frame, "Hide")
    self.shown = false
    self.model = nil
end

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

-- ── A row's hover ─────────────────────────────────────────────────────────────
--
-- A figure with no room beside a long name is said on the row's hover instead, along with the
-- chance and the cost of a skill point. With the block switched off nothing else names a figure's
-- source and age, so the hover then repeats a drawn figure too.

local hoverFigures = setmetatable({}, { __mode = "k" })

local function gameTooltip()
    local tip = rawget(_G, "GameTooltip")
    return type(tip) == "table" and tip or nil
end

-- The game opens a row's tooltip on the name it cut, and our lines go under that name, never in its
-- place. A tooltip whose owner the client keeps secret is not the row's.
local function tipOnRow(tip, frame)
    local okOwned, owned = call(tip, "IsOwned", frame)
    owned = okOwned and BBB.PlainValue(owned)
    if owned ~= false then return owned == true end
    local ok, owner = call(tip, "GetOwner")
    owner = ok and BBB.PlainValue(owner) or nil
    if type(owner) ~= "table" then return false end
    if owner == frame then return true end
    local okParent, parent = call(owner, "GetParent")
    return okParent and BBB.PlainValue(parent) == frame
end

-- The name of what a point costs, by what was taken off it for the product (Paint:Row's `pointLess`).
local POINT_WORDS = {
    none = function() return label("CRAFT_OVERLAY_POINT_COST", "Cost per skill point") end,
    vendor = function()
        return label("CRAFT_OVERLAY_POINT_COST_VENDORED", "Cost per skill point after vendoring")
    end,
    disenchant = function()
        return label("CRAFT_OVERLAY_POINT_COST_DUST", "Cost per skill point after disenchanting")
    end,
}

-- Lines of `{ word, figure, r, g, b }`, and the oldest price behind the money in them.
local function rowSays(held, detail)
    local model, out, source = held.model, {}, nil
    if model.text ~= nil and type(model.source) == "string" and model.source ~= ""
        and not (held.drawn and detail) then
        local r, g, b = toneRGB(model.tone)
        out[1] = { (model.tone == "profit" and label("CRAFT_FIGURE_PROFIT", "Profit"))
            or (model.tone == "loss" and label("CRAFT_FIGURE_LOSS", "Loss")) or nil, model.text, r, g, b }
        source = model.source
    end
    local chance = model.chance
    if type(chance) == "table" then
        out[#out + 1] = { label("CRAFT_OVERLAY_POINT_CHANCE", "Chance of a skill point"), chance.text,
            chance.r, chance.g, chance.b }
    end
    if model.point ~= nil then
        local r, g, b = toneRGB("value")
        out[#out + 1] = { POINT_WORDS[model.pointLess or "none"](), fullMoney(model.point) or "", r, g, b }
        source = source or model.pointSource
    end
    return out, source
end

--- Adds what the row does not say, with the source and age behind it.
function BBB:CraftOverlayRowEnter(frame)
    local held = type(frame) == "table" and hoverFigures[frame] or nil
    local tip = gameTooltip()
    if held == nil or tip == nil then return end
    held.said = false
    local rows, detail = overlayParts(self)
    if not rows then return end
    local says, source = rowSays(held, detail)
    if #says == 0 then return end
    held.said = true
    if not tipOnRow(tip, frame) then call(tip, "SetOwner", frame, "ANCHOR_RIGHT") end
    -- The item tooltip's look: our name in the game's gold, the figure in its own colour.
    local brand = label("CRAFT_OVERLAY_TITLE", "BootyBayBroker")
    for index, line in ipairs(says) do
        local word = line[1]
        if index == 1 then word = word and (brand .. BBB.JoinSeparator() .. word) or brand end
        call(tip, "AddDoubleLine", word, line[2], TONES.brand[1], TONES.brand[2], TONES.brand[3],
            line[3], line[4], line[5])
    end
    local sr, sg, sb = toneRGB("source")
    if source ~= nil then call(tip, "AddLine", source, sr, sg, sb, true) end
    call(tip, "Show")
end

--- Hides only a tooltip this hover filled.
function BBB:CraftOverlayRowLeave(frame)
    local held = type(frame) == "table" and hoverFigures[frame] or nil
    if held == nil or not held.said then return end
    held.said = false
    local tip = gameTooltip()
    local okOwned, owned = call(tip, "IsOwned", frame)
    if okOwned and BBB.PlainValue(owned) == true then call(tip, "Hide") end
end

--- `drawn` says that the row's cell shows the figure; the hover then repeats it only while the
--- block is switched off.
function BBB:CraftOverlayRowHover(frame, model, drawn)
    if type(frame) ~= "table" then return false end
    hoverFigures[frame] = type(model) == "table" and { model = model, drawn = drawn == true } or nil
    return true
end

-- ── A material's cell ─────────────────────────────────────────────────────────
--
-- What one craft takes of a material, over the price of one, beside the game's own row.

-- Two lines of the small font, inset so that neither stands outside the frame.
local PART = { HEIGHT = 30, INSET = 2, LINE = 13 }

local partCells = setmetatable({}, { __mode = "k" })
local partFrames = setmetatable({}, { __mode = "k" })

local Part = {}
Part.__index = Part

local function partEnter(frame)
    local cell = partFrames[frame]
    local model = cell and cell.model or nil
    local tip = gameTooltip()
    if model == nil or tip == nil then return end
    if type(model.source) ~= "string" or model.source == "" then return end
    call(tip, "SetOwner", frame, "ANCHOR_RIGHT")
    call(tip, "AddLine", model.name or "", 1, 1, 1)
    local r, g, b = toneRGB("source")
    call(tip, "AddLine", model.source, r, g, b, true)
    -- The game's row shows the quality the player chose; the figure is for the cheapest.
    if model.tiered then
        call(tip, "AddLine", label("CRAFT_OVERLAY_CHEAPEST_TIER",
            "Cost uses the cheapest quality of each material."), r, g, b, true)
    end
    call(tip, "Show")
    cell.said = true
end

-- An answer the client keeps secret is not `frame`'s, so leaving hides nothing.
local function tipOwnedBy(tip, frame)
    local ok, owned = call(tip, "IsOwned", frame)
    if ok then return BBB.PlainValue(owned) == true end
    local okOwner, owner = call(tip, "GetOwner")
    return okOwner and BBB.PlainValue(owner) == frame
end

local function partLeave(frame)
    local cell = partFrames[frame]
    if cell == nil or not cell.said then return end
    cell.said = false
    local tip = gameTooltip()
    if tipOwnedBy(tip, frame) then call(tip, "Hide") end
end

--- Answers the width the words need, 0 with none. `Place` shows the cell.
function Part:SetPart(model)
    if type(model) ~= "table" or type(model.money) ~= "string" then
        self:Clear()
        return 0
    end
    call(self.value, "SetText", model.money)
    paintTone(self.value, model.missing and "muted" or "value")
    call(self.each, "SetText", model.each or "")
    paintTone(self.each, "source")
    -- One line alone stands level with the row's name.
    call(self.value, "ClearAllPoints")
    if (model.each or "") == "" then
        call(self.value, "SetPoint", "RIGHT", self.frame, "RIGHT", 0, 0)
    else
        call(self.value, "SetPoint", "TOPRIGHT", self.frame, "TOPRIGHT", 0, -PART.INSET)
    end
    self.model = model
    return math.ceil(math.max(stringWidth(self.value), stringWidth(self.each)))
end

--- For a model that draws the same words: nothing is written, but an open hover gets the new age.
function Part:Refresh(model)
    local held = self.model
    if type(model) ~= "table" or held == nil then return end
    self.model = model
    if self.said and (held.source ~= model.source or held.name ~= model.name) then
        self:Rehover()
    end
end

function Part:Rehover()
    if tipOwnedBy(gameTooltip(), self.frame) then pcall(partEnter, self.frame) end
end

function Part:Place(anchor, gap, width)
    call(self.frame, "ClearAllPoints")
    call(self.frame, "SetPoint", "LEFT", anchor or self.host, "RIGHT", tonumber(gap) or 0, 0)
    call(self.frame, "SetSize", math.max(1, tonumber(width) or 1), PART.HEIGHT)
    call(self.frame, "Show")
end

function Part:Clear()
    if self.said then partLeave(self.frame) end
    call(self.value, "SetText", "")
    call(self.each, "SetText", "")
    call(self.frame, "Hide")
    self.model = nil
end

function Part:Height() return PART.HEIGHT end

function BBB:CraftOverlayPartCell(host)
    if type(host) ~= "table" then return nil end
    local held = partCells[host]
    if held ~= nil then return held or nil end
    partCells[host] = false
    local frame = createFrame(host)
    local value = frame and createText(frame, FONT.value) or nil
    local each = frame and createText(frame, FONT.source) or nil
    if frame == nil or value == nil or each == nil then
        if frame then call(frame, "Hide") end
        return nil
    end
    call(frame, "SetSize", 1, PART.HEIGHT)
    for _, text in ipairs({ value, each }) do
        call(text, "SetJustifyH", "RIGHT")
        call(text, "SetWordWrap", false)
    end
    call(value, "SetPoint", "TOPRIGHT", frame, "TOPRIGHT", 0, -PART.INSET)
    call(each, "SetPoint", "TOPRIGHT", frame, "TOPRIGHT", 0, -PART.INSET - PART.LINE)
    -- Only the pointer's motion: a click falls through to the game's own row.
    call(frame, "EnableMouse", true)
    call(frame, "SetMouseClickEnabled", false)
    call(frame, "SetScript", "OnEnter", function(owner) pcall(partEnter, owner) end)
    call(frame, "SetScript", "OnLeave", function(owner) pcall(partLeave, owner) end)
    call(frame, "Hide")
    local cell = setmetatable({ frame = frame, value = value, each = each, host = host },
        Part)
    partFrames[frame] = cell
    partCells[host] = cell
    return cell
end

-- ── The detail block ──────────────────────────────────────────────────────────

local BLOCK = {
    WIDTH = 280, TITLE = 16, LINE = 14, SOURCE = 12, INDENT = 10, GAP = 6, SLOTS = 24, COG = 20,
    -- How far a source line rises toward its figure's line, so it reads as that figure's.
    LIFT = 2,
}

-- The basis switch: each choice is one press as wide as its box and words. A press goes through the
-- Settings registry, and the boxes show the setting, never their last click.
local BASIS = {
    BOX = 20, ROW = 20, TOP = 4, GAP = 1, BETWEEN = 10,
    ORDER = { "buyout", "market" },
    STATES = {
        { "SetNormalTexture", "Interface\\Buttons\\UI-CheckBox-Up" },
        { "SetPushedTexture", "Interface\\Buttons\\UI-CheckBox-Down" },
        { "SetHighlightTexture", "Interface\\Buttons\\UI-CheckBox-Highlight", "ADD" },
        { "SetCheckedTexture", "Interface\\Buttons\\UI-CheckBox-Check" },
    },
    BOX_NEEDS = { "SetChecked", "SetPoint", "SetSize", "SetNormalTexture",
        "SetCheckedTexture" },
    PRESS_NEEDS = { "SetScript", "SetPoint", "ClearAllPoints", "SetSize", "Show", "Hide" },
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
    -- Wrapped: in some languages the words outrun the block, and a cut line would lose the age.
    call(slot.source, "SetWordWrap", true)
    call(slot.note, "SetJustifyH", "LEFT")
    call(slot.note, "SetWordWrap", true)
    self.slots[index] = slot
    return slot
end

-- The material's own tooltip, since this line stands away from the game's row.
local function lineItem(block, slot, item)
    if slot.hover == nil then
        if item == nil or not callable(UI.ItemHover) then return end
        slot.hover = UI.ItemHover(block.frame, { clicks = false }) or false
        if slot.hover then call(slot.hover, "SetAllPoints", slot.label) end
    end
    if slot.hover then slot.hover:SetItem(item) end
end

local function hideSlot(slot)
    for _, key in ipairs({ "label", "value", "source", "note" }) do
        call(slot[key], "SetText", "")
        call(slot[key], "Hide")
    end
    if slot.hover then slot.hover:SetItem(nil) end
end

local function put(text, frame, x, y, width)
    call(text, "ClearAllPoints")
    call(text, "SetPoint", "TOPLEFT", frame, "TOPLEFT", x, y)
    if width then call(text, "SetWidth", width) end
    call(text, "Show")
end

-- `y` is negative, from the top. `row` is the headline, laid beside the title; with `row.aged` its
-- label takes in the source's words where both fit. `press` is the width of a press at the source
-- line's right end, which keeps that line even without a source. Answers the height taken and
-- whether the source is in the label.
local function layFigure(block, slot, line, y, bare, row, press)
    local width = block.width
    -- A material stands in from the cost it is part of.
    local inset = line.indent and BLOCK.INDENT or 0
    local left = row and row.left or inset
    local drop = row and row.drop or 0
    call(slot.value, "SetText", line.money or "")
    paintTone(slot.value, line.tone)
    call(slot.value, "ClearAllPoints")
    call(slot.value, "SetPoint", "TOPRIGHT", block.frame, "TOPRIGHT", 0, y - drop)
    call(slot.value, "Show")
    local valueWidth = stringWidth(slot.value)
    -- The cog shows only where the verdict's words still fit whole.
    if row and block.cog then
        call(slot.label, "SetText", line.label or "")
        local fits = left + BLOCK.COG + stringWidth(slot.label) + BLOCK.GAP + valueWidth <= width
        call(block.cog, fits and "Show" or "Hide")
        if fits then left = left + BLOCK.COG end
    end
    -- The label gets what the money leaves and is cut there; a translated one can be long.
    local labelWidth = width - left - valueWidth - BLOCK.GAP
    if labelWidth < 1 then labelWidth = 1 end
    local aged = false
    -- The whole words ("oldest price: …") and not the bare age, since they replace the source line.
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
    -- Beside the title the label stands with its figure, not after our name.
    call(slot.label, "SetJustifyH", row and "RIGHT" or "LEFT")
    put(slot.label, block.frame, left, y - drop, labelWidth)
    local lineHeight = row and row.height or BLOCK.LINE
    local height = lineHeight
    if not bare and type(line.source) == "string" and line.source ~= "" then
        local room = width - BLOCK.INDENT - inset - (press and press + BLOCK.GAP or 0)
        call(slot.source, "SetText", line.source)
        if press and type(line.age) == "string" and stringWidth(slot.source) > room then
            call(slot.source, "SetText", line.age)
        end
        paintTone(slot.source, "source")
        put(slot.source, block.frame, BLOCK.INDENT + inset, y - lineHeight + BLOCK.LIFT, room)
        local sourceHeight = textHeight(slot.source, BLOCK.SOURCE)
        if sourceHeight < BLOCK.SOURCE then sourceHeight = BLOCK.SOURCE end
        height = height + sourceHeight
    else
        call(slot.source, "SetText", "")
        call(slot.source, "Hide")
        if press then height = height + BLOCK.SOURCE end
    end
    call(slot.note, "Hide")
    return height, aged
end

local function layNote(block, slot, line, y)
    call(slot.note, "SetText", line.text or "")
    paintTone(slot.note, line.tone)
    put(slot.note, block.frame, 0, y, block.width)
    for _, key in ipairs({ "label", "value", "source" }) do call(slot[key], "Hide") end
    local height = textHeight(slot.note, BLOCK.LINE)
    -- Wrapped game text can draw a pixel below its reported height.
    return height > BLOCK.LINE and height + 1 or BLOCK.LINE
end

-- A press small enough to stand beside one line of the block; a button of the game's would take
-- two. The ground reaches `PAD` past the words on each side and `RISE` above them.
local PRESS = { HEIGHT = 13, RISE = 1, PAD = 4, REST = { 1, 1, 1, 0.08 }, OVER = { 1, 1, 1, 0.1 },
    NEEDS = { "SetScript", "SetPoint", "ClearAllPoints", "SetSize", "Show", "Hide" } }

local function smallPress(parent, font, onClick)
    local create = rawget(_G, "CreateFrame")
    if not callable(create) then return nil end
    local ok, press = pcall(create, "Button", nil, parent)
    if not ok or type(press) ~= "table" then return nil end
    for _, method in ipairs(PRESS.NEEDS) do
        if not callable(press[method]) then return nil end
    end
    local text = createText(press, font)
    if text == nil then
        call(press, "Hide")
        return nil
    end
    call(text, "SetWordWrap", false)
    call(text, "SetJustifyH", "CENTER")
    call(text, "SetPoint", "TOP", press, "TOP", 0, -PRESS.RISE)
    for layer, color in pairs({ BACKGROUND = PRESS.REST, HIGHLIGHT = PRESS.OVER }) do
        local okGround, ground = call(press, "CreateTexture", nil, layer)
        if okGround and type(ground) == "table" then
            call(ground, "SetAllPoints", press)
            call(ground, "SetColorTexture", color[1], color[2], color[3], color[4])
        end
    end
    -- Nothing round it takes a click, so the press takes one a little past its ground.
    call(press, "SetHitRectInsets", 0, 0, -2, -2)
    call(press, "SetScript", "OnClick", function()
        if callable(UI.Sound) then pcall(UI.Sound, "press") end
        pcall(onClick)
    end)
    call(press, "Hide")
    return { frame = press, text = text }
end

local function pressWords(press, words)
    if press.words ~= words then
        call(press.text, "SetText", words)
        paintTone(press.text, "value")
        press.words = words
        press.width = math.ceil(stringWidth(press.text)) + 2 * PRESS.PAD
        press.height = math.max(PRESS.HEIGHT, textHeight(press.text, 0) + PRESS.RISE)
    end
    return press.width
end

-- The press turns into a box for the number of crafts, its figure selected so that typing replaces
-- it. Enter takes the number; Escape, a click elsewhere or another recipe drops it.
local SHOP = { BOX = 44, LETTERS = 4, FIELD = { 0, 0, 0, 0.6 }, RIM = { 1, 1, 1, 0.25 } }

local function shopSay(control, words)
    local tip = gameTooltip()
    if tip == nil or type(words) ~= "string" then return end
    local owner = control.open and control.box or control.press.frame
    call(tip, "SetOwner", owner, "ANCHOR_RIGHT")
    call(tip, "AddLine", words, 1, 1, 1, true)
    call(tip, "Show")
    control.said = owner
end

local function shopHush(control)
    local owner = control.said
    control.said = nil
    if owner ~= nil and tipOwnedBy(gameTooltip(), owner) then call(gameTooltip(), "Hide") end
end

local function shopClose(control)
    if not control.open then return end
    control.open = nil
    shopHush(control)
    call(control.watch, "UnregisterEvent", "GLOBAL_MOUSE_DOWN")
    call(control.box, "ClearFocus")
    call(control.box, "Hide")
    if control.shop ~= nil then call(control.press.frame, "Show") end
end

local function shopOpen(control)
    local shop = control.shop
    if shop == nil or control.open then return end
    shopHush(control)
    if shop.matchesForm then
        local ok, matches = pcall(shop.matchesForm)
        if not ok or not matches then return BBB:CraftOverlayRepaint("form") end
    end
    control.open = shop
    -- The queue's number now, not the last paint's.
    local queued = tonumber((BBB:CraftQueueQty(shop.key))) or 0
    call(control.box, "SetText", tostring(math.max(1, queued)))
    call(control.press.frame, "Hide")
    call(control.box, "Show")
    call(control.box, "SetFocus")
    call(control.box, "HighlightText")
    call(control.watch, "RegisterEvent", "GLOBAL_MOUSE_DOWN")
    shopSay(control, label("CRAFT_OVERLAY_SHOP_COUNT", "How many crafts?"))
end

local function shopTake(control)
    if not control.open then return end
    local shop = control.shop
    local ok, text = call(control.box, "GetText")
    local count = ok and tonumber(BBB.PlainValue(text)) or nil
    if shop == nil or count == nil then return shopClose(control) end
    local okSet, done, why, changed = pcall(shop.set, count)
    if okSet and (done == true or changed) then
        shopClose(control)
    else
        call(control.box, "HighlightText")
        shopSay(control, okSet and why or label("CRAFT_SHOP_FAILED",
            "Your shopping list could not be changed. Type /reload, then try again."))
    end
    BBB:CraftOverlayRepaint("form")
end

local function shopBox(control, parent)
    local create = rawget(_G, "CreateFrame")
    local ok, box = pcall(create, "EditBox", nil, parent)
    if not ok or type(box) ~= "table" or not callable(box.SetFocus) then return nil end
    call(box, "SetAutoFocus", false)
    call(box, "SetFontObject", rawget(_G, FONT.value) or FONT.value)
    call(box, "SetNumeric", true)
    call(box, "SetMaxLetters", SHOP.LETTERS)
    call(box, "SetJustifyH", "RIGHT")
    call(box, "SetTextInsets", PRESS.PAD, PRESS.PAD, 0, 0)
    call(box, "SetSize", SHOP.BOX, PRESS.HEIGHT)
    for layer, spec in pairs({ BACKGROUND = { SHOP.RIM, 0 }, BORDER = { SHOP.FIELD, 1 } }) do
        local okArt, art = call(box, "CreateTexture", nil, layer)
        if okArt and type(art) == "table" then
            call(art, "SetPoint", "TOPLEFT", box, "TOPLEFT", spec[2], -spec[2])
            call(art, "SetPoint", "BOTTOMRIGHT", box, "BOTTOMRIGHT", -spec[2], spec[2])
            call(art, "SetColorTexture", spec[1][1], spec[1][2], spec[1][3], spec[1][4])
        end
    end
    call(box, "SetScript", "OnEnterPressed", function() pcall(shopTake, control) end)
    for _, script in ipairs({ "OnEscapePressed", "OnEditFocusLost", "OnHide" }) do
        call(box, "SetScript", script, function() pcall(shopClose, control) end)
    end
    call(box, "Hide")
    return box
end

local function shopControl(block)
    if block.shop ~= nil then return block.shop or nil end
    block.shop = false
    local control = {}
    control.press = smallPress(block.frame, block.fonts.value, function() shopOpen(control) end)
    if control.press == nil then return nil end
    control.box = shopBox(control, block.frame)
    control.watch = createFrame(block.frame)
    if control.box == nil or control.watch == nil then
        call(control.press.frame, "Hide")
        return nil
    end
    call(control.watch, "SetScript", "OnEvent", function()
        local ok, over = call(control.box, "IsMouseOver")
        if ok and BBB.PlainValue(over) ~= true then pcall(shopClose, control) end
    end)
    call(control.press.frame, "SetScript", "OnEnter", function()
        if control.shop ~= nil then pcall(shopSay, control, control.shop.hint) end
    end)
    call(control.press.frame, "SetScript", "OnLeave", function() pcall(shopHush, control) end)
    block.shop = control
    return control
end

-- Keep the typed count across repaints only while it still belongs to the same quote.
local function shopWidth(block, shop)
    local control = shop ~= nil and shopControl(block) or block.shop or nil
    if not control then return nil end
    local opened = control.open
    if shop == nil or (opened and (opened.key ~= shop.key or opened.token ~= shop.token
        or opened.recipeLevel ~= shop.recipeLevel)) then shopClose(control) end
    control.shop = shop
    if shop == nil then
        shopHush(control)
        call(control.press.frame, "Hide")
        control.at = nil
        return nil
    end
    return math.max(control.open and SHOP.BOX or 0, pressWords(control.press, shop.words))
end

local function placeShop(block, y)
    local control = block.shop
    if not control or control.shop == nil then return end
    call(control.press.frame, "SetSize", control.press.width, control.press.height)
    if control.at ~= y then
        control.at = y
        for _, frame in ipairs({ control.press.frame, control.box }) do
            call(frame, "ClearAllPoints")
            call(frame, "SetPoint", "TOPRIGHT", block.frame, "TOPRIGHT", 0, y)
        end
    end
    if not control.open then call(control.press.frame, "Show") end
end

local function syncBasis(control, basis)
    for _, option in ipairs(control.options) do
        call(option.box, "SetChecked", option.id == basis)
    end
end

local function pressBasis(control, id)
    if callable(BBB.PreferenceUsable) and callable(BBB.SetPreference)
        and BBB:PreferenceUsable("craft.market") then
        BBB:SetPreference("craft.market", id == "market")
        if callable(UI.Sound) then pcall(UI.Sound, "press") end
    end
    syncBasis(control, overlayBasis(BBB))
end

local function basisOption(block, control, id)
    local create = rawget(_G, "CreateFrame")
    if not callable(create) then return nil end
    local okPress, press = pcall(create, "Button", nil, block.frame)
    if not okPress or type(press) ~= "table" then return nil end
    local okBox, box = pcall(create, "CheckButton", nil, press)
    local text = createText(press, block.fonts.value)
    local whole = okBox and type(box) == "table" and text ~= nil
    for _, method in ipairs(whole and BASIS.BOX_NEEDS or {}) do
        if not callable(box[method]) then whole = false end
    end
    for _, method in ipairs(whole and BASIS.PRESS_NEEDS or {}) do
        if not callable(press[method]) then whole = false end
    end
    if not whole then
        call(press, "Hide")
        return nil
    end
    call(box, "SetSize", BASIS.BOX, BASIS.BOX)
    call(box, "SetPoint", "LEFT", press, "LEFT", 0, 0)
    for _, state in ipairs(BASIS.STATES) do call(box, state[1], state[2], state[3]) end
    -- The press takes the pointer for the box and its words alike.
    call(box, "EnableMouse", false)
    call(text, "SetJustifyH", "LEFT")
    call(text, "SetWordWrap", false)
    call(text, "SetPoint", "LEFT", box, "RIGHT", BASIS.GAP, 0)
    call(press, "SetScript", "OnClick", function() pcall(pressBasis, control, id) end)
    call(press, "SetScript", "OnEnter", function() call(box, "LockHighlight") end)
    call(press, "SetScript", "OnLeave", function() call(box, "UnlockHighlight") end)
    call(press, "Hide")
    return { id = id, press = press, box = box, text = text }
end

local function basisControl(block)
    if block.basis ~= nil then return block.basis or nil end
    block.basis = false
    local control = { options = {} }
    control.lead = createText(block.frame, block.fonts.label)
    if control.lead == nil then return nil end
    call(control.lead, "SetJustifyH", "LEFT")
    call(control.lead, "SetWordWrap", false)
    for index, id in ipairs(BASIS.ORDER) do
        local option = basisOption(block, control, id)
        if option == nil then
            for _, built in ipairs(control.options) do call(built.press, "Hide") end
            call(control.lead, "Hide")
            return nil
        end
        control.options[index] = option
    end
    block.basis = control
    return control
end

local function hideBasis(block)
    local control = block.basis
    if not control then return end
    call(control.lead, "Hide")
    for _, option in ipairs(control.options) do call(option.press, "Hide") end
    control.laid = nil
end

-- On one row with its lead-in where that fits, else without it, else one choice a row. Answers the
-- height taken.
local function layBasis(block, basis, y)
    local control = basisControl(block)
    if control == nil then return 0 end
    -- The key holds all that the layout depends on, so a tick lays nothing again.
    local leadWords = label("CRAFT_OVERLAY_BASIS", "Priced by")
    local key = table.concat({ basis, y, block.width, leadWords,
        basisWord("buyout"), basisWord("market") }, "|")
    if control.laid == key then return control.height end
    call(control.lead, "SetText", leadWords)
    local widths, total = {}, 0
    for index, option in ipairs(control.options) do
        call(option.text, "SetText", basisWord(option.id))
        widths[index] = BASIS.BOX + BASIS.GAP + math.ceil(stringWidth(option.text))
        total = total + widths[index]
        call(option.press, "SetSize", widths[index], BASIS.ROW)
    end
    total = total + BASIS.BETWEEN * (#control.options - 1)
    local lead = math.ceil(stringWidth(control.lead))
    local top = y - BASIS.TOP
    local stacked = total > block.width
    local x = 0
    if not stacked and lead + BASIS.BETWEEN + total <= block.width then
        put(control.lead, block.frame, 0, top - math.floor((BASIS.ROW - BLOCK.SOURCE) / 2))
        x = lead + BASIS.BETWEEN
    else
        call(control.lead, "Hide")
    end
    local rows = 1
    for index, option in ipairs(control.options) do
        call(option.press, "ClearAllPoints")
        if stacked then
            rows = index
            call(option.press, "SetPoint", "TOPLEFT", block.frame, "TOPLEFT", 0,
                top - (index - 1) * BASIS.ROW)
        else
            call(option.press, "SetPoint", "TOPLEFT", block.frame, "TOPLEFT", x, top)
            x = x + widths[index] + BASIS.BETWEEN
        end
        call(option.press, "Show")
    end
    syncBasis(control, basis)
    control.laid, control.height = key, BASIS.TOP + rows * BASIS.ROW
    return control.height
end

--- A source line is left out only where the last one laid has the same age and price stamp, or
--- where `below` says the lines under it name the age. A block with no room is moved by its
--- adapter, never shortened: the recipe rows leave their source and age to it. Answers the height
--- taken.
function Block:SetDetail(detail)
    if type(detail) ~= "table" or type(detail.lines) ~= "table" or #detail.lines == 0 then
        self:Clear()
        return 0
    end
    local lastAge, lastStamp = nil, nil
    local first = detail.lines[1]
    local headline = type(first) == "table"
        and (first.kind == "profit" or first.kind == "loss") and first.copper ~= nil
    call(self.title, "SetText", detail.title or "")
    paintTone(self.title, "muted")
    -- The title shares the verdict's line.
    put(self.title, self.frame, 0, headline and -(BLOCK.TITLE - BLOCK.LINE) or 0, self.width)
    if self.cog then
        call(self.cog, "ClearAllPoints")
        call(self.cog, "SetPoint", "LEFT", self.title, "LEFT", math.ceil(stringWidth(self.title)), 0)
        call(self.cog, "Show")
    end
    local y = -BLOCK.TITLE
    local used = 0
    local press, pressAt = shopWidth(self, detail.shop), nil
    for index, line in ipairs(detail.lines) do
        local slot = self:Slot(index)
        if slot == nil then break end
        used = index
        local height
        local hasSource = type(line.source) == "string" and line.source ~= "" and not line.below
        local age = hasSource and (line.age or line.source) or nil
        local stamp = hasSource and tonumber(line.stamp) or nil
        local repeated = hasSource and age == lastAge
            and (stamp == nil or lastStamp == nil or stamp == lastStamp)
        if line.kind == "note" then
            height = layNote(self, slot, line, y)
        elseif index == 1 and headline then
            y = 0
            -- `ageInHeadline` is for the legacy pane, whose fold can cut the line under the
            -- verdict.
            height = layFigure(self, slot, line, y, line.below == true, {
                left = math.ceil(stringWidth(self.title)) + BLOCK.GAP,
                drop = BLOCK.TITLE - BLOCK.LINE, height = BLOCK.TITLE,
                aged = self.ageInHeadline == true })
        elseif line.kind == "cost" and press ~= nil then
            -- Level with the source's words.
            pressAt = y - BLOCK.LINE + BLOCK.LIFT + PRESS.RISE
            height = layFigure(self, slot, line, y, repeated, nil, press)
        else
            height = layFigure(self, slot, line, y, repeated)
        end
        lineItem(self, slot, line.kind == "part" and line.item or nil)
        if hasSource then lastAge, lastStamp = age, stamp end
        y = y - height
    end
    for index = used + 1, #self.slots do hideSlot(self.slots[index]) end
    if pressAt ~= nil then placeShop(self, pressAt) else shopWidth(self, nil) end
    if self.switch and detail.control == true and detail.basis ~= nil then
        y = y - layBasis(self, detail.basis, y)
    else
        hideBasis(self)
    end
    self.height = -y
    self.detail = detail
    call(self.frame, "SetHeight", self.height)
    call(self.frame, "Show")
    return self.height
end

function Block:Clear()
    call(self.title, "SetText", "")
    for _, slot in ipairs(self.slots) do hideSlot(slot) end
    shopWidth(self, nil)
    hideBasis(self)
    call(self.frame, "Hide")
    self.height = 0
    self.detail = nil
end

--- `ageInHeadline` puts the verdict's age on its own row, `switch` lays the basis switch and
--- `settings` adds the cog.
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
        fonts = fonts, slots = {}, height = 0, ageInHeadline = opts.ageInHeadline == true,
        switch = opts.switch == true }, Block)
    block:Place(opts.anchor or host, opts.point or "TOPLEFT",
        opts.relativePoint or "BOTTOMLEFT", opts.x or 0, opts.y or 0)
    if opts.settings == true and callable(UI.SettingsCog) then
        block.cog = UI.SettingsCog(frame, { tab = "game", group = "professions", size = BLOCK.COG,
            line = BLOCK.SOURCE, glyphSize = 12 })
    end
    block:Clear()
    blocks[host] = block
    return block
end

-- ── The strip ─────────────────────────────────────────────────────────────────
--
-- Under the block: a heading with the recipes left to learn at its right end, then the next craft,
-- then the best recipes. A line that is a press has a ground behind its name.

local BEST = { TITLE = 14, LINE = 14, GAP = 2, SHADE = { 1, 1, 1, 0.08 } }

local strips = setmetatable({}, { __mode = "k" })
local stripLines = setmetatable({}, { __mode = "k" })

local Strip = {}
Strip.__index = Strip

local function bestLeave(frame)
    local line = stripLines[frame]
    if line == nil or not line.said then return end
    line.said = false
    local tip = gameTooltip()
    if tipOwnedBy(tip, frame) then call(tip, "Hide") end
end

local function bestEnter(frame)
    local line = stripLines[frame]
    local model = line and line.model or nil
    local tip = gameTooltip()
    if model == nil or tip == nil then return end
    -- A line with no dated figure and no cut words has nothing more to say.
    if model.source == nil and not line.cut then return bestLeave(frame) end
    call(tip, "SetOwner", frame, "ANCHOR_RIGHT")
    call(tip, "AddLine", model.name or "", 1, 1, 1)
    local r, g, b = toneRGB("source")
    if model.source or model.note then
        call(tip, "AddLine", model.source or model.note, r, g, b, true)
    end
    call(tip, "Show")
    line.said = true
end

local function stripPick(strip, model)
    if model ~= nil and model.go ~= nil and callable(strip.onPick) then pcall(strip.onPick, model) end
end

local function bestClick(frame)
    local line = stripLines[frame]
    if line == nil or line.model == nil then return end
    if line.model.go ~= nil and callable(UI.Sound) then pcall(UI.Sound, "press") end
    stripPick(line.strip, line.model)
end

local function stripLine(strip, index)
    local held = strip.lines[index]
    if held ~= nil then return held or nil end
    strip.lines[index] = false
    local create = rawget(_G, "CreateFrame")
    if not callable(create) then return nil end
    local ok, frame = pcall(create, "Button", nil, strip.frame)
    if not ok or type(frame) ~= "table" then return nil end
    local name, money = createText(frame, FONT.value), createText(frame, FONT.value)
    if name == nil or money == nil then
        call(frame, "Hide")
        return nil
    end
    call(name, "SetJustifyH", "LEFT")
    call(money, "SetJustifyH", "RIGHT")
    for _, text in ipairs({ name, money }) do call(text, "SetWordWrap", false) end
    call(name, "SetPoint", "LEFT", frame, "LEFT", PRESS.PAD, 0)
    call(money, "SetPoint", "RIGHT", frame, "RIGHT", 0, 0)
    local okShade, shade = call(frame, "CreateTexture", nil, "HIGHLIGHT")
    shade = okShade and type(shade) == "table" and shade or nil
    if shade then
        call(shade, "SetAllPoints", frame)
        call(shade, "SetColorTexture", BEST.SHADE[1], BEST.SHADE[2], BEST.SHADE[3],
            BEST.SHADE[4])
    end
    local okGround, ground = call(frame, "CreateTexture", nil, "BACKGROUND")
    ground = okGround and type(ground) == "table" and ground or nil
    if ground then
        call(ground, "SetPoint", "TOPLEFT", frame, "TOPLEFT", 0, 0)
        call(ground, "SetColorTexture", PRESS.REST[1], PRESS.REST[2], PRESS.REST[3], PRESS.REST[4])
    end
    call(frame, "EnableMouse", true)
    call(frame, "SetScript", "OnEnter", function(owner) pcall(bestEnter, owner) end)
    call(frame, "SetScript", "OnLeave", function(owner) pcall(bestLeave, owner) end)
    call(frame, "SetScript", "OnClick", function(owner) pcall(bestClick, owner) end)
    call(frame, "Hide")
    held = { frame = frame, name = name, money = money, shade = shade, ground = ground, strip = strip }
    stripLines[frame] = held
    strip.lines[index] = held
    return held
end

local function hideLine(line)
    if line.said then bestLeave(line.frame) end
    line.model, line.words = nil, nil
    call(line.frame, "Hide")
end

function Strip:Height(count)
    return BEST.GAP + BEST.TITLE + (tonumber(count) or 0) * BEST.LINE
end

local function rightWords(model) return model.money or model.note or "" end

local function lineWords(line, model)
    local words = tostring(model.name) .. "|" .. rightWords(model)
    if line.words ~= words then
        line.words, line.width, line.drawn = words, nil, nil
        call(line.name, "SetText", model.name or "")
        paintTone(line.name, "value")
        paintTone(line.money, model.money and "profit" or "muted")
        local name = math.ceil(stringWidth(line.name))
        call(line.money, "SetText", rightWords(model))
        local right = math.ceil(stringWidth(line.money))
        line.right = right > 0 and right + BLOCK.GAP or 0
        line.wide = name
        line.bare = PRESS.PAD + name + (callable(UI.FaceRoom) and UI.FaceRoom(name) or 0)
    end
end

-- `most` is the widest the line may run. A figure is never cut: the name gives way to it. A note
-- (what the craft asks, or where it comes from) gives way to the name.
local function lineNeed(line, model, most)
    if model.money == nil and line.bare + line.right > most then return line.bare, 0 end
    return line.bare + line.right, line.right
end

local function layLine(line, model, width)
    if line.width == width then return end
    line.width = width
    local _, right = lineNeed(line, model, width)
    line.cut = line.bare + line.right > width
    call(line.money, right > 0 and "Show" or "Hide")
    local room = math.max(1, width - right - PRESS.PAD)
    call(line.name, "SetWidth", room)
    call(line.ground, "SetSize", math.min(math.min(line.wide, room) + 2 * PRESS.PAD, width), BEST.LINE - 1)
end

-- Answers whether it drew anything.
local function layHeading(strip, count, learn, width)
    local heading = count > 0 and label("CRAFT_OVERLAY_BEST_TITLE", "Best now") or ""
    if strip.heading ~= heading then
        call(strip.title, "SetText", heading)
        strip.heading = heading
    end
    paintTone(strip.title, "muted")
    local taken = 0
    if learn ~= nil and strip.learn == nil then
        strip.learn = smallPress(strip.frame, FONT.value, function() stripPick(strip, strip.learning) end) or false
    end
    local press = strip.learn or nil
    if press ~= nil then
        strip.learning = learn
        local need = learn ~= nil and pressWords(press, learn.text) or 0
        local lead = heading ~= "" and math.ceil(stringWidth(strip.title)) + BLOCK.GAP or 0
        if need > 0 and lead + need <= width then
            taken = need + BLOCK.GAP
            call(press.frame, "SetSize", need, press.height)
            call(press.frame, "ClearAllPoints")
            call(press.frame, "SetPoint", "TOPRIGHT", strip.frame, "TOPLEFT", width, PRESS.RISE - BEST.GAP)
            call(press.frame, "Show")
        else
            call(press.frame, "Hide")
        end
    end
    put(strip.title, strip.frame, 0, -BEST.GAP, math.max(1, width - taken))
    return heading ~= "" or taken > 0
end

--- A line is `{ name, money or note, source, go, key }`, a press where it has a `go`. `room.width`
--- is what every line has clear, so their right ends stand in one column; `room.reach[i]` is how
--- far line i may run past it. Answers the height taken, 0 with nothing laid.
function Strip:SetLines(lines, learn, room)
    lines = type(lines) == "table" and lines or {}
    room = type(room) == "table" and room or {}
    local width = math.max(1, math.floor(tonumber(room.width) or 1))
    local reach, laid, widest = room.reach or {}, 0, width
    for index, model in ipairs(lines) do
        local line = stripLine(self, index)
        if line == nil then break end
        laid = index
        lineWords(line, model)
    end
    if not layHeading(self, laid, learn, width) and laid == 0 then
        self:Clear()
        return 0
    end
    for index = 1, laid do
        local line, model, held = self.lines[index], lines[index], self.lines[index].model
        local most = math.max(width, math.floor(tonumber(reach[index]) or width))
        local wide = math.max(width, math.min(lineNeed(line, model, most), most))
        line.model = model
        layLine(line, model, wide)
        if wide > widest then widest = wide end
        call(line.frame, "ClearAllPoints")
        call(line.frame, "SetPoint", "TOPLEFT", self.frame, "TOPLEFT", 0,
            -(BEST.GAP + BEST.TITLE + (index - 1) * BEST.LINE))
        call(line.frame, "SetSize", wide, BEST.LINE)
        call(line.frame, "SetMouseClickEnabled", model.go ~= nil)
        local worn = model.go ~= nil and "Show" or "Hide"
        call(line.shade, worn)
        call(line.ground, worn)
        call(line.frame, "Show")
        -- An open hover was filled from the old line.
        if line.said and (held == nil or held.name ~= model.name
            or held.source ~= model.source) then
            pcall(bestEnter, line.frame)
        end
    end
    for index = laid + 1, #self.lines do
        if self.lines[index] then hideLine(self.lines[index]) end
    end
    self.height = self:Height(laid)
    call(self.frame, "SetSize", widest, self.height)
    call(self.frame, "Show")
    return self.height
end

function Strip:Place(anchor, x, y)
    call(self.frame, "ClearAllPoints")
    call(self.frame, "SetPoint", "TOPLEFT", anchor or self.host, "BOTTOMLEFT",
        tonumber(x) or 0, tonumber(y) or 0)
end

function Strip:Clear()
    for _, line in ipairs(self.lines) do
        if line then hideLine(line) end
    end
    if self.learn then call(self.learn.frame, "Hide") end
    call(self.frame, "Hide")
    self.height = 0
end

--- `opts.onPick(model)` hears a press on a line or on the recipes left to learn.
function BBB:CraftOverlayBestStrip(host, opts)
    if type(host) ~= "table" then return nil end
    local held = strips[host]
    if held ~= nil then return held or nil end
    strips[host] = false
    local frame = createFrame(host)
    local title = frame and createText(frame, FONT.title) or nil
    if frame == nil or title == nil then
        if frame then call(frame, "Hide") end
        return nil
    end
    call(title, "SetJustifyH", "LEFT")
    call(title, "SetWordWrap", false)
    call(frame, "SetSize", 1, 1)
    opts = type(opts) == "table" and opts or {}
    local strip = setmetatable({ frame = frame, title = title, host = host, lines = {},
        height = 0, onPick = callable(opts.onPick) and opts.onPick or nil }, Strip)
    strip:Clear()
    strips[host] = strip
    return strip
end

-- ── The registry and the load watcher ─────────────────────────────────────────
--
-- Blizzard's profession windows are addons loaded on demand. Each adapter is offered the ones it
-- names, at `BBB:InitCraftOverlay()` and then on `ADDON_LOADED`, which comes before the window
-- first draws, until it answers true.

local adapters, order, installed = {}, {}, {}
local watcher = nil
local initialized = false

local function onWatcherEvent(_, event, name)
    if event ~= "ADDON_LOADED" or type(name) ~= "string" then return end
    BBB:CraftOverlaySweep(name)
end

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

local function addonLoaded(name)
    if type(name) ~= "string" or name == "" then return false end
    local ns = rawget(_G, "C_AddOns")
    local fn = type(ns) == "table" and ns.IsAddOnLoaded or nil
    if not callable(fn) then fn = rawget(_G, "IsAddOnLoaded") end
    if not callable(fn) then return false end
    local ok, loaded = pcall(fn, name)
    return ok and (loaded == true or loaded == 1)
end

-- Installs of the `capture` hooks alone, by adapter and addon name; `installed` holds the full
-- ones.
local captured = {}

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

local function anyOffer()
    for _, id in ipairs(order) do
        if offerKind(adapters[id]) ~= nil then return true end
    end
    return false
end

--- What is already installed is not offered again.
function BBB:CraftOverlaySweep(name)
    for _, id in ipairs(order) do sweepAdapter(adapters[id], name) end
end

--- Registering an id again replaces the adapter and keeps what it installed.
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

-- Read by the tests, in registration order.
BBB._seams.CraftOverlayAdapters = function()
    local out = {}
    for index, id in ipairs(order) do out[index] = id end
    return out
end

--- `part` "form" leaves the recipe rows as they are. Safe in combat: a paint touches only our own
--- frames.
function BBB:CraftOverlayRepaint(part)
    for _, id in ipairs(order) do
        local adapter = adapters[id]
        if callable(adapter.repaint) and next(installed[id]) ~= nil then
            pcall(adapter.repaint, adapter, part)
        end
    end
end

local namesDue = false

--- Item names arrive in bursts, so one repaint a frame later serves them all.
function BBB:CraftOverlayNamesArrived()
    if namesDue then return end
    local function run()
        namesDue = false
        BBB:CraftOverlayRepaint()
    end
    local timers = rawget(_G, "C_Timer")
    local after = type(timers) == "table" and timers.After or nil
    namesDue = true
    if not callable(after) or not pcall(after, 0, run) then run() end
end

--- Answers whether the load watcher is listening.
function BBB:InitCraftOverlay()
    initialized = true
    if not anyOffer() then return false end
    local listening = ensureWatcher()
    self:CraftOverlaySweep()
    return listening
end

-- ── The WoW Forever capture nudge ─────────────────────────────────────────────
--
-- WoW Forever's Professions key opens an overview that fires no `TRADE_SKILL_*` event, so the
-- crafting menu's recipe walk never starts by itself. The modern adapter calls this whenever the
-- recipe list shows, so repeats are held to one a second.

local NUDGE_SECONDS = 1
local nudged = { line = nil, at = nil }

local function frameTime()
    local fn = rawget(_G, "GetTime")
    if not callable(fn) then return nil end
    local ok, at = pcall(fn)
    if ok and type(at) == "number" and at == at then return at end
    return nil
end

--- Answers true when it asked for a walk.
function BBB:CraftKnownNudge()
    if not callable(self.CraftKnownCapture) or not callable(self.CraftLiveLine) then
        return false
    end
    -- Another player's book is never walked. The refusal is recorded, once per predicate and line,
    -- because a wrong one leaves the Crafting menu empty.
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
    if callable(self.OnTasksViewHostChanged) then self:OnTasksViewHostChanged("TRADE_SKILL_LIST_UPDATE") end
    local ok, answered = pcall(self.CraftKnownCapture, self, "TRADE_SKILL_LIST_UPDATE")
    -- The professions capture misses the same event. It checks the player's consent itself.
    if ok and answered == true and callable(self.CaptureProfessionsNudged) then
        pcall(self.CaptureProfessionsNudged, self)
    end
    return ok and answered == true
end
