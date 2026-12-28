-- Retail. Saving changes the recipe and its queued materials. Only the separate Craft press casts.
local _, BBB = ...
local UI, label = BBB.UI, BBB.LocaleLabel
local WIDTH, PAD, ROW, PAGE = 596, 16, 32, 6
local popup, paint

local function show(frame, on)
    if on then frame:Show() else frame:Hide() end
end

local function fail()
    popup.warning:SetUntrusted(label("CRAFT_QUALITY_CHANGED", "Check quality and materials again."))
    popup.save:SetReason("CRAFT_QUALITY_CHANGED", "Check quality and materials again.")
end

local function update(picks, apply)
    local frame = popup
    local memo = BBB:CraftQuoteMemo(BBB:CraftOverlayBasis(), nil, true)
    local plan = BBB:CraftQualityPreview(frame.key, picks, apply, memo)
    if not plan then
        if frame.plan then paint(frame.plan, memo) end
        fail()
        return
    end
    paint(plan, memo)
end

local function choose(slot, which)
    local plan, picks = popup.plan, {}
    for i, pick in pairs(plan.picks) do picks[i] = pick end
    picks[slot.index] = which == 0 and {} or { [which] = slot.amounts[which] }
    -- Changing grades never turns Concentration on.
    update(picks, false)
end

local function refresh()
    if not popup.plan then return end
    local memo = BBB:CraftQuoteMemo(BBB:CraftOverlayBasis(), nil, true)
    -- Keep the unsaved picks only while the game still quotes the same result and spend.
    local plan = BBB:CraftQualityRead(popup.key, memo, popup.plan.token)
    if plan then paint(plan, memo) else popup:Hide() end
end

local function changePage(by)
    popup.page = math.max(1, math.min(popup.pages, popup.page + by))
    refresh()
end

local function text(parent, x, y, width, font, color, align)
    return UI.Label(parent, { font = font or "body", color = color or "text.hi", width = width,
        justify = align or "LEFT", point = { "TOPLEFT", parent, "TOPLEFT", x, -y } })
end

local function money(parent, x, y, width)
    return UI.MoneyText(parent, { width = width, mode = "table",
        point = { "TOPLEFT", parent, "TOPLEFT", x, -y } })
end

local function line(frame, i)
    local row = UI.Frame(frame, { width = WIDTH - 2 * PAD, height = ROW - 2, bg = "bg.row",
        point = { "TOPLEFT", frame, "TOPLEFT", PAD, -104 - (i - 1) * ROW } })
    row.icon = UI.ItemCell(row, { width = 24, size = 24, showName = false,
        point = { "LEFT", row, "LEFT", 2, 0 } })
    row.pick = UI.Dropdown(row, { dynamic = true, width = 304, height = 26, maxRows = 7,
        point = { "LEFT", row, "LEFT", 32, 0 }, onSelect = function(which)
            if row.slot and which >= 0 then choose(row.slot, which) end
        end })
    row.fixed = text(row, 40, 7, 296)
    row.have = text(row, 340, 7, 76, "num", "text.mid", "RIGHT")
    row.price = money(row, 420, 7, 138)
    row:EnableMouse(true)
    UI.AttachTooltip(row, { bodyFn = function()
        return row.figure and BBB:CraftFigureText(row.figure, true)
    end })
    return row
end

