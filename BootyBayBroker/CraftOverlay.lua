-- CraftOverlay.lua — cost, sell value, auction-house cut and profit drawn INSIDE the
-- game's own profession windows, on every flavor: the shared core the two window
-- adapters build on.
--
-- WHY IT EXISTS (owner 2026-09-26, playing WoW Forever): "it should show profit/cost
-- etc in the actual blizzard price menus for each game version themselves and note
-- that each game version the proffesions etc are different". Three windows answer
-- that across the flavors, and each has its own adapter file:
--
--   * CraftOverlayClassic.lua — the legacy TradeSkillFrame (Classic Era, TBC and MoP
--     Classic, each its own variant) and the separate CraftFrame the oldest clients
--     open for Enchanting;
--   * CraftOverlayModern.lua — the ProfessionsFrame Retail and WoW Forever share.
--
-- This file is everything the two share: whether a paint may draw figures, the
-- arithmetic for one recipe, the words and money strings, the addon-owned widgets
-- the figures are drawn in, keeping them honest while shown, noticing when Blizzard's
-- load-on-demand window code arrives, and the WoW Forever capture nudge.
--
-- PRICES, AND THE FENCE. This file names no price reader: every figure is
-- CraftQueue.lua's (`BBB:CraftMathForRecord` over `BBB:CraftRowMath`, the crafting
-- menu's own arithmetic), which reads prices at the QUOTE tier under the owner's value
-- rule, the delivery windows, the scan-fresh source, Forever's continuous path and the
-- kill switch — exactly Crafting.lua's standing (tests/support/price_fence.lua keeps
-- this file, and both adapters, off its allowlist). A price is shown only for a recipe
-- the window is showing, and every figure names its source and age.
--
-- READ-ONLY TOWARD BLIZZARD, the taint rule the adapters inherit: the game's Create
-- button must run CraftRecipe / DoTradeSkill from untainted code, so nothing here
-- replaces a Blizzard global or method, writes a field onto a Blizzard frame or data
-- table, moves a Blizzard panel or calls a Blizzard mutator. The overlay's objects are
-- the addon's own frames, PARENTED to a Blizzard region and held in weak-keyed tables
-- here — never stored on the region.
--
-- THE CONTRACT THE ADAPTERS BUILD AGAINST:
--
--   registry     BBB:CraftOverlayRegister(adapter) -> true | false, reason
--                  adapter = { id = "classic" | "modern" | ..., addons = { "<Blizzard
--                  addon name>", ... }, install = function(adapter, addonName) ->
--                  true once that addon's hooks are in, capture? = the same shape,
--                  the hooks that keep the crafting menu's index filling with the
--                  release lever off (below) }
--                BBB:InitCraftOverlay()            the watcher + the first sweep (Core)
--                BBB:CraftOverlaySweep(addonName?) re-offer every loaded watched addon
--                BBB:CraftOverlayInstalled(id, addonName) -> bool
--                BBB:CraftOverlayAddonLoaded(addonName) -> bool
--   one recipe   BBB:CraftReadRecipe(family, ref)  CraftSchematics.lua (the record)
--                BBB:CraftMathForRecord(record, memo) CraftQueue.lua (its money)
--   a paint      local paint = BBB:CraftOverlayPaint()
--                paint:Math(record) -> math | nil     every row FIRST
--                paint:Usable() -> bool               then the verdict
--                paint:Cell(math) -> { text, tone, copper } | nil
--                paint:Detail(record, math) -> { title, lines } | nil
--                paint:Ticks() / paint:Drew() -> bool
--                paint:Finish(owner, repaint)         retraction + the 1 s tick
--   words        BBB:CraftOverlayCompactMoney(copper) -> string | nil
--                BBB:CraftOverlayNoFiguresText(cause?) -> string
--   widgets      BBB:CraftOverlayRowCell(host, opts) -> cell
--                BBB:CraftOverlayDetailBlock(host, opts) -> block
--                  block:SetDetail(detail, { compact = true }?) -> height
--                BBB:CraftOverlayOwner(host) -> an invisible addon frame under host
--   keeping      BBB:CraftOverlayArm(owner, repaint, drew, ticking)
--                BBB:CraftOverlayStandDown(owner)
--   capture      BBB:CraftKnownNudge() -> bool
--
-- LOAD POSITION: after CraftQueue.lua, whose figures this file renders, on all four
-- manifests and unannotated — every symbol either reads from the other resolves at
-- CALL time, and each adapter decides by feature detection whether its window exists
-- on the client it loads on. Every label resolves at call time, which is what makes
-- the far side of Locales\enUS.lua safe.

local ADDON_NAME, BBB = ...

local label = BBB.LocaleLabel

BBB.UI = BBB.UI or {}
local UI = BBB.UI

-- The release lever, and deliberately not a player toggle: the overlay rides the same
-- entitlement and kill switch as the tooltip (`IN_GAME_PRICE_DELIVERY_ENABLED`), and
-- the owner ruled out a new `/bbb` switch. False paints nothing and installs none of
-- the hooks that paint — but it keeps an adapter's CAPTURE hooks (the registry's
-- `capture`), because on WoW Forever those are what fill the crafting menu's recipe
-- index, and pulling the overlay must not bring back "Crafting doesnt show at all".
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

