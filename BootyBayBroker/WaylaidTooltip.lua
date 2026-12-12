-- WaylaidTooltip.lua — on WoW Forever, the block under a Waylaid Crate's or a Craftsman's
-- Writ's item tooltip: a crate's bundles each at what is still to buy past what the character
-- carries, bought or made by a recipe it knows, whichever costs less, the cheapest whole fill
-- marked, the cost per Merchant's Favor and the Favor the character holds; the order a writ's quest asks
-- for and the cost per reputation point; one stamp naming the oldest price behind every
-- figure. Every figure is CraftQueue.lua's quote, one memo a draw, so this file names no price
-- reader. It prices only what WaylaidData_Camelot.lua lists for the hovered crate or writ, and
-- a crate only where its own tooltip lines give that table's quantities in its order and name
-- no other item in a bundle's place. It asks the client's own count of the crate's bundle items
-- and the Favor held once a draw, walks no bag, searches nothing, stores nothing, prints nothing
-- and moves no money.
local _, BBB = ...

local function label(key, fallback)
    local resolve = BBB.LocaleLabel
    if not resolve then return fallback end
    return resolve(key, fallback)
end

local function callable(value) return type(value) == "function" end

local function fieldOf(object, key) return object[key] end

local MAX_BUNDLES = 8
local MAX_LINES = 30
local INDENT = "  "
local DASH = "—"
local FAVOR_CURRENCY = 3402

local function count(value)
    return type(value) == "number" and value >= 1 and value < 2 ^ 31 and value == math.floor(value)
end

-- The rows a hook may trust: a crate's array is item and quantity pairs, a writ three counts.
local function takeData(data)
    local crates, writs = {}, {}
    if type(data) ~= "table" then return crates, writs end
    if type(data.crates) == "table" then
        for id, row in pairs(data.crates) do
            local n = type(row) == "table" and #row or 0
            local whole = count(id) and n >= 2 and n <= 2 * MAX_BUNDLES and n % 2 == 0
                and (row.favor == nil or count(row.favor))
                and (row.odd == nil or type(row.odd) == "table")
            for i = 1, n do whole = whole and count(row[i]) end
            if whole then crates[id] = row end
        end
    end
    if type(data.writs) == "table" then
        for id, row in pairs(data.writs) do
            if count(id) and type(row) == "table" and count(row[1]) and count(row[2])
                and count(row[3]) and count(row[4]) then
                writs[id] = row
            end
        end
    end
    return crates, writs
end

local CRATES, WRITS
do
    local ok, crates, writs = pcall(takeData, rawget(BBB, "_waylaidData"))
    CRATES, WRITS = ok and crates or {}, ok and writs or {}
end
BBB._waylaidData = nil

local function ink(token, r, g, b)
    if callable(BBB.PaletteRGB) then return BBB.PaletteRGB("token", token, r, g, b) end
    return r, g, b
end

-- The client's answer for the Merchant's Favor currency, or nil where the call is missing,
-- raises or answers no plain table.
local function favorInfo()
    local info = rawget(_G, "C_CurrencyInfo")
    if type(info) ~= "table" then return nil end
    local okGet, get = pcall(fieldOf, info, "GetCurrencyInfo")
    if not (okGet and callable(get)) then return nil end
    local ok, currency = pcall(get, FAVOR_CURRENCY)
    currency = ok and BBB.PlainValue(currency) or nil
    return type(currency) == "table" and currency or nil
end

-- The currency's name as the client spells it, kept once read; the locale's otherwise.
local favorName = nil
local function favorWord()
    if favorName then return favorName end
    local currency = favorInfo()
    if currency then
        local okName, name = pcall(fieldOf, currency, "name")
        name = okName and BBB.PlainValue(name) or nil
        if type(name) == "string" and name ~= "" and #name <= 64 and not name:find("|", 1, true) then
            favorName = name
            return name
        end
    end
    return label("WAYLAID_FAVOR", "Merchant's Favor")
end

