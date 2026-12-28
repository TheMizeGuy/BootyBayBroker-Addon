-- The Token is a regional quote from the client, never an item in the Market's book.
local _, BBB = ...
local UI = BBB.UI
if type(UI) ~= "table" then return end

local function status()
    local ui, api = _G.C_WowTokenUI, _G.C_WowTokenPublic
    if type(ui) ~= "table" or type(api) ~= "table" or not BBB.IN_GAME_PRICE_DELIVERY_ENABLED
        or BBB.PlainValue(BBB.ClientCall(ui.ShouldDisplayInAuctionHouse)) ~= true then return end
    local ok, enabled, delay = BBB.ClientCallAll(api.GetCommerceSystemStatus)
    if not ok or BBB.PlainValue(enabled) ~= true then return end
    return api, BBB.PlainValue(delay)
end

local function amount(api)
    local price = BBB.PlainValue(BBB.ClientCall(api.GetCurrentMarketPrice))
    if type(price) ~= "number" or not (price > 0 and price < math.huge)
        or price ~= math.floor(price) then return end
    local coins = BBB:FormatMoneyIcons(price)
    if not coins then return end
    local full = UI.CompactMoney(coins, UI.CoinSize(), true)
    local gold = price % 10000 == 0 and full:match("^(.-UI%-GoldIcon.-|t)")
    return full, gold or full
end

local function name()
    local text = BBB.PlainValue(_G.TOKEN_FILTER_LABEL)
    if type(text) == "string" and text ~= "" then return BBB.SafeEcho(text, 96) end
    return BBB.LocaleLabel("MARKET_TOKEN_NAME", "WoW Token")
end

local function source()
    return BBB.LocaleLabel("MARKET_TOKEN_SOURCE", "In game (region)")
end

local function clear(self)
    self.coins, self.inline, self.observedAt = nil, nil, nil
    self.tokenStamp(nil)
    self.figure:Clear()
    self.age:SetLegend(nil)
    self:Hide()
end

local function fit(self)
    if not self.coins or not self.room then return end
    self.age:SetLegend(source(), self.observedAt)
    local quote = UI.TextWidth(self.figure)
    local age = UI.TextWidth(self.age)
    local width = quote + age + self.gap + UI.FaceRoom(quote + age) + UI.CoinSize()
    if quote <= 0 or age <= 0 or width > self.room then
        self:Hide()
        return
    end
    self:SetWidth(math.ceil(width))
    self:Show()
end

local function read(self, api, observedAt)
    if not api then return clear(self) end
    local coins, inline = amount(api)
    if not coins then return clear(self) end
    self.coins, self.inline, self.observedAt = coins, inline, observedAt
    self.tokenStamp(observedAt)
    self.figure:SetResolver(self.caption)
    fit(self)
end

local function onEvent(self, event, result)
    if not self.active then return end
    if event == "TOKEN_STATUS_CHANGED" then return read(self, status(), nil) end
    local success = BBB.PlainValue(_G.LE_TOKEN_RESULT_SUCCESS)
    if type(success) ~= "number" or BBB.PlainValue(result) ~= success then return clear(self) end
    read(self, status(), BBB:ServerNow())
end

local function close(self)
    if not self.active then return end
    self.active, self.room = nil, nil
    self:UnregisterAllEvents()
    clear(self)
end

-- Only opening the view can ask for a reading. A cached answer has no timestamp.
local function open(self)
    if self.active then return end
    self.active = true
    local api, delay = status()
    if not api or type(api.GetCurrentMarketPrice) ~= "function" then return end
    if not pcall(self.RegisterEvent, self, "TOKEN_STATUS_CHANGED")
        or not pcall(self.RegisterEvent, self, "TOKEN_MARKET_PRICE_UPDATED") then
        self:UnregisterAllEvents()
        return clear(self)
    end
    read(self, api)
    local now = BBB:ServerNow()
    if not now or type(delay) ~= "number" or not (delay > 0 and delay < math.huge) then return end
    if self.askedAt and now < self.askedAt + math.max(60, delay) then return end
    -- The game pauses updates during a Token confirmation. Before the first one its flag is nil.
    local dialog = _G.WowToken_IsWowTokenAuctionDialogShown
    if type(dialog) == "function" then
        local ok, shown = BBB.ClientCallAll(dialog)
        if not ok or (BBB.PlainValue(shown) ~= false and type(shown) ~= "nil") then return end
    end
    self.askedAt = now
    BBB.ClientCall(api.UpdateMarketPrice)
end

local function place(self, left, right, top, height, gap)
    if not self.active then return end
    self.room = right - left
    if self.right ~= right or self.top ~= top or self.gap ~= gap or self.height ~= height then
        self.right, self.top, self.gap, self.height = right, top, gap, height
        self:SetHeight(height)
        self:ClearAllPoints()
        self:SetPoint("TOPRIGHT", self:GetParent(), "TOPLEFT", right, -top)
        self.figure:ClearAllPoints()
        self.figure:SetPoint("RIGHT", self.age, "LEFT", -gap, 0)
    end
    fit(self)
end

local function tip(self, tooltip)
    if not self.coins then return end
    UI.TooltipLine(tooltip, "pair", name(), self.coins)
    UI.TooltipLine(tooltip, "note", BBB:SourceAttributionText(source(), self.observedAt), nil, true)
end

function UI.MarketToken(root, tokenStamp)
    if type(_G.C_WowTokenPublic) ~= "table" or type(_G.C_WowTokenUI) ~= "table" then return end
    local frame = UI.Frame(root, { height = 1, width = 1 })
    if not frame then return end
    frame:Hide()
    frame.tokenStamp = tokenStamp
    frame.figure = UI.Label(frame, { font = "body", color = "text.hi", justify = "RIGHT" })
    frame.age = UI.SourceAgeChip(frame, { color = "text.mid", still = true })
    if not frame.figure or not frame.age then return end
    frame.age:SetPoint("RIGHT", frame, "RIGHT", 0, 0)
    frame.caption = function() return name() .. "  " .. frame.inline end
    frame.Open, frame.Close, frame.Place, frame.Tip = open, close, place, tip
    frame:SetScript("OnEvent", onEvent)
    return frame
end