-- A FontString's WHOLE string width, through the kit's one measure (UI.TextWidth)
-- where it is loaded. A modern client answers GetStringWidth with the width a region
-- was CUT to once it has been given one, so a region sized to its text measured its
-- old text ever after; the kit reads GetUnboundedStringWidth first. The region's own
-- read is the fallback on a build without the kit. 0 for no text.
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
-- figures read as part of the window they sit in rather than as the addon's panel.
local FONT = {
    value = "GameFontHighlightSmall",
    label = "GameFontNormalSmall",
    source = "GameFontDisableSmall",
    title = "GameFontNormal",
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
}

local function paintTone(text, tone)
    local color = TONES[tone] or TONES.value
    call(text, "SetTextColor", color[1], color[2], color[3])
end

-- ── Words ───────────────────────────────────────────────────────────────────

local COIN = "|TInterface\\MoneyFrame\\UI-%sIcon:0:0:2:0|t"
local MAX_COPPER = 2 ^ 52

-- One amount as ONE denomination, rounded to the nearest, for a row cell that has
-- room for a figure and not a sentence: 12g 49s 99c is "12g", 99s 60c is "1g". The
-- detail block beside it carries the exact amount, so the cell is the at-a-glance
-- reading and never the only one.
local function compactMoney(copper)
    local n = tonumber(copper)
    if n == nil or n ~= n or n < 0 or n >= MAX_COPPER then return nil end
    n = math.floor(n)
    local units, denomination
    if n >= 10000 then
        units, denomination = math.floor((n + 5000) / 10000), "Gold"
    elseif n >= 100 then
        units, denomination = math.floor((n + 50) / 100), "Silver"
        if units >= 100 then units, denomination = 1, "Gold" end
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

--- One amount in a single rounded denomination with its coin ("12g" with the gold
--- coin), or nil for anything that is not a plausible amount.
function BBB:CraftOverlayCompactMoney(copper)
    return compactMoney(copper)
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
--- prices at all, a client priced only by what arrives, or one a scan can price.
function BBB:CraftOverlayNoFiguresText(cause)
    if cause == nil and callable(self.CraftNoFiguresCause) then
        local ok, word = pcall(self.CraftNoFiguresCause, self)
        if ok then cause = word end
    end
    if cause == "off" then
        return label("CRAFT_OVERLAY_NO_PRICES_OFF", "Prices are switched off in the addon.")
    elseif cause == "no_pool" then
        return label("CRAFT_OVERLAY_NO_PRICES_NO_POOL", "This realm has no market prices.")
    elseif cause == "no_scan" then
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
--
-- ONE MEMO PER PAINT, and the figures stand or fall together: CraftQueue.lua's rule,
-- which is Bags.lua's. A window pass reads every visible row through one memo, so a
-- material five rows share is read once; and if a source that was open at the first
-- read has closed by a later one, NO figure in the pass may show. So an adapter works
-- in two phases — every row's `Math` first, then the texts — and a text asked for
-- before the last read is still decided by the verdict at the moment it is asked.
--
-- ANOTHER PLAYER'S BOOK SHOWS NOTHING. A linked profession, a guild's view and a
-- crafting-order window list recipes this character may not know and may not be
-- able to make; the pass reads that once (`BBB:CraftForeignWindow`) and every row
-- and detail answers nil under it.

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

