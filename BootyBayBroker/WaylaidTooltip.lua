-- WaylaidTooltip.lua — WoW Forever: what we add to a Waylaid Crate's, a Craftsman's Writ's and a
-- sealed crate's item tooltip. A crate's own list of what fills it is drawn again in its place
-- with what each still costs at the end of its line; two lines of ours follow, the cost for each
-- Merchant's Favor, saying whether the crate's own price is in it, and the age of the oldest price
-- behind them, with the sum that cost comes from, the coins the crate pays back taken off; an age
-- the tooltip's closing row says already is left to it. Where the client's line cannot be taken
-- over, the same rows stand under a heading of ours. A writ says what its item and each point of
-- reputation cost, or that this character has done it, and which of the player's others have; a
-- sealed crate where it goes, and to whom.
-- CraftFavor.lua works out every figure, so this file names no price reader; it searches nothing,
-- stores nothing, prints nothing and moves no money.
local _, BBB = ...

local label = BBB.LocaleLabel

-- The game's own words stay white; ours take the row's colour.
local GAMES_WORDS = "|cffffffff%s|r"
local USE_LINE = "ItemSpellTriggerOnUse"

local function callable(value) return type(value) == "function" end

local function fieldOf(object, key) return object[key] end

-- One plain field of a client answer, or nil where it is missing or secret.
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
    local ok, text = pcall(BBB.FormatMoneyIcons, BBB, math.abs(copper))
    if ok and type(text) == "string" and text ~= "" then return copper < 0 and "-" .. text or text end
    return nil
end

-- ── The figures of one draw ─────────────────────────────────────────────────

