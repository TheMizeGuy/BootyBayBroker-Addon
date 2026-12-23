-- WaylaidTooltip.lua — WoW Forever: what we add to a Waylaid Crate's, a Craftsman's Writ's and a
-- sealed crate's item tooltip. A crate's own list of what fills it is drawn again in its place
-- with what each still costs at the end of its line; two lines of ours follow, the cost for each
-- Merchant's Favor and the age of the oldest price behind them, with the coins the crate pays
-- back; an age the tooltip's closing row says already is left to it. Where the client's line
-- cannot be taken over, the same rows stand under a heading of ours. A writ says what its item and
-- each point of reputation cost, or that this character has done it; a sealed crate where it goes.
-- CraftFavor.lua works out every figure, so this file names no price reader; it searches nothing,
-- stores nothing, prints nothing and moves no money.
local _, BBB = ...

local label = BBB.LocaleLabel

-- The game's own words stand in white, ours after them in their row's ink.
local GAMES_WORDS = "|cffffffff%s|r"
local USE_LINE = "ItemSpellTriggerOnUse"

local function callable(value) return type(value) == "function" end

local function fieldOf(object, key) return object[key] end

-- One plain field of a client answer, or nil.
local function plainField(object, key)
    if type(object) ~= "table" or BBB.PlainValue(object) == nil then return nil end
    local ok, value = pcall(fieldOf, object, key)
    if not ok then return nil end
    return BBB.PlainValue(value)
end

local function ink(token, r, g, b)
    if callable(BBB.PaletteRGB) then return BBB.PaletteRGB("token", token, r, g, b) end
    return r, g, b
end

local function money(copper)
    local ok, text = pcall(BBB.FormatMoneyIcons, BBB, copper)
    if ok and type(text) == "string" and text ~= "" then return text end
    return nil
end

-- ── The figures of one draw ─────────────────────────────────────────────────

-- The cost worked out for the draw, refilled each time (FavorCost).
local cost = nil

-- CraftOldestText's input: one entry a figure behind the rows, from a pool refilled each draw.
local pool, parts = {}, {}
local sums = { parts = parts }

local function note(n, figure)
    if not figure then return n end
    n = n + 1
    local part = pool[n]
    if part == nil then
        part = {}
        pool[n] = part
    end
    part.figure = figure
    parts[n] = part
    return n
end

-- The age of the oldest of the `n` figures noted as its row says it, then the age alone as the
-- closing row does; nil where it cannot be named.
local function ageOf(n)
    for i = #parts, n + 1, -1 do parts[i] = nil end
    local text, alone = BBB:CraftOldestText(sums, "bare")
    if type(text) ~= "string" or text == "" then return nil end
    return text, alone
end

-- What stands at the end of thing `i`'s line: what is left of it costs, that all of it is
-- carried or that nobody sells it, and nothing where nothing prices it. The second answer is
-- true where an amount could not be written, and then nothing at all is drawn.
local function amount(i)
    local stand = cost.stand[i]
    if stand == "held" then return label("WAYLAID_CARRIED", "Carried") end
    if stand == "none" then return label("WAYLAID_NONE_LISTED", "None listed") end
    if not stand then return nil end
    local text = money(cost.cost[i])
    return text, text == nil
end

-- ── The rows ────────────────────────────────────────────────────────────────

-- A row's words in the tooltip block's own form (Tooltip.lua).
local function rowText(text) return BBB:TooltipRowText(text) end

-- A row of ours: words on the left, a figure on the right.
local function addFigureRow(tooltip, text, figure)
    local r, g, b = ink("text.mid", 0.73, 0.71, 0.66)
    tooltip:AddDoubleLine(rowText(text), figure, r, g, b, 1, 1, 1)
end