-- A Death Knight's Runeforging opens in the same modern window, and Blizzard draws it
-- as its own condensed mode beside crafting orders (`compact` in
-- ProfessionsCraftingPageMixin, live branch): a rune applied to a weapon, with no
-- material list or product the block could price. The overlay stands down there.
local function runeforging()
    local api = rawget(_G, "C_TradeSkillUI")
    local fn = type(api) == "table" and rawget(api, "IsRuneforging") or nil
    if not callable(fn) then return false end
    local ok, answer = pcall(fn)
    return ok and (answer == true or answer == 1)
end

--- A fresh paint: one memo, one read of whose window this is.
function BBB:CraftOverlayPaint()
    local paint = setmetatable({ foreign = false, ticking = false, drew = false,
        off = overlayOff() }, Paint)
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

--- One recipe record's money for ONE craft (`BBB:CraftMathForRecord`), or nil where
--- the record shows nothing: absent, not learnt, not a craft from a material list, or
--- a window that is not this character's.
function Paint:Math(record)
    if self.off or self.foreign or self.memo == nil then return nil end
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

--- A recipe row's compact figure: `{ text, tone, copper }` with tone "profit",
--- "loss" or "cost", or nil where the row shows none. The profit where there is one;
--- the cost for a recipe that makes nothing to sell (an enchant) or whose product the
--- game did not name; nothing for a recipe whose profit is unknown, because a cost
--- shown where a profit belongs would read as one.
---
--- NO SOURCE, NO AGE, deliberately — the one carve-out from "every figure names its
--- source and age", recorded in CLAUDE.md's product invariants: a row has room for a
--- figure and not a sentence, so the cell is an at-a-glance reading of a recipe the
--- player can select, and the selected recipe's block names the source and age of
--- every figure behind it.
function Paint:Cell(result)
    if type(result) ~= "table" or not self:Usable() then return nil end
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
    self.drew = true
    return { text = text, tone = tone, copper = copper }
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

--- The selected recipe's block: `{ title, lines }`, each line one of
---   { kind = "cost" | "value" | "cut" | "profit" | "loss", label, copper, money,
---     source?, age?, stamp?, tone }        a figure, `money` the exact coin string
---   { kind = "cost" | "value", label, money, missing = true, tone = "muted" }
---                                          "no price for <item>", never a zero
---   { kind = "note", text, tone = "muted" } one sentence
--- or nil where the recipe shows nothing (absent, not learnt, not a craft from a
--- material list, another player's window, or nothing to price at all: no material
--- read and no product named). With no usable figure the block is the one sentence
--- that says why.
---
--- THE VERDICT FIRST: profit (or loss), then the cost, the sale and the cut it is
--- worked from. The legacy windows hang the block under the reagents in a detail pane
--- 176 tall, so the line a player opened it for has to be the one above the fold.
function Paint:Detail(record, result)
    if self.off or self.foreign then return nil end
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

    local costLabel = label("CRAFT_FIGURE_COST", "Cost to make")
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