-- The Merchant's Favor the character holds, as the client counts it, read each draw: nil
-- where the call is missing, raises or answers no whole count.
local function favorHeld()
    local currency = favorInfo()
    if currency == nil then return nil end
    local okQuantity, quantity = pcall(fieldOf, currency, "quantity")
    quantity = okQuantity and BBB.PlainValue(quantity) or nil
    if type(quantity) ~= "number" or quantity < 0 or quantity >= 2 ^ 31
        or quantity ~= math.floor(quantity) then
        return nil
    end
    return quantity
end

-- ── The crate's own lines ───────────────────────────────────────────────────

-- The hovered crate's bundle lines, refilled each draw: each quantity and the game's words.
local quantities, words = {}, {}

-- Adds the bundle lines `text` holds after the `n` already read; answers the new count. A
-- line is "- <quantity> <name>", "-: …" in one German line, and no space after the quantity
-- in Chinese.
local function addPieces(text, n)
    text = text:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|cn[^:|]*:", ""):gsub("|r", "")
    for piece in text:gmatch("[^\r\n]+") do
        local quantity = piece:match("^%s*%-:?%s*(%d+)%s*[^%s%d]")
        if quantity then
            n = n + 1
            if n > MAX_BUNDLES then return n end
            quantities[n] = tonumber(quantity)
            words[n] = piece:match("^%s*%-:?%s*(.-)%s*$")
        end
    end
    return n
end

-- The client's own name for `item`, in its own language, or nil where it has not loaded it
-- yet: the client is then asked to, so a later draw can read it.
local function clientName(item)
    local items = rawget(_G, "C_Item")
    local read = type(items) == "table" and items.GetItemNameByID or rawget(_G, "GetItemInfo")
    if not callable(read) then return nil end
    local ok, name = pcall(read, item)
    name = ok and BBB.PlainValue(name) or nil
    if type(name) == "string" and name ~= "" then return name end
    local load = type(items) == "table" and items.RequestLoadItemDataByID or nil
    if callable(load) then pcall(load, item) end
    return nil
end

-- The client's names for the hovered crate's bundles, lower-cased, refilled each draw.
local names = {}

-- Whether the client reads English, where a crate's lines carry the item names verbatim:
-- kept once read, as the client's language does not change in a session.
local english = nil
local function englishClient()
    if english ~= nil then return english end
    local get = rawget(_G, "GetLocale")
    if not callable(get) then return false end
    local ok, locale = pcall(get)
    locale = ok and BBB.PlainValue(locale) or nil
    if type(locale) ~= "string" then return false end
    english = locale == "enUS" or locale == "enGB"
    return english
end

-- Whether the client's names, once loaded, leave the lines agreeing with `row`. A line holding
-- another bundle's name is a reorder in every language. On an English client, where the
-- lines hold the names verbatim, a line holding none beside one holding its own is another
-- item in a bundle's place; elsewhere a line can inflect its name (a plural, an adjective's
-- ending, a case), so a line holding none is read by its quantity alone.
local function namesAgree(row, n)
    local loaded = true
    for i = 1, n do
        local name = clientName(row[2 * i - 1])
        names[i] = name and name:lower() or false
        if not name then loaded = false end
    end
    if not loaded then return false end
    local own, bare = 0, 0
    for i = 1, n do
        local text = words[i]:lower()
        if text:find(names[i], 1, true) then
            own = own + 1
        else
            for j = 1, n do
                if j ~= i and text:find(names[j], 1, true) then return false end
            end
            bare = bare + 1
        end
    end
    return own == 0 or bare == 0 or not englishClient()
end

-- Whether the tooltip data's own lines list `row`'s quantities, in its order and no others,
-- under the client's names for its items (namesAgree): equal quantities turned round, or
-- another item at a bundle's quantity, would otherwise price a line by another item's figure.
local function linesAgree(data, row)
    local okLines, lines = pcall(fieldOf, data, "lines")
    lines = okLines and BBB.PlainValue(lines) or nil
    if type(lines) ~= "table" then return false end
    local n = 0
    for i = 1, MAX_LINES do
        local okLine, raw = pcall(fieldOf, lines, i)
        if not okLine then return false end
        if raw == nil then break end
        local line = BBB.PlainValue(raw)
        if type(line) ~= "table" then return false end
        local okText, rawText = pcall(fieldOf, line, "leftText")
        if not okText then return false end
        local text = BBB.PlainValue(rawText)
        if rawText ~= nil and text == nil then return false end
        if type(text) == "string" then
            n = addPieces(text, n)
            if n > MAX_BUNDLES then return false end
        end
    end
    if n * 2 ~= #row then return false end
    for i = 1, n do
        if quantities[i] ~= row[2 * i] then return false end
    end
    return namesAgree(row, n)