-- The last row: the age, and what is paid back at its end. An age that is the closing row's own
-- words (`said`) is left to it, and what is paid back stands alone.
local function addAgeRow(tooltip, age, alone, back, said)
    if alone ~= nil and alone == said then age, back = back, nil end
    if age == nil then return end
    local r, g, b = ink("text.low", 0.58, 0.56, 0.52)
    if back then
        tooltip:AddDoubleLine(rowText(age), back, r, g, b, r, g, b)
    else
        tooltip:AddLine(rowText(age), r, g, b)
    end
end

-- The pinned window keeps what it drew until it is refilled: Tooltip.lua refills it at the
-- close of the sources the figures came from, as it does after its own row.
local function finish(tooltip, id)
    if callable(tooltip.Show) then tooltip:Show() end
    if id ~= nil and callable(BBB.ArmPinnedRetraction) then
        pcall(BBB.ArmPinnedRetraction, BBB, tooltip, id)
    end
end

-- One crate's rows, made whole before any is drawn so a refusal leaves the tooltip as the
-- client wrote it: the bundles' words and figures, then the cost for each Favor and the age.
local lefts, rights = {}, {}
local rows = { n = 0 }

-- Fills `rows` for crate `id`, whose lines were just read; true where there is anything to draw.
local function readCrate(id)
    local memo = BBB:CraftQuoteMemo()
    cost = BBB:FavorCost(id, memo, cost)
    if not BBB:CraftQuotesUsable(memo) then return false end
    rows.n, rows.mark = cost.n, cost.mark
    local known = false
    for i = 1, cost.n do
        local text, have, quantity = GAMES_WORDS:format(BBB:FavorLineWords(i)), cost.have[i],
            cost.quantity[i]
        local figure, unwritten = amount(i)
        if unwritten then return false end
        if have > 0 and have < quantity then
            text = BBB.FormatLabel("WAYLAID_HAVE", "%s · %d/%d", text, have, quantity)
        end
        text = BBB:FavorBasisText(text, cost.stand[i])
        if i == cost.mark then text = BBB.FormatLabel("WAYLAID_CHEAPEST", "%s · cheapest", text) end
        lefts[i], rights[i] = text, figure or false
        known = known or figure ~= nil
    end
    if not known then return false end
    local each = BBB:FavorEach(cost)
    rows.each, rows.eachMoney = nil, nil
    if each then
        rows.eachMoney = money(each)
        if rows.eachMoney == nil then return false end
        rows.each = BBB.FormatLabel("WAYLAID_FAVOR_EACH", "%d %s, each", cost.pays, BBB:FavorWord())
        if not cost.own then
            rows.each = BBB.FormatLabel("WAYLAID_FILL_ONLY", "%s · fill only", rows.each)
        end
    end
    -- Behind the rows: every amount on one, every figure the mark weighed, and the crate's own
    -- and the best bundle's behind the cost for each Favor.
    local n = 0
    for i = 1, cost.n do
        if cost.stand[i] ~= "none" and (cost.stand[i] ~= "held" or cost.mark or (each and i == cost.best)) then
            n = note(n, cost.figure[i])
        end
    end
    if each then n = note(n, cost.own) end
    rows.age, rows.alone, rows.back = nil, nil, nil
    if n > 0 then
        rows.age, rows.alone = ageOf(n)
        if rows.age == nil then return false end
        local coins = cost.coins and BBB:FavorCoins(cost.coins)
        rows.back = coins and BBB.FormatLabel("WAYLAID_COINS_BACK", "%s back", coins) or nil
    end
    return true
end

-- The bundle rows of the crate just read, each after `before` in the game's own line's place, else
-- as rows of our block: our words after the game's are muted, gold on the marked row.
local function addBundles(tooltip, before)
    local r, g, b = ink("text.mid", 0.73, 0.71, 0.66)
    for i = 1, rows.n do
        local text = before and before .. lefts[i] or rowText(lefts[i])
        local wr, wg, wb = r, g, b
        if i == rows.mark then wr, wg, wb = 1, 0.82, 0 end
        if not rights[i] then
            tooltip:AddLine(text, wr, wg, wb)
        elseif cost.stand[i] == "held" or cost.stand[i] == "none" then
            tooltip:AddDoubleLine(text, rights[i], wr, wg, wb, r, g, b)
        else
            tooltip:AddDoubleLine(text, rights[i], wr, wg, wb, 1, 1, 1)
        end
    end
