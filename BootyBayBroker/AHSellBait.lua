-- Retail and WoW Forever: the game's Sell tab fills in the cheapest listing, bait or not
-- (BaitListing.lua). Past a bait the box gets the next price, and a line under Create Auction says
-- so. Only post-hooks and `HookScript`, and no field on a Blizzard table. The one write is
-- `PriceInput:SetAmount`, never over a price the player set or a stack they locked.

local _, BBB = ...

local BLIZZARD_ADDON = "Blizzard_AuctionHouseUI"

-- From Blizzard_AuctionHouseSellFrame.xml: the sell frame is 363 wide with padding of 11 and 10,
-- and has 120 free under the Create Auction button.
local LINE = { DROP = -8, HEIGHT = 12, WIDTH = 342, FONT = "GameFontNormalSmall", LEVEL = 10,
    COLOR = { 1, 0.6, 0.2 } }

local function callable(value) return type(value) == "function" end

-- A contained call on an object that is not ours: `ok, result`.
local function call(object, method, ...)
    if type(object) ~= "table" then return false end
    local ok, fn = pcall(function() return object[method] end)
    if not ok or not callable(fn) then return false end
    return pcall(fn, object, ...)
end

local function field(object, name)
    if type(object) ~= "table" then return nil end
    local ok, value = pcall(function() return object[name] end)
    if ok then return value end
    return nil
end

local function answer(object, method, ...)
    local ok, value = call(object, method, ...)
    if ok then return value end
    return nil
end

-- A whole number above zero, else nil. A secret value counts as none.
local function copper(value)
    value = tonumber(BBB.PlainValue(value))
    if not value or value ~= value or value < 1 or value >= 2 ^ 53
        or value ~= math.floor(value) then
        return nil
    end
    return value
end

local function amountOf(input)
    local value = tonumber(BBB.PlainValue(answer(input, "GetAmount")))
    if not value or value ~= value then return nil end
    return value
end

local function ns(name)
    local value = rawget(_G, name)
    if type(value) == "table" then return value end
    return nil
end

local function api(space, name)
    local t = ns(space)
    local fn = t and field(t, name) or nil
    if callable(fn) then return fn end
    return nil
end

local function ask(method, ...)
    local fn = BBB[method]
    if not callable(fn) then return nil end
    local ok, value = pcall(fn, BBB, ...)
    if ok then return value end
    return nil
end

-- ── State ───────────────────────────────────────────────────────────────────

local state = {
    installed = false,
    -- A hook could not be installed, so the file does nothing.
    broken = false,
    host = nil,
    frame = nil,
    watcher = nil,
    line = nil,
    -- Our own `SetAmount` is running, so its OnTextChanged is ours.
    writing = false,
    -- A look is due on the next frame.
    pending = false,
    -- Blizzard's pricing pass is running. A change to the box outside it is not Blizzard's.
    inPass = false,
    -- What the item lock says about the slot, first on the line; nil for nothing.
    held = nil,
    -- Retail's item Sell page, and the frame the line stands under now.
    itemFrame = nil,
    lineOn = nil,
    -- One item put in the slot: `location`, `box` (the figure this file last saw there), `ours`
    -- (that figure is this file's) and `player` (the player set the box, so it is never written
    -- again).
    slot = nil,
}

-- ── What the list holds ─────────────────────────────────────────────────────

local function itemLocation(frame)
    local ok, location = call(frame, "GetItem")
    if ok and type(location) == "table" then return location end
    return nil
end

local function itemIdOf(location)
    local read = api("C_Item", "GetItemID")
    if not read then return nil end
    local ok, id = pcall(read, location)
    return ok and copper(id) or nil
end