local function build(parent)
    local frame = UI.Frame(parent, { width = WIDTH, height = 480, bg = "bg.window",
        border = "line.hard", strata = "DIALOG", point = { "CENTER", _G.UIParent, "CENTER", 0, 0 } })
    frame:Hide()
    frame:EnableMouse(true)
    frame:SetClampedToScreen(true)
    frame:SetToplevel(true)
    frame.title = text(frame, PAD, 14, WIDTH - 2 * PAD, "head", "text.head")
    frame.skill = text(frame, PAD, 41, WIDTH - 2 * PAD, "body", "text.mid")
    frame.materials = text(frame, PAD, 81, 222, "small", "text.mid")
    frame.materials:SetUntrusted(label("CRAFT_TAB_MATERIALS", "Materials"))
    frame.held = text(frame, PAD + 302, 81, 114, "small", "text.mid", "RIGHT")
    frame.held:SetUntrusted(label("CRAFT_LEVEL_COL_HAVE_NEED", "Have / Need"))
    frame.each = text(frame, PAD + 420, 81, 138, "small", "text.mid", "RIGHT")
    frame.each:SetUntrusted(label("CRAFT_FIGURE_EACH", "Each"))
    frame.prev = UI.Button(frame, { kind = "ghost", width = 26, height = 24,
        point = { "TOPLEFT", frame, "TOPLEFT", PAD + 184, -76 }, onClick = function() changePage(-1) end })
    frame.next = UI.Button(frame, { kind = "ghost", width = 26, height = 24,
        point = { "TOPLEFT", frame, "TOPLEFT", PAD + 264, -76 }, onClick = function() changePage(1) end })
    frame.prev:SetUntrusted("<")
    frame.next:SetUntrusted(">")
    frame.position = text(frame, PAD + 210, 81, 54, "small", "text.mid", "CENTER")
    frame.rows = {}
    for i = 1, PAGE do frame.rows[i] = line(frame, i) end
    frame.base = UI.Frame(frame, { width = WIDTH - 2 * PAD, height = 204,
        point = { "BOTTOMLEFT", frame, "BOTTOMLEFT", PAD, PAD } })
    local base = frame.base
    frame.toggle = UI.Button(base, { kind = "secondary", fit = true, height = 26,
        point = { "TOPLEFT", base, "TOPLEFT", 0, 0 }, onClick = function()
            update(frame.plan.picks, not frame.plan.apply)
        end })
    frame.points = text(base, 318, 5, 246, "body", "text.mid", "RIGHT")
    frame.stats = UI.Label(base, { font = "small", color = "text.mid", width = WIDTH - 2 * PAD,
        wrap = true, maxLines = 2, point = { "TOPLEFT", base, "TOPLEFT", 0, -35 } })
    frame.metrics = {}
    for i, name in ipairs({ label("CRAFT_FIGURE_COST", "Cost per craft"),
        label("CRAFT_FIGURE_PROFIT_ONE", "Profit per craft"),
        label("CRAFT_QUALITY_POINT", "Profit per point") }) do
        local x = (i - 1) * 190
        local card = UI.Frame(base, { width = 184, height = 52, bg = "bg.row",
            point = { "TOPLEFT", base, "TOPLEFT", x, -78 } })
        card.title = text(card, 6, 5, 172, "small", "text.mid", "RIGHT")
        card.title:SetUntrusted(name)
        card.amount = money(card, 6, 26, 172)
        frame.metrics[i] = card
    end
    frame.warning = text(base, 0, 141, WIDTH - 2 * PAD, "small", "text.mid")
    frame.save = UI.Button(base, { key = "SHOP_LIST_SAVE", fallback = "Save", kind = "primary",
        minWidth = 92, fit = true, height = 28, point = { "BOTTOMRIGHT", base, "BOTTOMRIGHT", 0, 0 },
        onClick = function()
            if BBB:CraftQualitySelect(frame.key, frame.plan.token) then frame:Hide() else fail() end
        end })
    frame.close = UI.Button(base, { caption = "CLOSE", fit = true, height = 28,
        point = { "RIGHT", frame.save, "LEFT", -8, 0 }, onClick = function() frame:Hide() end })
    frame.reset = UI.Button(base, { key = "CRAFT_QUALITY_CHEAPEST", fallback = "Lowest cost",
        fit = true, height = 28, point = { "BOTTOMLEFT", base, "BOTTOMLEFT", 0, 0 },
        onClick = function() update(nil, false) end })
    frame:HookScript("OnHide", function()
        if UI.ReleaseEscape then UI.ReleaseEscape(frame) end
        UI.StandDownPriceRetraction(frame)
        for _, row in ipairs(frame.rows) do
            row.pick:Close()
            row.figure = nil
            row.price:SetCopper(nil)
        end
        for _, card in ipairs(frame.metrics) do card.amount:SetCopper(nil) end
        frame.plan, frame.key = nil, nil
        -- Hiding a parent also fires OnHide, but leaves its children marked shown.
        if BBB.PlainValue(frame:IsShown()) then frame:Hide() end
    end)
    return frame