end

-- ── The client's own line ───────────────────────────────────────────────────

-- The tooltip data whose crate line was drawn again by us, until its item post-call: the rest of
-- the rows then need no heading.
local taken = nil

local function drawCrate(tooltip, id, data, said)
    local replaced = taken ~= nil and taken == data
    taken = nil
    if not replaced then
        if not BBB:FavorTextAgrees(id, data) or not readCrate(id) then return end
        tooltip:AddLine(rowText(label("WAYLAID_FILL_LEAD", "BootyBayBroker · fill with")), 1, 0.82, 0)
        addBundles(tooltip)
    end
    if rows.each then addFigureRow(tooltip, rows.each, rows.eachMoney) end
    if rows.age then addAgeRow(tooltip, rows.age, rows.alone, rows.back, said) end
    finish(tooltip, id)
end

local function drawWrit(tooltip, id, said)
    if BBB:FavorDone(id) then
        -- In the red the game says "Already known" in on a recipe.
        local r, g, b = ink("tip.refusal", 1, 0.125, 0.125)
        tooltip:AddLine(rowText(label("WAYLAID_WRIT_DONE", "Already done")), r, g, b)
        finish(tooltip)
        return
    end
    local memo = BBB:CraftQuoteMemo()
    cost = BBB:FavorCost(id, memo, cost)
    if not BBB:CraftQuotesUsable(memo) then return end
    local figure, unwritten = amount(1)
    if figure == nil or unwritten then return end
    local asked, have = cost.quantity[1], cost.have[1]
    local lead
    if asked > 1 and (have == 0 or have == asked) then
        lead = BBB.FormatLabel("WAYLAID_WRIT_LEAD_COUNT", "BootyBayBroker · ordered items (%d)", asked)
    else
        lead = label("WAYLAID_WRIT_LEAD", "BootyBayBroker · ordered item")
        if have > 0 and have < asked then
            lead = BBB.FormatLabel("WAYLAID_HAVE", "%s · %d/%d", lead, have, asked)
        end
    end
    local each, eachMoney, age, alone, back = BBB:FavorEach(cost), nil, nil, nil, nil
    if each then eachMoney = money(each) end
    if each and eachMoney == nil then return end
    local n = 0
    if cost.stand[1] ~= "none" then n = note(n, cost.figure[1]) end
    if each then n = note(n, cost.own) end
    if n > 0 then
        age, alone = ageOf(n)
        if age == nil then return end
        local coins = cost.coins and BBB:FavorCoins(cost.coins)
        back = coins and BBB.FormatLabel("WAYLAID_COINS_UP_TO", "up to %s back", coins) or nil
    end
    tooltip:AddDoubleLine(rowText(BBB:FavorBasisText(lead, cost.stand[1])), figure, 1, 0.82, 0, 1, 1, 1)
    if each then
        addFigureRow(tooltip, cost.own and BBB.FormatLabel("WAYLAID_PER_REP", "per reputation (%d)", cost.pays)
            or BBB.FormatLabel("WAYLAID_PER_REP_ITEM", "per reputation (%d), item only", cost.pays),
            eachMoney)
    end
    if age then addAgeRow(tooltip, age, alone, back, said) end
    finish(tooltip, id)
end

local function drawSealed(tooltip)
    local text = BBB:FavorCampText(BBB:FavorCamp())
    if text == nil then return end
    tooltip:AddLine(rowText(text), 1, 1, 1, true)
    finish(tooltip)
end

-- ── The hooks ───────────────────────────────────────────────────────────────