--- Keep what this paint drew honest while `owner` (an addon frame — a block's, or
--- `BBB:CraftOverlayOwner`'s) is shown: the shared retraction at the open window's
--- end, and the 1 s refresh where a figure's age ticks. `repaint` redraws the surface
--- and calls Finish again.
function Paint:Finish(owner, repaint)
    return BBB:CraftOverlayArm(owner, repaint, self:Drew(), self:Ticks())
end

-- ── Keeping figures honest while shown ──────────────────────────────────────
--
-- Two mechanisms, both scoped to an addon-owned OWNER frame, never a Blizzard one:
--
--   * THE RETRACTION (UI.ArmPriceRetraction, Widgets.lua): one repaint at the moment
--     the earliest open window ends, stood down on the owner's hide — Crafting.lua's
--     `armRetraction` pattern, unchanged.
--   * THE 1 S TICK for WoW Forever's continuous source, whose ages count seconds and
--     which has no end to retract at. A private child frame's OnUpdate, which the
--     client runs only while it is visible, repaints once a second while the owner
--     is; a paint that shows no ticking figure stands it down.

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
    if type(owner) ~= "table" then return false end
    local armed = false
    if drew and callable(repaint) then
        if callable(UI.ArmPriceRetraction) then
            local ok, answer = pcall(UI.ArmPriceRetraction, owner, repaint)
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

--- Whether `owner`'s 1 s tick is running.
function BBB:CraftOverlayTicking(owner)
    local state = tickers[owner]
    return state ~= nil and state.armed == true
end

-- ── Widgets ─────────────────────────────────────────────────────────────────
--
-- The addon's own frames, each PARENTED to the Blizzard region it decorates, so they
-- show, hide and scroll with it — and each held HERE, weak-keyed by that region, so
-- nothing is ever written onto a Blizzard frame. A region the client recycles (a
-- pooled recipe row) keeps its one cell, and the adapter re-derives what it shows on
-- every paint. A factory that could not build answers nil, once and for the session.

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

--- Show `model` (a `paint:Cell` answer) or clear the cell for nil. With `room`, the
--- figure shows only where it fits: a row whose own text leaves less room than the
--- figure needs shows no figure rather than one over the game's words. Answers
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

--- A recipe row's figure cell: an addon frame parented to `host` (the row), holding
--- one right-justified, single-line FontString. One per host, built on first ask.
---   opts = { anchor = <region the cell's right edge sits against, default host>,
---            point = "RIGHT", relativePoint = "RIGHT", x = -4, y = 0, height = 14,
---            font = <a font template, default GameFontHighlightSmall> }
--- The cell answers :Place(anchor, point, relativePoint, x, y), :SetFigure(model,
--- room), :NeededWidth(), :Clear(), :Shown(); `cell.frame` and `cell.text` are its
--- two regions.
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
    -- WRAPPED: a source is the tooltip's own sentence, and the scan-fresh wording at a
    -- two-digit age ("oldest price: from your scan · last scanned 40 m 0 s ago") runs
    -- past the modern block's 240 in English and every translation past the legacy
    -- block's 270 — cut to "…", it lost the "ago" or the whole age. It folds under its
    -- figure instead, and the line takes the height it measures (`layFigure`).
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

-- Lay one figure line at `y` (negative, from the top): the label left, the money
-- right, and the source under the label unless `bare`. Answers the height it took.
-- `row` is the headline form (below): the label starts `row.left` in, beside the
-- title, the label and money sit `row.drop` down to share the title's line, and the
-- row is `row.height` tall.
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
    call(slot.label, "SetText", line.label or "")
    put(slot.label, block.frame, left, y - drop, labelWidth)
    local lineHeight = row and row.height or BLOCK.LINE
    local height = lineHeight
    if not bare and type(line.source) == "string" and line.source ~= "" then
        call(slot.source, "SetText", line.source)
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
    return height
end

local function layNote(block, slot, line, y)
    call(slot.note, "SetText", line.text or "")
    paintTone(slot.note, line.tone)
    put(slot.note, block.frame, 0, y, block.width)
    for _, key in ipairs({ "label", "value", "source" }) do call(slot[key], "Hide") end
    return textHeight(slot.note, BLOCK.LINE)
end

--- Show `detail` (a `paint:Detail` answer), or hide the block for nil. Answers the
--- height the block now takes (0 hidden), which an adapter hosting it in a scroll
--- child needs.
---
--- THE HEADLINE: a block that opens on its verdict (profit or loss) draws that line
--- ON the title's own row — "BootyBayBroker · Profit ....... 4g 28s 30c" — with its
--- age under it. The legacy detail pane is 176 tall and the block hangs under the
--- reagents, so the title row is often the last one above the fold; the figure the
--- player opened the block for has to be on it.
---
--- ONE SOURCE LINE PER RUN OF ONE AGE (crafting-9). A figure whose source and age are
--- those of the source line last laid above it lays no line of its own: on a delivered
--- price the cost, the sale and the profit all read "updated 30 m ago", and the block
--- said it three times between its four figures. Compared on the source and age alone
--- (`line.age`), so "oldest price: updated 30 m ago" and "updated 30 m ago" are one
--- age. Compared with the LAST line laid, never with every line above: a reader takes
--- an age line to belong to the figures down to the next one, so a sale whose age the
--- verdict named two lines up, under a cost of another age, read as the cost's
--- (fresher) age. It lays its own line there. Figures with distinct ages (WoW Forever's
--- continuous prices, each from its own scan) keep each its own, so the block still
--- names the source and age of every figure. Re-decided on every lay, which a ticking
--- age repaints each second.
---
--- ONE AGE IS ONE MOMENT, NOT ONE SPELLING (production-4). Where both lines carry the
--- stamp of the price behind them (`line.stamp`, `BBB:CraftFigureStamp`), equal words
--- are one age only when the stamps are equal too. Past an hour Forever's ticking age
--- drops its seconds ("1 h 1 m"), so a sale seen 40 s after the oldest material read
--- the same as it for part of every minute and not for the rest: re-laid each second,
--- the sale's line came and went and the cut line under it jumped twice a minute.
--- Two figures from different scans now keep a line each at every tick, which is
--- stable and names both. A line with no stamp is compared by its words alone.
---
--- `opts.compact` lays the same lines with ONE source line: the first figure's that
--- has one — with the verdict first, the profit's, which names the OLDEST price behind
--- every figure in the block, so no figure is shown older than what the block says.
--- For a form with room for the lines and not for every age under them (WoW
--- Forever's narrow form below four materials).
---
--- THE BRAND IS MUTED: the title is the addon's name and the headline label beside it
--- is the figure's, so the brand reads as the block's label and "Profit" as the
--- figure's ("BootyBayBroker  Profit" read as one phrase in one colour).
function Block:SetDetail(detail, opts)
    if type(detail) ~= "table" or type(detail.lines) ~= "table" or #detail.lines == 0 then
        self:Clear()
        return 0
    end
    local compact = type(opts) == "table" and opts.compact == true
    local sourced = false
    -- The source and age of the source line last laid, and its stamp (see above).
    local lastAge, lastStamp = nil, nil
    call(self.title, "SetText", detail.title or "")
    paintTone(self.title, "muted")
    put(self.title, self.frame, 0, 0, self.width)
    local first = detail.lines[1]
    local headline = type(first) == "table"
        and (first.kind == "profit" or first.kind == "loss") and first.copper ~= nil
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
            height = layFigure(self, slot, line, y, false, {
                left = math.ceil(stringWidth(self.title)) + BLOCK.GAP,
                drop = BLOCK.TITLE - BLOCK.LINE, height = BLOCK.TITLE })
        else
            height = layFigure(self, slot, line, y, (compact and sourced) or repeated)
        end
        if hasSource then
            sourced = true
            lastAge, lastStamp = age, stamp
        end
        y = y - height
    end
    for index = used + 1, #self.slots do hideSlot(self.slots[index]) end
    self.height = -y
    self.detail = detail
    self.compact = compact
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

--- The selected recipe's block: an addon frame parented to `host` (the detail pane
--- or its scroll child), a title and a pool of figure lines. One per host.
---   opts = { width = 280, anchor = <region, default host>, point = "TOPLEFT",
---            relativePoint = "BOTTOMLEFT", x = 0, y = 0,
---            fonts = { label =, value =, source =, title = } }
--- The block answers :Place(anchor, point, relativePoint, x, y), :SetDetail(detail)
--- -> height, :Height(), :Clear(); `block.frame` and `block.title` are its regions.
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
        fonts = fonts, slots = {}, height = 0 }, Block)
    block:Place(opts.anchor or host, opts.point or "TOPLEFT",
        opts.relativePoint or "BOTTOMLEFT", opts.x or 0, opts.y or 0)
    block:Clear()
    blocks[host] = block
    return block