end

local function itemName(which)
    local api = rawget(_G, "C_TradeSkillUI")
    local rank = BBB.PlainValue(BBB.ClientCall(api and api.GetItemReagentQualityByItemInfo, which))
    local name = BBB:CraftReagentName({ itemId = which })
    if name == label("CRAFT_ITEM_PENDING", "loading…") then name = "#" .. which end
    if type(rank) == "number" and rank >= 1 and rank <= 10 then
        return BBB.FormatLabel("CRAFT_QUALITY_RANK", "Quality %d", rank) .. BBB.JoinSeparator() .. name
    end
    return name
end

local function drawSlot(row, slot, picks, prices, carried)
    local list, selected, mixed = {}, nil, {}
    if not slot.required then
        local none = label("UI_SETTINGS_HIDDEN_NONE", "None")
        if type(slot.title) == "string" and slot.title ~= "" then none = slot.title .. BBB.JoinSeparator() .. none end
        list[1] = { id = 0, untrusted = none }
    end
    for _, which in ipairs(slot.options) do
        list[#list + 1] = { id = which, untrusted = itemName(which) }
        if picks[which] then
            selected = which
            mixed[#mixed + 1] = picks[which] .. " × " .. itemName(which)
        end
    end
    if #mixed > 1 then
        selected = -1
        list[#list + 1] = { id = selected, untrusted = table.concat(mixed, " + ") }
    end
    row.slot = slot
    row.pick:SetItems(list, selected or 0)
    show(row.pick, #list > 1)
    show(row.fixed, #list == 1)
    row.fixed:SetUntrusted(#list == 1 and list[1].untrusted or nil)
    if selected and selected > 0 then
        row.icon:BindItem(selected)
        local have = BBB:CraftMaterialCount("i:" .. selected, carried.byId[selected])
        row.have:SetUntrusted(("%d / %d"):format(have, picks[selected]))
        row.figure = prices[selected]
        row.price:SetCopper(row.figure and row.figure.copper)
    else
        row.figure = nil
        row.icon:SetItem(nil)
        row.have:SetUntrusted(nil)
        row.price:SetUntrusted(nil)
    end
end

paint = function(plan, memo)
    local frame, spec = popup, plan.spec
    frame.plan = plan
    if BBB:CraftQueueQty(frame.key) > 0 then
        frame.save:SetKey("CRAFT_QUALITY_UPDATE", "Update queue")
    else
        frame.save:SetKey("SHOP_LIST_SAVE", "Save")
    end
    frame.title:SetUntrusted(BBB:CraftQualityText(plan) .. BBB.JoinSeparator() .. (spec.name or ""))
    local details = {}
    if plan.skill and plan.difficulty then
        details[#details + 1] = BBB.FormatLabel("CRAFT_QUALITY_SKILL", "Skill %d · Difficulty %d",
            plan.skill, plan.difficulty)
    end
    details[#details + 1] = plan.makes .. " × " .. BBB:CraftReagentName({ itemId = plan.output })
    frame.skill:SetUntrusted(table.concat(details, BBB.JoinSeparator()))
    local stats = {}
    for _, stat in ipairs(plan.stats) do
        stats[#stats + 1] = ("%s %.1f%%"):format(stat.name, stat.percent)
    end
    frame.stats:SetUntrusted(table.concat(stats, BBB.JoinSeparator()))
    local slots = spec.slots
    frame.pages = math.ceil(#slots / PAGE)
    frame.page = math.min(frame.page, frame.pages)
    frame:SetHeight(332 + math.min(#slots, PAGE) * ROW)
    show(frame.prev, frame.page > 1)
    show(frame.next, frame.page < frame.pages)
    frame.position:SetUntrusted(frame.pages > 1 and frame.page .. " / " .. frame.pages or nil)
    local totals = BBB:CraftRowMath({ key = frame.key, reagents = plan.reagents, outputItemId = plan.output,
        outputQty = plan.makes, outlet = true, typed = frame.typed, allocation = plan }, memo)
    local usable = BBB:CraftQuotesUsable(memo)
    local prices = {}
    if usable then
        for _, part in ipairs(totals.parts) do prices[part.itemId] = part.figure end
    end
    local carried = BBB:CraftCarried()
    for i, row in ipairs(frame.rows) do
        local slot = slots[(frame.page - 1) * PAGE + i]
        show(row, slot)
        if slot then
            drawSlot(row, slot, plan.picks[slot.index], prices, carried)
            UI.RefreshTooltip(row)
        end
    end
    local can = plan.available and plan.cost and plan.cost > 0 and plan.available >= plan.cost
    local use = plan.apply or (plan.currency and plan.cost and plan.cost > 0)
    show(frame.toggle, use)
    frame.toggle:SetUntrusted(plan.apply and label("CRAFT_QUALITY_OFF", "Remove Concentration")
        or BBB.FormatLabel("CRAFT_QUALITY_USE", "Use %d Concentration", plan.cost or 0))
    frame.points:SetUntrusted(plan.available and BBB.FormatLabel("CRAFT_QUALITY_HAVE", "%d available", plan.available) or nil)
    if plan.apply or can then frame.toggle:SetReason(nil)
    else frame.toggle:SetReason("CRAFT_QUALITY_LOW", "Not enough Concentration.") end
    frame.metrics[1].amount:SetCopper(usable and totals.cost or nil)
    frame.metrics[2].amount:SetSignedCopper(usable and totals.profit or nil)
    frame.metrics[3].amount:SetSignedCopper(usable and totals.perPoint or nil)
    local age, said = BBB:CraftRowAgeText({ math = totals, figures = usable })
    local note = said or age
    if usable and totals.missing then
        note = BBB.FormatLabel("CRAFT_FIGURE_COST_MISSING", "no price for %s", itemName(totals.missing))
    end
    if plan.apply and not can then
        frame.save:SetReason("CRAFT_QUALITY_LOW", "Not enough Concentration.")
        note = label("CRAFT_QUALITY_LOW", "Not enough Concentration.")
    else
        frame.save:SetReason(nil)
    end
    frame.warning:SetUntrusted(note)
    if usable then UI.ArmPriceRetraction(frame, refresh)
    else UI.StandDownPriceRetraction(frame) end
end

local function open(button)
    local memo = BBB:CraftQuoteMemo(BBB:CraftOverlayBasis(), nil, true)
    local plan = BBB:CraftQualityRead(button.key, memo)
        or BBB:CraftQualityPreview(button.key, nil, false, memo)
    if not plan then return end
    popup = popup or build(button:GetParent())
    if popup:GetParent() ~= button:GetParent() then
        popup:Hide()
        popup:SetParent(button:GetParent())
    end
    popup.key, popup.page, popup.typed = button.key, 1, button.typed
    paint(plan, memo)
    popup:Show()
    popup:Raise()
    if UI.HoldEscape then UI.HoldEscape(popup, function(held) held:Hide() end) end
end

function UI.CraftQualityButton(panel, row, edge)
    local button = panel.quality
    if not row or row.learnRow or not panel.head or not (row.allocation or row.qualityBlocked) then
        if button then button:Hide() end
        if popup and button and popup:GetParent() == button:GetParent() then popup:Hide() end
        return nil
    end
    local key = row.recipeKey or row.key
    if popup and popup.key ~= key then popup:Hide() end
    if not button then
        local host = edge and edge:GetParent() or panel.qualityHost or panel.head
        button = UI.Button(host, { kind = "secondary", fit = true, height = UI.WINDOW_HIT_TARGET,
            key = "CRAFT_QUALITY", fallback = "Quality", point = edge and { "RIGHT", edge, "LEFT", -4, 0 }
                or { "RIGHT", panel.head, "RIGHT", 0, 0 }, onClick = open })
        panel.quality = button
    end
    button.key, button.typed = key, row.origin ~= "local"
    button:Show()
    if popup and popup.key == key then
        popup.typed = button.typed
        refresh()
    end
    if row.qualityBlocked and not BBB:CraftQualityPreview(key, nil, false) then
        button:SetReason("CRAFT_QUALITY_CHANGED", "Check quality and materials again.")
    else
        button:SetReason(nil)
    end
    return button
end

function UI.CraftQualityFrame() return popup end
