-- CraftOverlay.lua — cost, sell value, auction-house cut and profit drawn inside the
-- game's own profession windows: the core both window adapters (CraftOverlayClassic.lua,
-- CraftOverlayModern.lua) register with. It owns the paint verdict, one recipe's figures,
-- the words and money strings, the addon-owned widgets and keeping them honest while
-- shown, the load-on-demand watcher and the WoW Forever capture nudge. What the window leads
-- on to (the next craft, the recipes left to learn, the shopping list) is
-- CraftOverlayNext.lua's, on the clients that load it.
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

-- The player's display switches, `rows` (each recipe row's figure), `detail` (the
-- selected recipe's block) and `best` (the best recipes under it), read as the Settings
-- page reads them (Preferences.lua): the first two are on when they hold a true value,
-- `best` unless it holds false, and an unreadable section hides all three, as every price
-- surface fails closed. They only hide what the gates below would show.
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

-- What the window's figures are priced by on a client that offers the choice: the
-- player's stored "buyout" stands, and anything else is market value, the default. A
-- section that cannot be read, and every other client, keep "buyout", the value rule.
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
local MAX_COPPER = 10 ^ 12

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

--- An amount as a row's figure writes it: its largest coin alone, cut toward zero.
function BBB:CraftOverlayMoney(copper) return compactMoney(copper) end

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

local function figureWords(fn, value, ...)
    if not callable(fn) then return nil end
    local ok, text = pcall(fn, BBB, value, ...)
    if ok and type(text) == "string" and text ~= "" then return text end
    return nil
end

-- Retail and WoW Forever write an age bare and in whole minutes ("16 m ago"); the Classic
-- manifests keep its verb, and the block there its seconds.
local function bareAges() return BBB.FIRST_OPEN == true end

-- The oldest price behind a sum: the line's words ("oldest price: …"), the source and
-- age alone, and when that price was seen: the last two are what two lines are
-- compared by when the block lays them (Block:SetDetail).
local function oldestWords(sums, still)
    if not callable(BBB.CraftOldestText) then return nil, nil, nil end
    local bare = bareAges()
    local ok, text, age, stamp = pcall(BBB.CraftOldestText, BBB, sums, still or bare, bare)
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
-- in the pass shows. Another player's book (`BBB:CraftForeignWindow`) shows nothing of the
-- character's own: on Retail and WoW Forever the block costs the recipe on show, each
-- material as bought, and that is all (`paint.book`).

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
    return result.sale ~= "vendor" and ticks(result.valueFigure)
end

-- A figure's hover words where the product counts at what a vendor pays: said first.
local function outletWords(result, source)
    if type(result) ~= "table" or result.sale ~= "vendor" then return source end
    local vendor = label("CRAFT_FIGURE_TO_VENDOR", "to a vendor")
    if type(source) ~= "string" or source == "" then return vendor end
    return BBB.FormatLabel("CRAFT_FIGURE_BASIS_AGED", "%s · %s", vendor, source)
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

-- Whether the window that is not this character's own is a player's book, linked, the guild's
-- or a guild member's, and not a crafter of the game's.
local function crafterBook()
    if not callable(BBB.CraftForeignRead) then return false end
    local ok, read = pcall(BBB.CraftForeignRead, BBB)
    return ok and type(read) == "string" and not read:find("IsNPCCrafting", 1, true)
end

--- A fresh paint: one memo on the player's basis, one read of whose window this is and
--- of the player's switches over what it draws. The best recipes go with the block, on
--- the clients whose window draws them (Retail and WoW Forever).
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
        -- What this character could make for less is no crafter's cost.
        if paint.book and paint.memo ~= nil then paint.memo.make = false end
    elseif runeforging() then
        paint.foreign = true
    end
    return paint
end

--- Whether this paint draws the recipe rows' figures, and the selected recipe's block:
--- an adapter asks before it works out the money for a part that is switched off.
function Paint:ShowsRows() return self.rows == true end

function Paint:ShowsDetail() return self.detail == true end

--- Whether this paint draws the best recipes under the block.
function Paint:ShowsBest() return self.best == true end

--- What this paint's figures are priced by: "buyout" or "market".
function Paint:Basis() return self.basis end

-- Whether the open window's recipes take no figure at all: another's, and no crafter's book.
local function shut(paint) return paint.off or (paint.foreign and not paint.book) end

--- One recipe record's money for ONE craft (`BBB:CraftMathForRecord`), or nil where
--- the record shows nothing: absent, not learnt, not a craft from a material list, a
--- window that is not this character's, or a paint with both parts switched off.
function Paint:Math(record)
    if shut(self) or self.memo == nil then return nil end
    if not (self.rows or self.detail) then return nil end
    if type(record) ~= "table" or not callable(BBB.CraftMathForRecord) then return nil end
    -- A recipe listed in a crafter's book is the crafter's to make.
    if self.book then record.learned = true end
    local ok, result = pcall(BBB.CraftMathForRecord, BBB, record, self.memo)
    if not ok or type(result) ~= "table" then return nil end
    if not self.ticking and mathTicks(result) then self.ticking = true end
    return result
end

--- Whether this paint's figures may show: some source answered, none that answered
--- earlier has closed since, and the window is this character's own or a crafter's book.
function Paint:Usable()
    if shut(self) or self.memo == nil then return false end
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
    -- The row's hover is filled once on entering and never ticks, so its age is still.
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
--- a point costs (`point`, `vendored` where a vendor's price for the product is taken off it) with
--- the oldest price of the materials it is worked from (`pointSource`). A row with no figure says
--- its chance alone.
function Paint:Row(result, chance)
    local model = self:Cell(result)
    if not self.rows or type(chance) ~= "table" then return model end
    model = model or {}
    model.chance = chance
    if model.tone ~= "profit" and type(result) == "table" and self:Usable()
        and callable(BBB.CraftOverlayPointCost) then
        local source = oldestWords({ parts = result.parts or {} }, true)
        local ok, point, vendored = pcall(BBB.CraftOverlayPointCost, BBB, result, chance.p)
        if ok and type(point) == "number" and type(source) == "string" and source ~= "" then
            model.point, model.vendored, model.pointSource = point, vendored == true, source
            self.drew = true
        end
    end
    return model
end

--- One recipe's line in the best recipes `{ recipeID, name, copper, money, source, go, key }`,
--- or nil: its profit for one craft where that is above nothing, the figure its row draws,
--- in full, and the oldest price behind it in the block's words for the line's hover. A
--- profit with no source words is not handed out, since nothing would name its age. A press
--- of it leads to that recipe (`go`, `key`: `BBB:CraftOverlayGo`), unless the player hid the
--- Crafting section.
function Paint:BestLine(record, result)
    if not self.best or type(record) ~= "table" or type(result) ~= "table" then return nil end
    if type(result.profit) ~= "number" or result.profit <= 0 or not self:Usable() then
        return nil
    end
    -- Never a product nobody lists now, nor a craft cooling: the Recipes tab's own rule.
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

-- The player's word for a basis, in the terms the shopping pane uses for the same two
-- figures.
local function basisWord(basis)
    if basis == "market" then return label("SHOP_MARKET_VALUE", "Market value") end
    return label("SHOP_LOWEST_BUYOUT", "Min buyout")
end

-- Whether a figure was priced by the basis the paint did not ask for: the min buyout of
-- an item with no market value or with a newer scan of the player's, or the reverse. Never a merchant's price or a made one,
-- and never on a client that offers no choice of basis.
local function otherBasis(paint, figure)
    return BBB.FIRST_OPEN == true and type(figure) == "table" and figure.basis ~= "vendor"
        and figure.basis ~= "made" and figure.basis ~= paint.basis
end

-- A figure's source and age, led by its basis where it is the other one.
local function sourceWords(paint, figure)
    local bare = bareAges()
    local words = figureWords(BBB.CraftFigureText, figure, bare, bare)
    if not otherBasis(paint, figure) then return words end
    local word = basisWord(figure.basis)
    if words == nil then return word end
    return BBB.FormatLabel("CRAFT_FIGURE_BASIS_AGED", "%s · %s", word, words)
end

-- The items of `record` whose slot takes quality tiers (Retail): their figure is the
-- cheapest priced tier's, which the game's own row need not show.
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

-- The recipe's materials as the breakdown shows them, in the cost's own order: each
-- `{ itemId, pricedId, qty, name, label, money, each, copper, source, stamp, aged, tiered }`,
-- or `missing` with "no price" for its money. `money` is the cost of what one craft
-- takes; `each` the price of one where the craft takes more than one, with what priced it
-- where that is a merchant or the other basis (those words alone for a single one, whose
-- price is its cost); `label` the same as one line's words; `aged` whether the figure's
-- own source and age can be stated; `tiered` a slot priced at its cheapest quality.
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

-- Whether the player may switch the basis from the window: the Settings entry is offered.
local function basisOffered()
    if not callable(BBB.PreferenceUsable) then return false end
    local ok, usable = pcall(BBB.PreferenceUsable, BBB, "craft.market")
    return ok and usable == true
end

--- The selected recipe's block `{ title, lines }`; each line is a figure (`kind` cost,
--- value, cut, profit or loss, with `money`, `source`, `age`, `stamp`), a missing price
--- (`missing = true`, never a zero) or a `note`; nil where the recipe shows nothing or
--- the block is switched off. The verdict comes first: the legacy pane is 176 tall, so
--- it must sit above the fold. On Retail and WoW Forever a block with figures also carries
--- `basis`, the materials as `parts` (`partModels`; an adapter draws them beside the
--- game's own rows where the cost is whole, `costed`, or asks `PartLines` for them as
--- lines), `control`, whether the basis switch is offered, and `shop`, the press under the
--- cost (`BBB:CraftOverlayShop`). In a crafter's book the block is the cost and its age.
function Paint:Detail(record, result)
    if shut(self) or not self.detail then return nil end
    if type(record) ~= "table" or (record.learned ~= true and not self.book)
        or record.produces == "none" then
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
            -- What a vendor pays has no source to date and no cut.
            lines[#lines + 1] = figureLine("value", valueLabel, result.vendor,
                label("CRAFT_FIGURE_TO_VENDOR", "to a vendor"))
        elseif type(result.value) == "number" then
            lines[#lines + 1] = figureLine("value", valueLabel, result.value,
                sourceWords(self, result.valueFigure), nil, nil,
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
    -- Why the cost stands alone, which a crafter's book never asks.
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
        -- Whether the cost line names the oldest of the materials' prices and each
        -- material's own source and age can be stated: only then may an adapter draw
        -- them as bare figures beside the game's own rows, their hover naming each one's.
        detail.costed = costAged
        for _, part in ipairs(detail.parts) do
            if not part.missing and not part.aged then detail.costed = false end
        end
        detail.control = not self.book and basisOffered()
        -- The verdict's own age is one the cost and the sale under it name.
        local first, named = lines[1], costAged
        for _, line in ipairs(lines) do
            if line.kind == "value" and (line.source or "") == "" then named = false end
        end
        if first ~= nil and (first.kind == "profit" or first.kind == "loss") then first.below = named end
        if not self.book and callable(BBB.CraftOverlayShop) then
            local ok, shop = pcall(BBB.CraftOverlayShop, BBB, record)
            if ok and type(shop) == "table" then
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

--- List `detail`'s materials as lines of the block, under its cost line, each naming its
--- own source and age: for a window whose own material rows have no room beside them.
--- Once per detail; answers it.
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
            -- A figure whose own age cannot be stated says so, never nothing.
            local unknown = label("TOOLTIP_FOREVER_ITEM_AGE_UNKNOWN", "age unknown")
            source = source and (source .. BBB.JoinSeparator() .. unknown) or unknown
        end
        table.insert(detail.lines, at + offset, { kind = "part", label = part.label,
            item = part.itemId,
            copper = part.copper, money = part.money, missing = part.missing,
            source = source, age = source, stamp = part.stamp,
            tone = part.missing and "muted" or "value", indent = true })
        -- A listed material's figure is a figure drawn: the keepers are armed for it
        -- where the block's own lines carry none (an unpriced material, nothing to sell).
        if part.copper ~= nil then self.drew = true end
    end
    detail.partLines = true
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

-- What a row's cell may say, the fullest first, each `{ words, whether the figure is in them }`: the
-- chance of a skill point before the figure, the figure alone, and the chance alone where the row has
-- no figure or its figure is a cost, whose word a long name leaves no room for.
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

--- Show `model` (a `paint:Cell` answer, and in its `chance` a `Teach:Chance` one) or clear the
--- cell for nil. With `room`, words that do not fit are not shown rather than drawn over the
--- game's: the chance leaves first. Answers whether the figure shows.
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
                -- The frame takes its figure's width, so the cell covers exactly the words it
                -- draws: a right-justified text on a 1-wide frame would hang outside it.
                call(self.frame, "SetWidth", math.max(1, math.ceil(needed)))
                call(self.frame, "Show")
                return words[2]
            end
        end
    end
    self:Clear()
    return false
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
-- over the game's words; the row's hover says it instead. Where a craft can still win a skill
-- point the hover names its chance, drawn or not, and what a point costs unless the craft earns.
-- With the block switched off, the hover of a row whose figure is drawn says it too, since nothing
-- else names its source and age. Each adapter hooks its own rows once and hands their hover here;
-- the figure is kept in a weak table and the switches are read at hover time.

local hoverFigures = setmetatable({}, { __mode = "k" })

local function gameTooltip()
    local tip = rawget(_G, "GameTooltip")
    return type(tip) == "table" and tip or nil
end

-- Whether the tooltip is up for `frame` or for a region of its own: the game opens a row's on
-- the name it cut, and what a row adds goes under that name, never in its place. One whose owner
-- the client will not name is nobody's here.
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

-- What a row's hover says, `{ word, figure, r, g, b }` a line, and the oldest price behind the money in
-- it: the figure the row does not draw (or the block would name), the chance of a skill point, and
-- what a point costs.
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
        out[#out + 1] = { model.vendored
            and label("CRAFT_OVERLAY_POINT_COST_VENDORED", "Cost per skill point after vendoring")
            or label("CRAFT_OVERLAY_POINT_COST", "Cost per skill point"), fullMoney(model.point) or "", r, g, b }
        source = source or model.pointSource
    end
    return out, source
end

--- A game row's hover began: add what its row does not say, and under it the source and age
--- behind the figures. A figure with no source words is not shown: off the row cell, every
--- figure names them. Nothing while the rows are switched off.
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
    -- The item tooltip's own register: the branded label in the game's gold, with the
    -- figure's word as the block's headline names it (a cost names itself), the figure in
    -- its hue, the source and age in the source line's ink.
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

--- A game row's hover ended: take down a tooltip the figure opened.
function BBB:CraftOverlayRowLeave(frame)
    local held = type(frame) == "table" and hoverFigures[frame] or nil
    if held == nil or not held.said then return end
    held.said = false
    local tip = gameTooltip()
    local okOwned, owned = call(tip, "IsOwned", frame)
    if okOwned and BBB.PlainValue(owned) == true then call(tip, "Hide") end
end

--- Say `model` (a `paint:Cell` answer, or a `paint:Row` one with its `chance` and `point`) on the
--- game row `frame`'s own hover (`CraftOverlayRowEnter`), or nothing for nil. `drawn` is true
--- where the row's cell shows the figure, which its hover then says only while the block is
--- switched off.
function BBB:CraftOverlayRowHover(frame, model, drawn)
    if type(frame) ~= "table" then return false end
    hoverFigures[frame] = type(model) == "table" and { model = model, drawn = drawn == true } or nil
    return true
end

-- A material's cell ──────────────────────────────────────────────────────────
-- One material's cost beside its row of the game's own list: what one craft takes of it
-- over the price of one, right-aligned in an addon frame parented to that row. Its hover
-- names the item priced and that figure's own source and age.

-- Two lines of the small face, a hair inside the frame on each side so neither line's box
-- stands outside it.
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
    -- The game's row shows the quality the player allocated; the figure is the cheapest.
    if model.tiered then
        call(tip, "AddLine", label("CRAFT_OVERLAY_CHEAPEST_TIER",
            "Cost uses the cheapest quality of each material."), r, g, b, true)
    end
    call(tip, "Show")
    cell.said = true
end

-- Whether the shared tooltip is `frame`'s now, asked either way a tooltip answers it; an
-- answer the client hands back as a secret is not `frame`'s, so leaving hides nothing.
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

--- Give the cell `model` (one of a `paint:Detail` answer's `parts`), or clear it for
--- nil; answers the width its words need, 0 with none. `Place` shows it.
function Part:SetPart(model)
    if type(model) ~= "table" or type(model.money) ~= "string" then
        self:Clear()
        return 0
    end
    call(self.value, "SetText", model.money)
    paintTone(self.value, model.missing and "muted" or "value")
    call(self.each, "SetText", model.each or "")
    paintTone(self.each, "source")
    -- One line alone stands level with the row's name; two share the cell's height.
    call(self.value, "ClearAllPoints")
    if (model.each or "") == "" then
        call(self.value, "SetPoint", "RIGHT", self.frame, "RIGHT", 0, 0)
    else
        call(self.value, "SetPoint", "TOPRIGHT", self.frame, "TOPRIGHT", 0, -PART.INSET)
    end
    self.model = model
    return math.ceil(math.max(stringWidth(self.value), stringWidth(self.each)))
end

--- Take `model` in place of one that draws the same words: nothing is written or measured,
--- and an open hover, which says the age it was opened with, says the new one.
function Part:Refresh(model)
    local held = self.model
    if type(model) ~= "table" or held == nil then return end
    self.model = model
    if self.said and (held.source ~= model.source or held.name ~= model.name) then
        self:Rehover()
    end
end

--- Fill the cell's open hover again from the model it holds now.
function Part:Rehover()
    if tipOwnedBy(gameTooltip(), self.frame) then pcall(partEnter, self.frame) end
end

--- Stand the cell `gap` right of `anchor`, `width` wide, level with its middle.
function Part:Place(anchor, gap, width)
    call(self.frame, "ClearAllPoints")
    call(self.frame, "SetPoint", "LEFT", anchor or self.host, "RIGHT", tonumber(gap) or 0, 0)
    call(self.frame, "SetSize", math.max(1, tonumber(width) or 1), PART.HEIGHT)
    call(self.frame, "Show")
end

--- Clear and hide.
function Part:Clear()
    if self.said then partLeave(self.frame) end
    call(self.value, "SetText", "")
    call(self.each, "SetText", "")
    call(self.frame, "Hide")
    self.model = nil
end

--- The height a placed cell takes.
function Part:Height() return PART.HEIGHT end

--- One material's cell for the game's material row `host`, one per host: an addon frame
--- parented to it. Methods: SetPart, Place, Clear, Height.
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
    -- The pointer's motion alone: a click falls through to the game's own row.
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

-- The detail block ───────────────────────────────────────────────────────────

local BLOCK = {
    WIDTH = 280, TITLE = 16, LINE = 14, SOURCE = 12, INDENT = 10, GAP = 6, SLOTS = 24, COG = 20,
    -- How far a source line rises into its figure's line, so it reads as that figure's.
    LIFT = 2,
}

-- The basis switch at the block's foot: two choices of the block's own, each a press as
-- wide as its tickbox and its words (so the words take the click with no hit rectangle to
-- trust), the box in the game's check art, one ticked. A press goes through the Settings
-- registry, whose apply repaints the window; the boxes show the setting, never their own
-- last click.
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

-- A listed material's line answers the pointer with that material's tooltip, over its
-- label: the block names the material itself there, away from the game's own row.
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

-- Lay one figure line at `y` (negative, from the top): label left, money right, the source
-- under the label unless `bare`. `row` is the headline form, laid beside the title; with
-- `row.aged`, the label carries the source line's own words where both fit, and no source
-- line follows. `press` is the width of a press at the source row's right end: the row then
-- stands whether or not there is a source, whose lead-in gives way to it. Answers the height
-- it took, and whether the source rode in the label.
local function layFigure(block, slot, line, y, bare, row, press)
    local width = block.width
    -- A material's line stands in from the cost it is part of.
    local inset = line.indent and BLOCK.INDENT or 0
    local left = row and row.left or inset
    local drop = row and row.drop or 0
    call(slot.value, "SetText", line.money or "")
    paintTone(slot.value, line.tone)
    call(slot.value, "ClearAllPoints")
    call(slot.value, "SetPoint", "TOPRIGHT", block.frame, "TOPRIGHT", 0, y - drop)
    call(slot.value, "Show")
    local valueWidth = stringWidth(slot.value)
    -- The cog after the name stands only where the verdict keeps its words whole.
    if row and block.cog then
        call(slot.label, "SetText", line.label or "")
        local fits = left + BLOCK.COG + stringWidth(slot.label) + BLOCK.GAP + valueWidth <= width
        call(block.cog, fits and "Show" or "Hide")
        if fits then left = left + BLOCK.COG end
    end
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
        local room = width - BLOCK.INDENT - inset - (press and press + BLOCK.GAP or 0)
        call(slot.source, "SetText", line.source)
        if press and type(line.age) == "string" and stringWidth(slot.source) > room then
            call(slot.source, "SetText", line.age)
        end
        paintTone(slot.source, "source")
        put(slot.source, block.frame, BLOCK.INDENT + inset, y - lineHeight + BLOCK.LIFT, room)
        -- As tall as it folds to, and never under the one line it always had.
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
    -- Wrapped GameFont text can draw a pixel below its reported height.
    return height > BLOCK.LINE and height + 1 or BLOCK.LINE
end

-- A small press of the block's own, words on a faint ground: what stands beside a line of the
-- block, where a button of the game's would take two. `onClick` hears it. The ground reaches PAD
-- past its words on either side and RISE over them.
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

-- The press's width round `words`, written and measured once each time they change.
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

-- The press under the cost, and the amount box it turns into: the number the recipe is queued
-- at, marked, so a figure typed over it replaces it. Enter takes it, Escape, a click elsewhere
-- and another recipe leave it. It holds the keyboard only while it is open.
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
    control.open = shop.key
    -- The queue's number now, not the last paint's: Enter on it leaves the queue as it is.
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
    local shop = control.shop
    local ok, text = call(control.box, "GetText")
    local count = ok and tonumber(text) or nil
    if shop == nil or count == nil then return shopClose(control) end
    local okSet, done, why = pcall(shop.set, count)
    if okSet and done == true then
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

-- The width the press under the cost takes for `shop`, or nil with none to lay. A box open for
-- another recipe closes; one open for this recipe is left as it is, what was typed with it.
local function shopWidth(block, shop)
    local control = shop ~= nil and shopControl(block) or block.shop or nil
    if not control then return nil end
    if shop == nil or (control.open and control.open ~= shop.key) then shopClose(control) end
    control.shop = shop
    if shop == nil then
        shopHush(control)
        call(control.press.frame, "Hide")
        control.at = nil
        return nil
    end
    return math.max(control.open and SHOP.BOX or 0, pressWords(control.press, shop.words))
end

-- Stand the press, and the box it turns into, at the right end of the row at `y`.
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

-- The block's switch, built on first need: `{ lead, options }`; nil where the client
-- cannot build it.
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

-- Lay the switch at `y` with `basis` ticked: its lead-in and both choices on one row
-- where they fit, the choices alone where the lead-in does not, else a choice a row.
-- Answers the height it took.
local function layBasis(block, basis, y)
    local control = basisControl(block)
    if control == nil then return 0 end
    -- Laid as it stands (the same choice, place and words): a tick lays nothing again.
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

--- Show `detail` (a `paint:Detail` answer), or hide for nil; answers the height taken.
--- The verdict sits on the title's own row. One source line per run of one age: a figure
--- whose age (and price stamp, where both have one) matches the last laid source line lays
--- none, so every figure's age is named and none is read as another figure's; a verdict whose
--- age the lines under it name (`below`) lays none either. There is no shorter form: a block
--- with no room moves (the adapter's placement) rather than drop a figure's source and age,
--- which only the recipe rows may leave to the block. The press a detail offers (`shop`)
--- stands at the right end of the cost's source row.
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
            -- `ageInHeadline` (the legacy pane, whose fold can cut the line under the
            -- verdict): the verdict names its age on its own row where both fit.
            height = layFigure(self, slot, line, y, line.below == true, {
                left = math.ceil(stringWidth(self.title)) + BLOCK.GAP,
                drop = BLOCK.TITLE - BLOCK.LINE, height = BLOCK.TITLE,
                aged = self.ageInHeadline == true })
        elseif line.kind == "cost" and press ~= nil then
            -- Its words level with the source's.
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

--- Clear and hide.
function Block:Clear()
    call(self.title, "SetText", "")
    for _, slot in ipairs(self.slots) do hideSlot(slot) end
    shopWidth(self, nil)
    hideBasis(self)
    call(self.frame, "Hide")
    self.height = 0
    self.detail = nil
end

--- The height the block takes now, 0 hidden.
function Block:Height() return self.height or 0 end

--- The selected recipe's block: an addon frame parented to `host` with a title and a
--- pool of figure lines, one per host. `opts`: width, anchor, point, relativePoint, x, y,
--- fonts, ageInHeadline, `switch`, whether the block lays the basis switch a detail offers,
--- and `settings`, whether the cog that opens its settings stands after its name. Methods:
--- Place, SetDetail, Height, Clear.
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

-- The strip ──────────────────────────────────────────────────────────────────
-- Under the selected recipe's block, one order whatever stands there: a heading with the recipes
-- left to learn at its right end, then the craft that comes next, then up to three of the open
-- profession's recipes, best first, each its name and the profit its own row draws, in full. A
-- line that is a press (`onPick`) has the small presses' ground behind its name, a unit clear of the
-- next one's; its hover names the oldest price behind its figure, as a row's does, and whatever of
-- it was cut.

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
    -- A line with no figure to date that shows all its words has nothing left to say.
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

-- One line of the strip, built on first need: nil where the client cannot build it.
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

--- The height the heading and `count` lines take.
function Strip:Height(count)
    return BEST.GAP + BEST.TITLE + (tonumber(count) or 0) * BEST.LINE
end

-- What a line's right end holds: its figure, else where the craft comes from.
local function rightWords(model) return model.money or model.note or "" end

-- Write a line's words where they changed, and measure them.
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

-- What a line's words need where it may run `most` wide: a name with no room there beside what its
-- craft asks, or where it comes from, keeps the line alone, and else gives way to the figure, which
-- is never cut.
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

-- The heading's row: what heads the lines, where there are any, and the recipes left to learn at
-- its right end where both fit. Answers whether it drew anything.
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

--- Lay `lines` (`paint:BestLine` answers and the crafts `BBB:CraftOverlayLeads` names, each
--- `{ name, money or note, source?, go?, key }`, a press where it has a `go`) under the heading,
--- `learn` (`{ text, go, key }`) at its right end. `room` is what the adapter measured: `width`,
--- which every row of the strip has clear, so their right ends stand in one column, and `reach[i]`,
--- how far line i may run on past it where its words need more. Words that did not change are not
--- written again. Answers the height taken, 0 with nothing laid.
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
        -- An open hover, filled from the line it was opened on, says the line's new words.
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

--- Stand the strip under `anchor`, `x` in from its left edge and `y` from its bottom.
function Strip:Place(anchor, x, y)
    call(self.frame, "ClearAllPoints")
    call(self.frame, "SetPoint", "TOPLEFT", anchor or self.host, "BOTTOMLEFT",
        tonumber(x) or 0, tonumber(y) or 0)
end

--- Clear and hide.
function Strip:Clear()
    for _, line in ipairs(self.lines) do
        if line then hideLine(line) end
    end
    if self.learn then call(self.learn.frame, "Hide") end
    call(self.frame, "Hide")
    self.height = 0
end

--- Whether the strip shows anything.
function Strip:Shown() return (self.height or 0) > 0 end

--- The strip under a block: an addon frame parented to `host` with a heading and a pool of
--- lines, one per host. `opts.onPick(model)` hears a press of a line or of the recipes left to
--- learn, with the model it was laid from. Methods: Height, SetLines, Place, Clear, Shown.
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
--- its painting (Preferences.lua, after a switch over the overlay changed); `part` "form"
--- leaves the recipe rows as they are where a window parts the two. Safe with no window open
--- and in combat: a paint touches only the addon's own frames.
function BBB:CraftOverlayRepaint(part)
    for _, id in ipairs(order) do
        local adapter = adapters[id]
        if callable(adapter.repaint) and next(installed[id]) ~= nil then
            pcall(adapter.repaint, adapter, part)
        end
    end
end

local namesDue = false

--- The client answered an item name a figure's words were waiting on: one repaint for the
--- whole burst, a frame on.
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