end

-- ── Figures ─────────────────────────────────────────────────────────────────

-- CraftOldestText's input: one entry a figure behind the block, from a pool refilled each draw.
local pool, parts = {}, {}
local sums = { parts = parts }
local figures, costs, moneys, haves, wholes = {}, {}, {}, {}, {}

local function note(n, figure)
    if figure == nil then return n end
    n = n + 1
    local part = pool[n]
    if part == nil then
        part = {}
        pool[n] = part
    end
    part.figure = figure
    parts[n] = part
    parts[n + 1] = nil
    return n
end

local function rounded(copper)
    return math.max(1, math.floor(copper + 0.5))
end

local function money(copper)
    local ok, text = pcall(BBB.FormatMoneyIcons, BBB, copper)
    if ok and type(text) == "string" and text ~= "" then return text end
    return nil
end

-- A row's words with the figure's basis named where it is not a min buyout.
local function basisWords(text, figure)
    if figure.basis == "market" then
        return BBB.FormatLabel("WAYLAID_BASIS_MARKET", "%s · market value", text)
    elseif figure.basis == "vendor" then
        return BBB.FormatLabel("WAYLAID_BASIS_VENDOR", "%s · vendor", text)
    elseif figure.basis == "made" then
        return BBB.FormatLabel("WAYLAID_BASIS_MADE", "%s · made", text)
    end
    return text
end