-- The player's tooltip switches as this block reads them: the price line's, then its own,
-- on until switched off, then the key the price lines wait for (Tooltip.lua). Read inside a
-- containment: AceDB's section read can raise.
local function switchedOn(addon)
    local preference = callable(addon.ProfileTable) and addon:ProfileTable("tooltip") or nil
    return type(preference) == "table" and preference.enabled and preference.crates ~= false
        and (not callable(addon.TooltipKeyHeld) or addon:TooltipKeyHeld()) and true or false
end

-- The id and kind of the crate, writ or sealed crate `data` describes, where this draw is one of
-- the two item tooltips and the player's switches are on; nil for everything else.
local function hovered(tooltip, data)
    if tooltip ~= rawget(_G, "GameTooltip") and tooltip ~= rawget(_G, "ItemRefTooltip") then return nil end
    local id = plainField(data, "id")
    if type(id) ~= "number" then return nil end
    local kind = BBB:FavorKind(id)
    if kind == nil or BBB:TooltipOwnerIsBare(tooltip) then return nil end
    local okSwitch, on = pcall(switchedOn, BBB)
    if not (okSwitch and on) then return nil end
    return id, kind
end

local function drawRows(tooltip, id, kind, data, said)
    if kind == "sealed" then return drawSealed(tooltip) end
    if not BBB.IN_GAME_PRICE_DELIVERY_ENABLED then return end
    if kind == "crate" then return drawCrate(tooltip, id, data, said) end
    drawWrit(tooltip, id, said)
end

-- `said` is the age the tooltip's closing row will say under ours (Tooltip.lua), nil where it says none.
local function onItem(tooltip, data, said)
    local id, kind = hovered(tooltip, data)
    if id ~= nil then pcall(drawRows, tooltip, id, kind, data, said) end
end

-- Draws the client's Use line `line` of the crate being processed again, its bundles priced:
-- true where it did, so the client leaves its own out. The client's line stands where it holds
-- anything but one sentence and the table's bundles, or where a price or name is missing.
local function takeUseLine(tooltip, line)
    local read = plainField(tooltip, "GetProcessingTooltipInfo")
    if not callable(read) then return false end
    local data = plainField(read(tooltip), "tooltipData")
    local id, kind = hovered(tooltip, data)
    if kind ~= "crate" or not BBB.IN_GAME_PRICE_DELIVERY_ENABLED then return false end
    local text = plainField(line, "leftText")
    local sentence = BBB:FavorLineLead(text)
    if sentence == nil or not BBB:FavorTextAgrees(id, nil, text) or not readCrate(id) then return false end
    local color = plainField(line, "leftColor")
    local r, g, b = plainField(color, "r"), plainField(color, "g"), plainField(color, "b")
    if type(r) ~= "number" or type(g) ~= "number" or type(b) ~= "number" then r, g, b = 0, 1, 0 end
    tooltip:AddLine(sentence, r, g, b, true)
    addBundles(tooltip, "- ")
    taken = data
    return true
end

local function onUseLine(tooltip, line)
    local ok, took = pcall(takeUseLine, tooltip, line)
    return ok and took == true
end

--- Whether this client draws the block: the modern item tooltip and a table to price from.
function BBB:WaylaidTooltipOffered()
    return BBB.HAS_MODERN_TOOLTIP == true and callable(self.FavorOffered) and self:FavorOffered()
end

local registered = false

--- Hands the block to Tooltip.lua once, which draws it over its own closing row, and hooks the
--- crate's own line.
function BBB:InitWaylaidTooltip()
    if registered or not self:WaylaidTooltipOffered() then return end
    local processor, enum = rawget(_G, "TooltipDataProcessor"), rawget(_G, "Enum")
    local item = plainField(plainField(enum, "TooltipDataType"), "Item")
    if type(processor) ~= "table" or not callable(processor.AddTooltipPostCall) or item == nil then
        return
    end
    registered = BBB:RegisterTooltipBlock(onItem)
    local useLine = plainField(plainField(enum, "TooltipDataLineType"), USE_LINE)
    if useLine ~= nil and callable(processor.AddLinePreCall) then
        pcall(processor.AddLinePreCall, useLine, onUseLine)
    end
end