-- Refilled at each draw.
local cost = nil
-- What it counts as held (FavorCost's `holds`): nil for what the bags hold, and over a row of Crafting's
-- Favor tab what that row counts, the bank and the mail too.
local holds = nil

-- The input of `CraftOldestText`: one entry for each figure behind the rows, pooled.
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

-- The age of the oldest of the `n` figures noted, as a row says it and as the closing row does; nil
-- where it cannot be named.
local function ageOf(n)
    for i = #parts, n + 1, -1 do parts[i] = nil end
    local text, alone = BBB:CraftOldestText(sums, "bare")
    if type(text) ~= "string" or text == "" then return nil end
    return text, alone
end

-- Whether words stand at the end of thing `i`'s line in the place of an amount.
local function worded(i)
    local stand = cost.stand[i]
    return stand == "held" or stand == "none" or stand == "few"
end

-- What stands at the end of thing `i`'s line: what is left of it costs, that all of it is
-- carried (or held, by its number, where the bags are not all that counts), that nobody sells it or how
-- few stand listed, and nothing where nothing prices it. The second answer is true where an amount could
-- not be written, and then nothing at all is drawn.
local function amount(i)
    local stand = cost.stand[i]
    if stand == "held" and holds ~= nil then return ("%d/%d"):format(cost.have[i], cost.quantity[i]) end
    if stand == "held" then return label("WAYLAID_CARRIED", "Carried") end
    if stand == "none" then return label("WAYLAID_NONE_LISTED", "None listed") end
    if stand == "few" then return BBB.FormatLabel("SHOP_COST_ONLY_LISTED", "Only %d listed", cost.few[i]) end
    if not stand then return nil end
    local text = money(cost.cost[i])
    return text, text == nil
end

-- ── The rows ────────────────────────────────────────────────────────────────

local function rowText(text) return BBB:TooltipRowText(text) end

local function addFigureRow(tooltip, text, figure)
    local r, g, b = ink("text.mid", 0.73, 0.71, 0.66)
    tooltip:AddDoubleLine(rowText(text), figure, r, g, b, 1, 1, 1)
end

-- The last row: the age, and the sum the cost comes from at its end. An age that is the closing row's
-- own words (`said`) is left to it, and the sum stands alone.
local function addAgeRow(tooltip, age, alone, sum, said)
    if alone ~= nil and alone == said then age, sum = sum, nil end
    if age == nil then return end
    local r, g, b = ink("text.low", 0.58, 0.56, 0.52)
    if sum then
        tooltip:AddDoubleLine(rowText(age), sum, r, g, b, r, g, b)
    else
        tooltip:AddLine(rowText(age), r, g, b)
    end
end

-- The pinned window keeps old rows until it is refilled. `ArmPinnedRetraction` has `Tooltip.lua`
-- refill it when the figures' sources close.
local function finish(tooltip, id)
    if callable(tooltip.Show) then tooltip:Show() end
    if id ~= nil and callable(BBB.ArmPinnedRetraction) then
        pcall(BBB.ArmPinnedRetraction, BBB, tooltip, id)
    end
end

-- A crate's rows are all made before any is drawn, so a refusal leaves the client's tooltip as it
-- was.
local lefts, rights = {}, {}
local rows = { n = 0 }

-- Fills `rows` for crate `id`; true where there is something to draw.
local function readCrate(id)
    local memo = BBB:CraftQuoteMemo()
    cost = BBB:FavorCost(id, memo, cost, holds)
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
        rows.each = cost.own and BBB.FormatLabel("WAYLAID_WITH_CRATE", "%s · crate included", rows.each)
            or BBB.FormatLabel("WAYLAID_FILL_ONLY", "%s · fill only", rows.each)
    end
    -- The age covers every figure on a row, every one weighed for the cheapest mark, and those
    -- behind the cost for each Favor.
    local n = 0
    for i = 1, cost.n do
        if not worded(i) or cost.stand[i] == "held" and (cost.mark or (each and i == cost.best)) then
            n = note(n, cost.figure[i])
        end
    end
    if each then n = note(n, cost.own) end
    rows.age, rows.alone, rows.sum = nil, nil, nil
    if n > 0 then
        rows.age, rows.alone = ageOf(n)
        if rows.age == nil then return false end
        rows.sum = BBB:FavorSumText(cost)
    end
    return true
end

-- `before` leads each row where they replace the game's own line; without it they stand as rows of
-- our block.
local function addBundles(tooltip, before)
    local r, g, b = ink("text.mid", 0.73, 0.71, 0.66)
    for i = 1, rows.n do
        local text = before and before .. lefts[i] or rowText(lefts[i])
        local wr, wg, wb = r, g, b
        if i == rows.mark then wr, wg, wb = 1, 0.82, 0 end
        if not rights[i] then
            tooltip:AddLine(text, wr, wg, wb)
        elseif worded(i) then
            tooltip:AddDoubleLine(text, rights[i], wr, wg, wb, r, g, b)
        else
            tooltip:AddDoubleLine(text, rights[i], wr, wg, wb, 1, 1, 1)
        end
    end
end

-- ── The client's own line ───────────────────────────────────────────────────

-- The tooltip data whose Use line we drew again, until its item call: the rows that follow then
-- need no heading.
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
    if rows.age then addAgeRow(tooltip, rows.age, rows.alone, rows.sum, said) end
    finish(tooltip, id)
end

-- A writ's price rows; true where any was drawn.
local function drawOrder(tooltip, id, said)
    local memo = BBB:CraftQuoteMemo()
    cost = BBB:FavorCost(id, memo, cost, holds)
    if not BBB:CraftQuotesUsable(memo) then return false end
    local figure, unwritten = amount(1)
    if figure == nil or unwritten then return false end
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
    local each, eachMoney, age, alone = BBB:FavorEach(cost), nil, nil, nil
    if each then eachMoney = money(each) end
    if each and eachMoney == nil then return false end
    local n = 0
    if not worded(1) or cost.stand[1] == "held" then n = note(n, cost.figure[1]) end
    if each then n = note(n, cost.own) end
    if n > 0 then
        age, alone = ageOf(n)
        if age == nil then return false end
    end
    tooltip:AddDoubleLine(rowText(BBB:FavorBasisText(lead, cost.stand[1])), figure, 1, 0.82, 0, 1, 1, 1)
    if each then
        addFigureRow(tooltip, cost.own and BBB.FormatLabel("WAYLAID_PER_REP", "per reputation (%d)", cost.pays)
            or BBB.FormatLabel("WAYLAID_PER_REP_ITEM", "per reputation (%d), item only", cost.pays),
            eachMoney)
    end
    if age then addAgeRow(tooltip, age, alone, BBB:FavorSumText(cost), said) end
    return true
end

local function drawWrit(tooltip, id, said)
    local done, priced, who = BBB:FavorDone(id), false, BBB:FavorWhoText(id)
    if done then
        -- The red of the game's "Already known" on a recipe.
        local r, g, b = ink("tip.refusal", 1, 0.125, 0.125)
        tooltip:AddLine(rowText(label("WAYLAID_WRIT_DONE", "Already done")), r, g, b)
    else
        priced = drawOrder(tooltip, id, said)
    end
    if who ~= nil then
        local r, g, b = ink("text.mid", 0.73, 0.71, 0.66)
        tooltip:AddLine(rowText(who), r, g, b, true)
    end
    if done or priced or who ~= nil then finish(tooltip, priced and id or nil) end
end

local function drawSealed(tooltip)
    local text = BBB:FavorCampText(BBB:FavorCamp())
    if text == nil then return end
    tooltip:AddLine(rowText(text), 1, 1, 1, true)
    finish(tooltip)
end

-- ── The hooks ───────────────────────────────────────────────────────────────

-- The caller guards this: AceDB can raise when it reads a section.
local function switchedOn(addon)
    local preference = callable(addon.ProfileTable) and addon:ProfileTable("tooltip") or nil
    return type(preference) == "table" and preference.enabled and preference.crates ~= false
        and (not callable(addon.TooltipKeyHeld) or addon:TooltipKeyHeld()) and true or false
end

--- Whether the player's switches let the block draw now, so that a surface which shows an item's own
--- tooltip says nothing of it twice.
function BBB:WaylaidTooltipShown()
    local ok, on = pcall(switchedOn, BBB)
    return ok and on == true and BBB.IN_GAME_PRICE_DELIVERY_ENABLED == true and self:WaylaidTooltipOffered()
end

-- The id and kind of the crate, writ or sealed crate `data` describes, where this draw is one of
-- the two item tooltips and the player's switches are on, with `holds` as it stands there; nil for
-- everything else.
local function hovered(tooltip, data)
    if tooltip ~= rawget(_G, "GameTooltip") and tooltip ~= rawget(_G, "ItemRefTooltip") then return nil end
    local id = plainField(data, "id")
    if type(id) ~= "number" then return nil end
    local kind = BBB:FavorKind(id)
    if kind == nil or BBB:TooltipOwnerIsBare(tooltip) then return nil end
    local okSwitch, on = pcall(switchedOn, BBB)
    if not (okSwitch and on) then return nil end
    holds = callable(BBB.FavorRowHolds) and BBB:FavorRowHolds(tooltip, id) or nil
    return id, kind
end

local function drawRows(tooltip, id, kind, data, said)
    if kind == "sealed" then return drawSealed(tooltip) end
    if not BBB.IN_GAME_PRICE_DELIVERY_ENABLED then return end
    if kind == "crate" then return drawCrate(tooltip, id, data, said) end
    drawWrit(tooltip, id, said)
end

-- `said` is the age the tooltip's closing row will give, or nil.
local function onItem(tooltip, data, said)
    local id, kind = hovered(tooltip, data)
    if id ~= nil then pcall(drawRows, tooltip, id, kind, data, said) end
end

-- Draws the crate's own Use line again with its bundles priced. Returning true makes the client
-- leave its line out, so it answers false where that line holds anything we do not know, or a price
-- or name is missing.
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

function BBB:WaylaidTooltipOffered()
    return BBB.HAS_MODERN_TOOLTIP == true and callable(self.FavorOffered) and self:FavorOffered()
end

local registered = false

--- Hands the block to `Tooltip.lua` once and hooks the crate's own line.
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