-- A bundle's unit figure, the one place a bundle is priced: the quote's cost to buy it (a
-- merchant's price where cheaper), or to make it where a recipe the character knows makes it
-- for less.
local function bundleFigure(item, memo)
    return BBB:CraftQuote(item, memo, true, true)
end

-- How many of `item` the character carries, as the client counts its bags and reagent bag
-- (never a bank), one item at a time so no draw walks the bags: a whole count, and none for
-- anything else.
local function carriedOf(item)
    local items = rawget(_G, "C_Item")
    local read = type(items) == "table" and items.GetItemCount or nil
    if not callable(read) then read = rawget(_G, "GetItemCount") end
    if not callable(read) then return 0 end
    local ok, n = pcall(read, item)
    n = ok and BBB.PlainValue(n) or nil
    return count(n) and n or 0
end

local function addFigureRow(tooltip, text, figure)
    local r, g, b = ink("text.mid", 0.73, 0.71, 0.66)
    tooltip:AddDoubleLine(INDENT .. text, figure, r, g, b, 1, 1, 1)
end

-- The pinned window keeps what it drew until it is refilled: Tooltip.lua refills it at the
-- close of the sources the block's figures came from, as it does after its own row.
local function finish(tooltip, stamp, id)
    if stamp then
        local r, g, b = ink("text.low", 0.58, 0.56, 0.52)
        tooltip:AddLine(INDENT .. stamp, r, g, b)
    end
    if callable(tooltip.Show) then tooltip:Show() end
    if callable(BBB.ArmPinnedRetraction) then pcall(BBB.ArmPinnedRetraction, BBB, tooltip, id) end
end

-- The stamp over the `n` figures noted, or nil where the oldest cannot be named.
local function stampOf(n)
    parts[n + 1] = nil
    local text = BBB:CraftOldestText(sums, true)
    if type(text) ~= "string" or text == "" then return nil end
    return text
end

-- Whether bundle `i` is a cheaper fill than bundle `j`: worth less whole, every unit at its
-- figure, carried ones too (what is carried could be sold), or as much and more of it carried.
local function cheaper(row, i, j)
    if wholes[i] ~= wholes[j] then return wholes[i] < wholes[j] end
    return haves[i] * row[2 * j] > haves[j] * row[2 * i]
end

local function drawCrate(tooltip, id, row, data)
    if not linesAgree(data, row) then return end
    local memo = BBB:CraftQuoteMemo()
    local bundles = #row / 2
    local costed, ranked, cheapest = 0, 0, nil
    for i = 1, bundles do
        local item, quantity = row[2 * i - 1], row[2 * i]
        local figure = bundleFigure(item, memo)
        local have = math.min(quantity, carriedOf(item))
        figures[i], haves[i] = figure or false, have
        wholes[i] = figure and figure.copper * quantity or false
        if have == quantity then
            costs[i] = 0
        else
            costs[i] = figure and figure.copper * (quantity - have) or false
        end
        if costs[i] then costed = costed + 1 end
        if wholes[i] then
            ranked = ranked + 1
            if cheapest == nil or cheaper(row, i, cheapest) then cheapest = i end
        end
    end
    local own = BBB:CraftQuote(id, memo)
    if costed == 0 or not BBB:CraftQuotesUsable(memo) then return end
    for i = 1, bundles do
        if costs[i] and costs[i] > 0 then
            moneys[i] = money(costs[i])
            if moneys[i] == nil then return end
        end
    end
    -- Bundles all carried whole cost nothing to fill: none is cheaper than another.
    local buying = false
    for i = 1, bundles do
        if costs[i] and costs[i] > 0 then buying = true end
    end
    local marked = ranked > 1 and buying
    local favor, odd = row.favor, row.odd
    local perFavor = nil
    if favor and cheapest and not (type(odd) == "table" and odd[row[2 * cheapest - 1]]) then
        local total = wholes[cheapest] + (own and own.copper or 0)
        if total > 0 then
            perFavor = money(rounded(total / favor))
            if perFavor == nil then return end
        end
    end
    -- The crate's own figure and the cheapest bundle's are behind the cost per Favor, every
    -- figure the mark weighs behind the mark, and a bundle carried whole behind nothing else.
    local n = 0
    for i = 1, bundles do
        if haves[i] < row[2 * i] or (marked and wholes[i]) then n = note(n, figures[i] or nil) end
    end
    if perFavor then
        if haves[cheapest] == row[2 * cheapest] then n = note(n, figures[cheapest] or nil) end
        n = note(n, own)
    end
    local stamp = nil
    if n > 0 then
        stamp = stampOf(n)
        if stamp == nil then return end
    end
    local held = favorHeld()
    local heldLine = held and BBB.FormatLabel("WAYLAID_FAVOR_HELD", "%s: %d", favorWord(), held)
        or nil
    tooltip:AddLine(label("WAYLAID_FILL_LEAD", "BootyBayBroker · fill with"), 1, 0.82, 0)
    local mr, mg, mb = ink("text.mid", 0.73, 0.71, 0.66)
    for i = 1, bundles do
        local figure, quantity, have = figures[i], row[2 * i], haves[i]
        local text, right = words[i], DASH
        if have == quantity then
            right = label("WAYLAID_CARRIED", "Carried")
        else
            if have > 0 then
                text = BBB.FormatLabel("WAYLAID_HAVE", "%s · %d/%d", text, have, quantity)
            end
            if figure then
                text = basisWords(text, figure)
                right = moneys[i]
            end
        end
        if marked and i == cheapest then
            text = BBB.FormatLabel("WAYLAID_CHEAPEST", "%s · cheapest", text)
            tooltip:AddDoubleLine(INDENT .. text, right, 1, 1, 1, 1, 1, 1)
        elseif right == DASH then
            tooltip:AddDoubleLine(INDENT .. text, DASH, mr, mg, mb, mr, mg, mb)
        else
            tooltip:AddDoubleLine(INDENT .. text, right, mr, mg, mb, 1, 1, 1)
        end
    end
    if perFavor then
        local text
        if own then
            text = BBB.FormatLabel("WAYLAID_PER_FAVOR_WITH", "per %s (%d), with the crate",
                favorWord(), favor)
        else
            text = BBB.FormatLabel("WAYLAID_PER_FAVOR_FILL", "per %s (%d), fill only",
                favorWord(), favor)
        end
        addFigureRow(tooltip, text, perFavor)
    end
    if heldLine then tooltip:AddLine(INDENT .. heldLine, mr, mg, mb) end
    finish(tooltip, stamp, id)
end

local function drawWrit(tooltip, id, row)
    local memo = BBB:CraftQuoteMemo()
    local item = BBB:CraftQuote(row[2], memo, true)
    local own = BBB:CraftQuote(id, memo)
    if item == nil or not BBB:CraftQuotesUsable(memo) then return end
    local stamp = stampOf(note(note(0, item), own))
    if stamp == nil then return end
    local reputation, asked = row[1], row[4]
    local order = item.copper * asked
    local itemMoney = money(order)
    local perPoint = money(rounded((order + (own and own.copper or 0)) / reputation))
    if itemMoney == nil or perPoint == nil then return end
    local lead
    if asked > 1 then
        lead = BBB.FormatLabel("WAYLAID_WRIT_LEAD_COUNT", "BootyBayBroker · ordered items (%d)",
            asked)
    else
        lead = label("WAYLAID_WRIT_LEAD", "BootyBayBroker · ordered item")
    end
    lead = basisWords(lead, item)
    tooltip:AddDoubleLine(lead, itemMoney, 1, 0.82, 0, 1, 1, 1)
    local text
    if own then
        text = BBB.FormatLabel("WAYLAID_PER_REP_WITH", "per reputation (%d), with the writ",
            reputation)
    else
        text = BBB.FormatLabel("WAYLAID_PER_REP_ITEM", "per reputation (%d), item only",
            reputation)
    end
    addFigureRow(tooltip, text, perPoint)
    finish(tooltip, stamp, id)
end

-- ── The hook ────────────────────────────────────────────────────────────────

-- The player's tooltip switches as this block reads them: the price line's, then its own,
-- on until switched off, then the key the price lines wait for (Tooltip.lua). Read inside a
-- containment: AceDB's section read can raise.
local function switchedOn(addon)
    local preference = callable(addon.ProfileTable) and addon:ProfileTable("tooltip") or nil
    return type(preference) == "table" and preference.enabled and preference.crates ~= false
        and (not callable(addon.TooltipKeyHeld) or addon:TooltipKeyHeld()) and true or false
end

local function onItem(tooltip, data)
    if BBB:TooltipOwnerIsBare(tooltip) then return end
    if tooltip ~= rawget(_G, "GameTooltip") and tooltip ~= rawget(_G, "ItemRefTooltip") then return end
    if type(data) ~= "table" then return end
    local okId, rawId = pcall(fieldOf, data, "id")
    local id = okId and BBB.PlainValue(rawId) or nil
    if type(id) ~= "number" then return end
    local crate, writ = CRATES[id], WRITS[id]
    if crate == nil and writ == nil then return end
    if not BBB.IN_GAME_PRICE_DELIVERY_ENABLED then return end
    local okSwitch, on = pcall(switchedOn, BBB)
    if not (okSwitch and on) then return end
    if not (callable(BBB.CraftQuoteMemo) and callable(BBB.CraftQuote)
        and callable(BBB.CraftQuotesUsable) and callable(BBB.CraftOldestText)) then
        return
    end
    if crate then
        pcall(drawCrate, tooltip, id, crate, data)
    else
        pcall(drawWrit, tooltip, id, writ)
    end
end

--- Whether this client draws the block: the modern item tooltip and a table to price from.
function BBB:WaylaidTooltipOffered()
    return BBB.HAS_MODERN_TOOLTIP == true and (next(CRATES) ~= nil or next(WRITS) ~= nil)
end

local registered = false

--- Registers the block's item post-call once, after Tooltip.lua's, so it draws under it.
function BBB:InitWaylaidTooltip()
    if registered or not self:WaylaidTooltipOffered() then return end
    local processor, enum = rawget(_G, "TooltipDataProcessor"), rawget(_G, "Enum")
    local types = type(enum) == "table" and enum.TooltipDataType or nil
    local item = type(types) == "table" and types.Item or nil
    if type(processor) ~= "table" or not callable(processor.AddTooltipPostCall) or item == nil then
        return
    end
    registered = true
    pcall(processor.AddTooltipPostCall, item, onItem)
end