-- Returns the other sellers' price levels, cheapest first, with the player's own units in `own`;
-- the first price whoever holds it, which is what Blizzard fills in; and true where the reading is
-- incomplete, so no price may go down on it. A level whose owner could not be read counts in full
-- and is marked.
local function levelsOf(itemId)
    local count, info = api("C_AuctionHouse", "GetNumCommoditySearchResults"),
        api("C_AuctionHouse", "GetCommoditySearchResultInfo")
    if not count or not info or not callable(BBB.AHSearchModernRowShare) then
        return nil, nil, true
    end
    local ok, n = pcall(count, itemId)
    n = ok and tonumber(BBB.PlainValue(n)) or 0
    local cap = math.max(1, math.floor(tonumber(BBB.AH_SEARCH_MAX_ROWS) or 200))
    local levels, own, first, cut, before = {}, {}, nil, false, nil
    for index = 1, math.min(n, cap) do
        local okRow, row = pcall(info, itemId, index)
        local unit = okRow and type(row) == "table" and copper(row.unitPrice) or nil
        local quantity = unit and copper(row.quantity) or nil
        if not quantity then cut = true break end
        if first == nil then first = unit end
        local okShare, ours, competing, unread = pcall(BBB.AHSearchModernRowShare, BBB, row, true)
        if not okShare or ours == nil then cut = true break end
        competing = ours ~= true and (unread and quantity or copper(competing)) or nil
        if before and unit < before then cut = true break end
        before = unit
        local last = levels[#levels]
        if competing then
            if last and last.unit == unit then
                last.units = last.units + competing
            else
                last = { unit = unit, units = competing }
                levels[#levels + 1] = last
            end
            if unread then last.unread = true end
        end
        local mine = quantity - (competing or 0)
        if mine > 0 then own[#own + 1] = { unit = unit, units = mine } end
    end
    if #own > 0 then levels.own = own end
    if not cut then
        local full = api("C_AuctionHouse", "HasFullCommoditySearchResults")
        if full then
            local okFull, all = pcall(full, itemId)
            cut = not okFull or BBB.PlainValue(all) ~= true
        end
    end
    return levels, first, cut
end

-- ── The line ────────────────────────────────────────────────────────────────

local function hideTip()
    local tip = ns("GameTooltip")
    if not tip or not state.line then return end
    -- Hide the tooltip only while it still belongs to the line.
    local okOwner, owner = call(tip, "GetOwner")
    local okSame, same = pcall(rawequal, owner, state.line.frame)
    if okOwner and okSame and same then call(tip, "Hide") end
end

local function showTip(holder)
    local verdict = state.line and state.line.verdict or nil
    local tip = ns("GameTooltip")
    if not tip or type(verdict) ~= "table" then return end
    local low, wall = ask("FormatMoneyIcons", verdict.lowCopper),
        ask("FormatMoneyIcons", verdict.wallCopper)
    if type(low) ~= "string" or type(wall) ~= "string" then return end
    call(tip, "SetOwner", holder, "ANCHOR_TOP")
    call(tip, "AddLine", BBB.FormatLabel("SELL_BAIT_HOVER_LOW", "Cheapest: %s at %s",
        tostring(verdict.lowUnits or verdict.units), low), 1, 1, 1)
    call(tip, "AddLine", BBB.FormatLabel("SELL_BAIT_HOVER_NEXT", "Next price: %s at %s",
        tostring(verdict.nextUnits or verdict.wallUnits), wall), 1, 1, 1)
    call(tip, "Show")
end

local function lineParts()
    if state.line ~= nil then return state.line or nil end
    state.line = false
    local create, parent = rawget(_G, "CreateFrame"), rawget(_G, "UIParent")
    if not callable(create) or parent == nil then return nil end
    local ok, holder = pcall(create, "Frame", nil, parent)
    if not ok or type(holder) ~= "table" then return nil end
    local okText, text = call(holder, "CreateFontString", nil, "OVERLAY", LINE.FONT)
    if not okText or type(text) ~= "table" then return nil end
    call(holder, "SetSize", LINE.WIDTH, LINE.HEIGHT)
    call(text, "SetAllPoints", holder)
    call(text, "SetJustifyH", "CENTER")
    call(text, "SetJustifyV", "TOP")
    call(text, "SetWordWrap", false)
    call(text, "SetTextColor", LINE.COLOR[1], LINE.COLOR[2], LINE.COLOR[3])
    call(holder, "EnableMouse", true)
    call(holder, "SetScript", "OnEnter", showTip)
    call(holder, "SetScript", "OnLeave", hideTip)
    call(holder, "Hide")
    state.line = { frame = holder, text = text }
    return state.line
end

local function hideLine()
    local parts = state.line
    state.lineOn = nil
    if parts then
        hideTip()
        parts.verdict, parts.shown = nil, false
        call(parts.frame, "Hide")
        call(parts.text, "SetText", "")
    end
end

local function showLine(frame, words, verdict)
    if state.held ~= nil then
        words = words and BBB.FormatLabel("AUC_STATUS_JOIN", "%s · %s", state.held, words)
            or state.held
    end
    local parts = lineParts()
    local button = field(frame, "PostButton")
    if not parts or type(button) ~= "table" or type(words) ~= "string" then
        hideLine()
        return
    end
    local holder = parts.frame
    call(holder, "ClearAllPoints")
    call(holder, "SetPoint", "TOP", button, "BOTTOM", 0, LINE.DROP)
    local strata = answer(state.host, "GetFrameStrata")
    if type(strata) == "string" then call(holder, "SetFrameStrata", strata) end
    local level = tonumber(BBB.PlainValue(answer(button, "GetFrameLevel")))
    if level then call(holder, "SetFrameLevel", level + LINE.LEVEL) end
    parts.verdict, parts.shown = verdict, true
    call(parts.text, "SetText", words)
    call(holder, "Show")
    state.lineOn = frame
end

-- A locked stack gets no price of ours.
local function ownHeld(frame)
    local C = BBB.Containers
    local location = itemLocation(frame)
    if type(C) ~= "table" or location == nil
        or BBB.PlainValue(answer(location, "IsValid")) ~= true then
        return false
    end
    local ok, bag, slot = call(location, "GetBagAndSlot")
    bag, slot = BBB.PlainValue(bag), BBB.PlainValue(slot)
    return ok and type(bag) == "number" and type(slot) == "number" and C.playerHeld(bag, slot)
end

-- On WoW Forever `AHSellSlot.lua` says this under the price box instead.
local function heldWords(frame)
    local C = BBB.Containers
    if (callable(BBB.InitAHSellSlot) and not callable(BBB.RetailVariantName)) or type(C) ~= "table"
        or BBB.PlainValue(answer(frame, "IsVisible")) ~= true then
        return nil
    end
    local location = itemLocation(frame)
    if location == nil or BBB.PlainValue(answer(location, "IsValid")) ~= true then return nil end
    local ok, bag, slot = call(location, "GetBagAndSlot")
    bag, slot = BBB.PlainValue(bag), BBB.PlainValue(slot)
    if not ok or type(bag) ~= "number" or type(slot) ~= "number" then return nil end
    if C.playerHeld(bag, slot) then
        return BBB.LocaleLabel("ITEM_LOCK_THIS_STACK", "This item is locked.")
    end
    local id = itemIdOf(location)
    if id and C.playerHeldKey("i:" .. id) then
        return BBB.LocaleLabel("ITEM_LOCK_OTHER_STACK", "Another stack is locked.")
    end
    return nil
end


local function skippedWords(verdict)
    return BBB.FormatLabel("SELL_BAIT_SKIPPED", "BootyBayBroker · skipped %s listed %s%% lower",
        tostring(verdict.farUnits or verdict.units), tostring(verdict.percent))
end

local function warningWords(verdict)
    return BBB.FormatLabel("SELL_BAIT_WARN",
        "BootyBayBroker · %s listed %s%% under the next price",
        tostring(verdict.farUnits or verdict.units), tostring(verdict.percent))
end

-- ── The pass ────────────────────────────────────────────────────────────────

local function autoPopulates()
    local auto = api("C_AuctionHouse", "ShouldAutoPopulatePrice")
    if not auto then return false end
    local ok, populates = pcall(auto)
    return ok and populates == true
end

local function write(input, value)
    state.writing = true
    call(input, "SetAmount", value)
    state.writing = false
end

-- `pass`: called inside Blizzard's `UpdatePriceSelection`, so `GetSearchResultPrice` is that pass's
-- own pick. A price the player set is only read.
local function evaluate(frame, pass)
    local input = field(frame, "PriceInput")
    local location = BBB.PlainValue(answer(frame, "IsVisible")) == true and itemLocation(frame)
        or nil
    if location == nil or type(input) ~= "table" or answer(location, "IsValid") ~= true then
        if itemLocation(frame) == nil then state.slot = nil end
        hideLine()
        return
    end
    local slot = state.slot
    if slot == nil or slot.location ~= location then
        slot = { location = location }
        state.slot = slot
    end
    local amount = amountOf(input)
    if amount == nil then
        hideLine()
        return
    end
    local locked = ownHeld(frame)
    -- Who set the box since the last look.
    if not slot.player and amount ~= slot.box then
        local pick = pass and copper(answer(frame, "GetSearchResultPrice")) or nil
        local default = tonumber(BBB.PlainValue(answer(frame, "GetDefaultPrice")))
        -- Without the default, Blizzard's figure cannot be told from the player's.
        if default == nil then
            hideLine()
            return
        end
        if amount ~= default and amount ~= pick then
            slot.player = true
        elseif slot.ours and slot.box == default and ask("BaitPercent") ~= nil and not locked then
            -- Our figure equalled the box's default, which Blizzard's pass takes for no price
            -- chosen and fills again, so ours goes back.
            write(input, slot.box)
            amount = slot.box
        else
            slot.box, slot.ours = amount, false
        end
    end
    if locked then
        hideLine()
        return
    end
    local itemId = itemIdOf(location)
    local levels, first, cut = nil, nil, true
    if itemId then levels, first, cut = levelsOf(itemId) end
    local verdict = levels and ask("BaitOfLevels", levels) or nil
    if type(verdict) ~= "table" then verdict = nil end
    if verdict == nil and levels then
        -- Past the bait only the player sells, so the price past it is their own.
        local sole = ask("BaitSoleOfLevels", levels)
        if type(sole) == "table" and copper(sole.ownCopper) then
            verdict = { levels = sole.levels, units = sole.units, lowCopper = sole.lowCopper,
                topCopper = sole.topCopper, wallCopper = sole.ownCopper,
                wallUnits = sole.ownUnits, percent = sole.percent, farUnits = sole.farUnits }
        end
    end
    if verdict then
        -- For the hover: the units at the cheapest price and at the next one.
        local low, at = levels[1], levels[verdict.levels + 1]
        verdict.lowUnits = low and low.unit == verdict.lowCopper and low.units or nil
        local nextUnits = at and at.unit == verdict.wallCopper and at.units or 0
        -- The game's list counts the player's own units at that price too.
        for _, mine in ipairs(levels.own or {}) do
            if mine.unit == verdict.wallCopper then nextUnits = nextUnits + mine.units end
        end
        verdict.nextUnits = nextUnits > 0 and nextUnits or nil
    end
    if slot.player then
        if verdict and amount >= 1 and amount <= verdict.topCopper then
            showLine(frame, warningWords(verdict), verdict)
        else
            hideLine()
        end
        return
    end
    if first == nil or not autoPopulates() then
        hideLine()
        return
    end
    -- The game's own figure: what its pass left in the box or, while ours stands there, the first
    -- level's price, which a fresh pass would pick.
    local was = slot.ours
    local game = was and first or amount
    local stands = was and slot.box or amount
    -- A figure below the bait is either the player's own listing, which is left alone, or one the
    -- game kept from an older list. A price past the bait whose seller could not be read may be the
    -- player's own: warn, never write it.
    local inBait = false
    if verdict and game <= verdict.topCopper then
        local mine = game == first
        for _, level in ipairs(levels.own or {}) do
            if level.unit == game then mine = true end
        end
        inBait = game >= verdict.lowCopper or not mine
    end
    local target = (inBait and not verdict.wallUnread) and verdict.wallCopper or game
    local setting = ask("BaitPercent")
    if was and target < stands then
        -- Never lower our price onto a bait it already passed: the units there now are the ones
        -- that bait drew. Nor on an incomplete reading, nor where the seller past the bait is
        -- unknown.
        local held = false
        for _, passed in ipairs(setting ~= nil and slot.baits or {}) do
            if target <= passed.top
                and (passed.wall - passed.low) * 100 >= setting * passed.wall then
                held = true
            end
        end
        if held or (cut and setting ~= nil) or (inBait and verdict.wallUnread) then
            if amount ~= stands then write(input, stands) end
            hideLine()
            return
        end
    end
    if target ~= amount then write(input, target) end
    slot.box, slot.ours = target, target ~= game
    if slot.ours then
        -- Kept while our figure stands, for the check above.
        local baits, known = was and slot.baits or {}, false
        for _, passed in ipairs(baits) do
            known = known or (passed.top == verdict.topCopper and passed.low == verdict.lowCopper
                and passed.wall == verdict.wallCopper)
        end
        if not known then
            if #baits >= 8 then
                -- Drop the bait with the lowest top price: it holds back the least.
                local least = 1
                for index = 2, #baits do
                    if baits[index].top < baits[least].top then least = index end
                end
                table.remove(baits, least)
            end
            baits[#baits + 1] = { top = verdict.topCopper, low = verdict.lowCopper,
                wall = verdict.wallCopper }
        end
        slot.baits = baits
        showLine(frame, skippedWords(verdict), verdict)
    else
        slot.baits = nil
        if inBait then
            showLine(frame, warningWords(verdict), verdict)
        else
            hideLine()
        end
    end
end

-- The lock's words stand alone where the look drew no line.
local function look(frame, pass)
    state.held = heldWords(frame)
    evaluate(frame, pass)
    local parts = state.line
    if state.held ~= nil and not (parts and parts.shown) then showLine(frame, nil, nil) end
end

-- ── The hooks ───────────────────────────────────────────────────────────────

-- Retail's item Sell page gets the lock's words only.
local function lookItem()
    local frame = state.itemFrame
    if frame == nil or state.broken then return end
    local ok, words = pcall(heldWords, frame)
    if ok and words ~= nil then
        state.held = words
        if not pcall(showLine, frame, nil, nil) then pcall(hideLine) end
    elseif rawequal(state.lineOn, frame) then
        pcall(hideLine)
    end
end

local function lookNow()
    local frame = state.frame
    if frame == nil or state.broken then return end
    if not pcall(look, frame, false) then pcall(hideLine) end
    lookItem()
end

local function lookLater()
    state.pending = false
    lookNow()
end

-- The client tells of a text that code set on the next frame, when neither flag stands any more. Then the box still holds
-- the figure this file last saw there; any other is another addon's, which counts as the player's.
local function toldLate(slot, userInput)
    return userInput == false and not slot.player and slot.box ~= nil
        and amountOf(field(state.frame, "PriceInput")) == slot.box
end

-- A change that is neither ours nor Blizzard's: a new item, whose location is already set when
-- `SetItem` writes the default, or else the player.
local function onBoxChanged(_, userInput)
    if state.writing or state.slot == nil or toldLate(state.slot, userInput) then return end
    -- Typing is the player's, even if a pass that raised left `inPass` set.
    if userInput == true then state.inPass = false end
    if state.inPass then return end
    local location = itemLocation(state.frame)
    if location == nil or location ~= state.slot.location then
        state.slot = nil
        hideLine()
        return
    end
    state.slot.player = true
    lookNow()
end

-- Blizzard's pricing pass starts with this call.
local function onPassStart() state.inPass = true end

local function onPriceSelection(frame)
    local ok = state.broken ~= true and pcall(look, frame, true)
    state.inPass = false
    if not ok then pcall(hideLine) end
end

-- A row chosen outside a pass is the player's pick, if the list really selected it.
local function onRowSelected(list, row)
    if state.inPass or row == nil or not rawequal(answer(list, "GetSelectedEntry"), row) then
        return
    end
    local location = itemLocation(state.frame)
    if location == nil then return end
    if state.slot == nil or state.slot.location ~= location then
        state.slot = { location = location }
    end
    state.slot.player = true
    lookNow()
end

-- Blizzard prices on the same UPDATED event, before or after this frame hears it, so look on the
-- next frame. An added page is looked at now.
local function onResults(event)
    -- A pass that raised can leave `inPass` set.
    state.inPass = false
    local frame = state.frame
    if frame == nil or state.broken or state.slot == nil then return end
    local after = api("C_Timer", "After")
    if event ~= "COMMODITY_SEARCH_RESULTS_UPDATED" or not after then return lookNow() end
    if state.pending then return end
    state.pending = true
    if not pcall(after, 0, lookLater) then
        state.pending = false
        lookNow()
    end
end

local function onHouseHidden()
    state.slot, state.inPass, state.pending = nil, false, false
    hideLine()
end

local function hookScript(object, script, fn)
    if type(object) ~= "table" then return end
    call(object, "HookScript", script, fn)
end

-- Blizzard's pricing pass, the list's selection, the three price boxes, and the frames showing and
-- hiding. Installed once.
local function install()
    if state.installed then return true end
    local host = ns("AuctionHouseFrame")
    local frame = host and field(host, "CommoditiesSellFrame") or nil
    local list = host and field(host, "CommoditiesSellList") or nil
    local hook = rawget(_G, "hooksecurefunc")
    if type(frame) ~= "table" or type(list) ~= "table" or not callable(hook)
        or not callable(field(frame, "UpdatePriceSelection"))
        or not callable(field(frame, "ClearSearchResultPrice"))
        or not callable(field(list, "SetSelectedEntry")) then
        return false
    end
    state.installed, state.host, state.frame = true, host, frame
    state.broken = not (pcall(hook, frame, "ClearSearchResultPrice", onPassStart)
        and pcall(hook, list, "SetSelectedEntry", onRowSelected)
        and pcall(hook, frame, "UpdatePriceSelection", onPriceSelection))
    local money = field(field(frame, "PriceInput"), "MoneyInputFrame")
    for _, name in ipairs({ "GoldBox", "SilverBox", "CopperBox" }) do
        hookScript(field(money, name), "OnTextChanged", onBoxChanged)
    end
    hookScript(frame, "OnShow", lookNow)
    hookScript(frame, "OnHide", hideLine)
    hookScript(host, "OnHide", onHouseHidden)
    local item = field(host, "ItemSellFrame")
    if type(item) == "table" and callable(field(item, "SetItem"))
        and pcall(hook, item, "SetItem", lookItem) then
        state.itemFrame = item
        hookScript(item, "OnShow", lookItem)
        hookScript(item, "OnHide", lookItem)
    end
    call(state.watcher, "RegisterEvent", "COMMODITY_SEARCH_RESULTS_UPDATED")
    call(state.watcher, "RegisterEvent", "COMMODITY_SEARCH_RESULTS_ADDED")
    return true
end

local function addonLoaded(name)
    local fn = api("C_AddOns", "IsAddOnLoaded") or rawget(_G, "IsAddOnLoaded")
    if not callable(fn) then return false end
    local ok, loaded = pcall(fn, name)
    return ok and (loaded == true or loaded == 1)
end

local function onWatcherEvent(_, event, payload)
    if event == "ADDON_LOADED" then
        if payload == BLIZZARD_ADDON then install() end
    elseif event == "COMMODITY_SEARCH_RESULTS_UPDATED"
        or event == "COMMODITY_SEARCH_RESULTS_ADDED" then
        onResults(event)
    end
end

-- Look again under the setting now in force.
local function onSwitched(id)
    if id ~= nil and id ~= "sell.bait" and id ~= "sell.bait.percent" then return end
    lookNow()
end

--- Blizzard_AuctionHouseUI loads on demand, so wait for it unless it is already there.
function BBB:InitAHSellBait()
    if state.watcher == nil then
        state.watcher = false
        local create = rawget(_G, "CreateFrame")
        local ok, frame = false, nil
        if callable(create) then ok, frame = pcall(create, "Frame") end
        if ok and type(frame) == "table" then
            call(frame, "SetScript", "OnEvent", onWatcherEvent)
            call(frame, "RegisterEvent", "ADDON_LOADED")
            state.watcher = frame
        end
        ask("OnPreferenceChanged", onSwitched)
        -- No price or item event follows a change of a lock.
        local C = BBB.Containers
        if type(C) == "table" and callable(C.onLockChange) then C.onLockChange(lookNow) end
    end
    if addonLoaded(BLIZZARD_ADDON) then install() end
    return state.installed
end