end

-- ── The registry and the load watcher ──────────────────────────────────────
--
-- Blizzard's three profession UIs are LOAD-ON-DEMAND addons: Blizzard_TradeSkillUI
-- and Blizzard_CraftUI load when their window first opens, Blizzard_Professions when
-- the Professions window does — after this addon, as a rule, and before it where
-- another addon forced the load. So an adapter names the addons its window lives in,
-- and the core offers it each one: at `BBB:InitCraftOverlay()` for every one already
-- loaded, and on that addon's own ADDON_LOADED (on a private frame, so no module's
-- AceEvent registration is displaced) — until the adapter answers true for it. The
-- load event fires inside the load, before the window's first update, so the hooks
-- are in before anything is drawn.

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

--- Whether the game has loaded the addon `name` (Blizzard's own included), asked the
--- way each client spells it.
function BBB:CraftOverlayAddonLoaded(name)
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
            and BBB:CraftOverlayAddonLoaded(name) then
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

--- Register a window adapter: `{ id, addons, install, capture? }` (see the header).
--- A second registration under the same id replaces the first and keeps what it
--- installed.
function BBB:CraftOverlayRegister(adapter)
    if type(adapter) ~= "table" then return false, "not_a_table" end
    if type(adapter.id) ~= "string" or adapter.id == "" then return false, "no_id" end
    if not callable(adapter.install) then return false, "no_install" end
    if adapter.capture ~= nil and not callable(adapter.capture) then
        return false, "bad_capture"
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

--- Whether adapter `id` has its hooks in for the addon `name` (the full, painting
--- install; the lever-off capture hooks are `CraftOverlayCaptureInstalled`'s).
function BBB:CraftOverlayInstalled(id, name)
    local done = installed[id]
    return done ~= nil and done[name] == true
end

--- Whether adapter `id` has its capture-only hooks in for the addon `name`, which is
--- what the release lever off leaves installed.
function BBB:CraftOverlayCaptureInstalled(id, name)
    local done = captured[id]
    return done ~= nil and done[name] == true
end

--- The ids registered, in registration order.
function BBB:CraftOverlayAdapters()
    local out = {}
    for index, id in ipairs(order) do out[index] = id end
    return out
end

--- The core's one wiring step (Core.lua's OnInitialize): the load watcher, built only
--- when an adapter registered and has something to be offered (with the release
--- lever off, only an adapter's capture hooks), then a sweep over what is loaded
--- already. Idempotent. Answers whether the watcher is listening.
function BBB:InitCraftOverlay()
    initialized = true
    if not anyOffer() then return false end
    local listening = ensureWatcher()
    self:CraftOverlaySweep()
    return listening
end

-- ── The WoW Forever capture nudge ───────────────────────────────────────────
--
-- The crafting menu's recipe index is written by CraftQueue.lua's walk of the open
-- profession window, which the profession collector starts on the TRADE_SKILL_*
-- events. WoW Forever's Professions key opens an OVERVIEW that lists no recipe and
-- fires none of them, and the owner's saved files after a Forever session held no
-- index at all — so the modern adapter calls this whenever the game's own recipe
-- list is on screen, and it starts the walks the event path would have (the menu's,
-- and the professions lane's where it is granted): only where no walk has read the
-- open line yet (or the last one found the list still empty), never over another
-- player's window, and at most once a second while nothing changed.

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
    -- Another player's book is never walked, and the refusal is RECORDED (which
    -- predicate said so, on which line), because on a client where one misfires over
    -- the player's own book this is the whole of the Crafting menu staying empty.
    -- Recorded once per predicate and line: the list asks on every scroll pass, the
    -- record's family read enumerates the whole recipe list, and a repeat would also
    -- overwrite the window event that first met the refusal with "overlay".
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
    -- The consented professions lane observes the same click: the window event that
    -- would have reached it never fires here either (Professions.lua
    -- `CaptureProfessionsNudged`, which asks its own consent). Only where the menu's
    -- walk went ahead, so a window refused above is refused for both.
    if ok and answered == true and callable(self.CaptureProfessionsNudged) then
        pcall(self.CaptureProfessionsNudged, self)
    end
    return ok and answered == true
end
