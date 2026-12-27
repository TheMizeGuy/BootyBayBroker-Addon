-- QuestRewards.lua — a gold coin on the quest reward that brings the most gold, and on WoW Forever
-- the game's green arrow on each that is plainly better than what the character wears
-- (BBB:UpgradeGain), where a quest lets the player pick one of several items: on the game's own
-- reward buttons at the giver, at hand-in, in the quest log's window and on the map. Retail and WoW
-- Forever only: `_Mainline.toc` alone lists this file.
--
-- THE COIN. A reward is worth the larger of what a vendor pays for the whole amount and what that
-- amount brings at auction after the house's cut (BBB:StackSaleFigures). No coin before every reward
-- has loaded, on a tie, where one that can be auctioned has no price of its own, or where nothing
-- pays. THE ARROW is each reward's own, whatever the others bring, and stands nowhere the rule cannot
-- judge. Neither stands beside a currency. Both mark and never pick.
--
-- NOTHING IS WRITTEN ONTO A BLIZZARD FRAME: each mark is a frame of ours hung in its reward's
-- button, so it fades and goes with it, and is unseen where another addon replaces the window.

local _, BBB = ...

local label = BBB.LocaleLabel

local Q = {
    PREF = "quest.coin",
    MAX_CHOICES = 32, MAX_BUTTONS = 128, MAX_COUNT = 1000000, MAX_ID = 2 ^ 31 - 1,
    -- The client's busiest item events, so they are heard only while a page waits for item data.
    ITEM_EVENTS = { "GET_ITEM_INFO_RECEIVED", "ITEM_DATA_LOAD_RESULT" },
    -- Heard while a page stands whose rewards the upgrade rule weighs against what is worn.
    WORN_EVENTS = { "PLAYER_EQUIPMENT_CHANGED" },
    -- A mark's share of the icon's height, and how far it hangs over its corner: the coin's the top
    -- right one, the arrow's the top left, where the game's button draws nothing on a piece of gear
    -- (the stack count is at its foot, a reagent's quality at its left). Over the glow the game puts
    -- round a picked reward.
    SHARE = 0.45, OVER = 3, LEVELS = 3,
    ATLAS = "coin-gold", FILE = "Interface\\MoneyFrame\\UI-GoldIcon",
    -- The arrow the game's own bags draw on an upgrade, and its width for its height there.
    ARROW = "bags-greenarrow", ARROW_WIDTH = 15 / 16,
    page = nil,     -- the choice on screen (Q.open), nil where there is none
    mark = nil,     -- the coin once made
    arrows = {},    -- the arrows once made, as many as one page ever had
    events = nil,   -- the frame that hears those events, `heard` the first of each kind it does
    heard = {},
    soon = nil,     -- a look armed for the next frame
    due = nil,      -- the look armed for the instant a price closes, `{ at }`
}

local function callable(value) return type(value) == "function" end

local function plain(value) return BBB.PlainValue(value) end

local function whole(value, low, high)
    value = plain(value)
    if type(value) ~= "number" or value ~= value or value < low or value > high
        or value ~= math.floor(value) then
        return nil
    end
    return value
end

local function words(value)
    value = plain(value)
    return type(value) == "string" and value ~= "" and value or nil
end

-- ── The game's page ─────────────────────────────────────────────────────────

-- What the game's own page reads: `OFFER` at the giver and at hand-in, `LOG` for the quest selected
-- in the log window and on the map.
Q.OFFER = {
    quest = function() return _G.GetQuestID() end,
    count = function() return _G.GetNumQuestChoices() end,
    kind = function(i) return _G.GetQuestItemInfoLootType("choice", i) end,
    info = function(i) return _G.GetQuestItemInfo("choice", i) end,
    link = function(i) return _G.GetQuestItemLink("choice", i) end,
}
Q.LOG = {
    quest = function() return _G.C_QuestLog.GetSelectedQuest() end,
    count = function(quest) return _G.GetNumQuestLogChoices(quest, true) end,
    kind = function(i) return _G.GetQuestLogChoiceInfoLootType(i) end,
    info = function(i) return _G.GetQuestLogChoiceInfo(i) end,
    link = function(i) return _G.GetQuestLogItemLink("choice", i) end,
}

-- The quest is checked on the button: a log page can stay up while another quest is selected, and
-- the log's calls then answer for that one.
function Q.buttonOf(rewards, quest, i)
    local list = rewards.RewardButtons
    for n = 1, math.min(#list, Q.MAX_BUTTONS) do
        local button = list[n]
        if plain(button.type) == "choice" and plain(button.questID) == quest
            and plain(button:GetID()) == i and plain(button:IsShown()) == true then
            return button
        end
    end
    return nil
end

-- Nil where there is no choice: fewer than two rewards, or a currency among them (0 is an item).
function Q.open(rewards, inLog)
    local calls = inLog and Q.LOG or Q.OFFER
    local quest = plain(calls.quest())
    local count = quest ~= nil and whole(calls.count(quest), 2, Q.MAX_CHOICES) or nil
    if count == nil then return nil end
    local offers = {}
    for i = 1, count do
        local button = plain(calls.kind(i)) == 0 and Q.buttonOf(rewards, quest, i) or nil
        if button == nil then return nil end
        offers[i] = { button = button }
    end
    return { rewards = rewards, calls = calls, quest = quest, offers = offers, asked = {} }
end

-- All three must be known: with an unread bind type a soulbound reward would be priced at auction.
function Q.cached(item)
    local name, _, _, _, _, _, _, _, _, _, sell, _, _, bind = _G.C_Item.GetItemInfo(item)
    return words(name) ~= nil and type(plain(sell)) == "number" and type(plain(bind)) == "number"
end

function Q.read(page, i, offer)
    local _, _, count, _, _, id = page.calls.info(i)
    id, count = whole(id, 1, Q.MAX_ID), whole(count, 0, Q.MAX_COUNT)
    if id == nil or count == nil then
        -- The client cannot name it yet, so any item that loads may be this one.
        page.unnamed = true
        return
    end
    local link = words(page.calls.link(i))
    if link ~= nil and Q.cached(id) and Q.cached(link) then
        offer.id, offer.link, offer.count = id, link, math.max(1, count)
    elseif not page.asked[id] then
        page.asked[id] = true
        _G.C_Item.RequestLoadItemDataByID(id)
    end
end

-- The calls answer for the selected quest, so nothing is read once that is another.
function Q.loaded(page)
    local missing = false
    for i, offer in ipairs(page.offers) do
        if offer.id == nil and plain(page.calls.quest()) == page.quest then Q.read(page, i, offer) end
        missing = missing or offer.id == nil
    end
    return not missing
end

-- ── What a reward brings ────────────────────────────────────────────────────

-- An item's price is the cheapest of its versions, so a link that names a version counts only with
-- a price of its own, which what a single seller asks is not.
function Q.own(offer, figures)
    if figures.exact == true then return not BBB:QuoteOfOneSeller(figures.quote) end
    local id, variant, representable = BBB.Containers.ParseItemLink(offer.link)
    if id == offer.id and variant == nil and representable == true then return true end
    -- WoW Forever: an item that never comes with a suffix has one price, whatever its link carries.
    return callable(BBB.ItemRollsSuffixes) and BBB:ItemRollsSuffixes(offer.id) == false
end

-- Copper, and whether an auction price was used. Nil where the vendor price is unknown, or the item
-- can be auctioned and has no price of its own.
function Q.worth(offer, binds)
    local vendor, figures = BBB:StackSaleFigures(offer.id, offer.link, offer.count)
    if type(vendor) ~= "number" then return nil end
    if BBB:SlotNeverListable(nil, nil, offer.id, nil, binds) then return vendor, false end
    local net = type(figures) == "table" and (figures.buyoutNet or figures.marketNet) or nil
    if net == nil or not Q.own(offer, figures) then return nil end
    return math.max(vendor, net), true
end

-- The second answer says whether any reward used an auction price: the pick then lasts only as long
-- as those prices do.
function Q.best(page)
    local best, top, priced, tied, binds = nil, 0, false, false, {}
    for _, offer in ipairs(page.offers) do
        local worth, weighed = Q.worth(offer, binds)
        if worth == nil then return nil end
        priced = priced or weighed
        if worth > top then
            best, top, tied = offer, worth, false
        elseif worth == top then
            tied = true
        end
    end
    if tied then return nil end
    return best, priced
end

-- Looks again when a price source expires, because a page can stay open for hours. False where that
-- moment is unknown: then no coin may rest on such a price.
function Q.arm()
    local at, openEnded = BBB:PriceSurfaceExpiresAt()
    if type(at) ~= "number" then return openEnded == true end
    if Q.due ~= nil and Q.due.at <= at then return true end
    local now = BBB:ServerNow()
    local mine = { at = at }
    if type(now) ~= "number" or at <= now or not BBB.ClientAfter(at - now, function()
        if Q.due ~= mine then return end
        Q.due = nil
        Q.run(Q.again)
    end) then
        return false
    end
    Q.due = mine
    return true
end

-- ── What the character wears ────────────────────────────────────────────────

-- Whether the upgrade rule plainly calls the reward better than the worn piece, and whether it may once
-- something it weighs has loaded: never for goods, nor for gear whose link names no version of it, which
-- no load changes. What it raises costs the arrow alone.
function Q.better(offer)
    if select(2, BBB:ItemVersionOfLink(offer.link)) == nil then return false, false end
    local ok, gain, detail = pcall(BBB.UpgradeGain, BBB, offer.link)
    if not ok then
        if callable(BBB.NoteFault) then BBB.NoteFault("event", gain, "quest rewards") end
        return false, false
    end
    if plain(gain) == nil then return false, detail == "wait" or detail == "unread" end
    return type(detail) == "table" and plain(detail.upgrade) == true, false
end

-- ── The marks ───────────────────────────────────────────────────────────────

-- A frame with the client's own art `atlas` in it, else `file`, or nil where it has neither.
function Q.make(atlas, file)
    local atlases = _G.C_Texture
    local held = type(atlases) == "table" and callable(atlases.GetAtlasInfo)
        and type(plain(atlases.GetAtlasInfo(atlas))) == "table"
    if not held and file == nil then return nil end
    local mark = _G.CreateFrame("Frame", nil, _G.UIParent)
    mark:Hide()
    mark:EnableMouse(false)
    local art = mark:CreateTexture(nil, "OVERLAY")
    art:SetAllPoints(mark)
    if held then art:SetAtlas(atlas) else art:SetTexture(file) end
    return mark
end

-- `mark` on the reward's icon, over its top right corner or, `left`, its top left one, `wide` its width
-- for its height; away, and false, where the client keeps the button's own measures secret.
function Q.hang(mark, button, left, wide)
    local icon = button.Icon
    local height, level = plain(icon:GetHeight()), plain(button:GetFrameLevel())
    if height == nil or level == nil then
        mark:Hide()
        return false
    end
    local side, corner = math.floor(height * Q.SHARE + 0.5), left and "TOPLEFT" or "TOPRIGHT"
    mark:SetParent(button)
    mark:SetFrameLevel(level + Q.LEVELS)
    mark:SetSize(side * wide, side)
    mark:ClearAllPoints()
    mark:SetPoint(corner, icon, corner, left and -Q.OVER or Q.OVER, Q.OVER)
    mark:Show()
    return true
end

function Q.show(button)
    if Q.mark == nil then Q.mark = Q.make(Q.ATLAS, Q.FILE) end
    Q.hang(Q.mark, button, false, 1)
end

function Q.hide()
    if Q.mark ~= nil then Q.mark:Hide() end
end

-- An arrow on every reward of the page that is better than what the character wears, the rest away.
-- Answers whether one may be yet.
function Q.point(page)
    local n, waits = 0, false
    for _, offer in ipairs(page ~= nil and callable(BBB.UpgradeGain) and page.offers or {}) do
        if offer.id ~= nil then
            local better, later = Q.better(offer)
            waits = waits or later
            if better then
                local arrow = Q.arrows[n + 1] or Q.make(Q.ARROW)
                Q.arrows[n + 1] = arrow
                if arrow ~= nil and Q.hang(arrow, offer.button, true, Q.ARROW_WIDTH) then n = n + 1 end
            end
        end
    end
    for i = n + 1, #Q.arrows do Q.arrows[i]:Hide() end
    return waits
end

-- The page judged again on the next frame, once however much asks for it.
function Q.nextFrame()
    if Q.soon then return end
    local function look()
        Q.soon = nil
        Q.run(Q.again)
    end
    Q.soon = BBB.ClientAfter(0, look) or nil
    if not Q.soon then look() end
end

function Q.heardEvent(_, event, itemId)
    local id, page = plain(itemId), Q.page
    if page == nil then return end
    if event == Q.WORN_EVENTS[1] then
        -- Not in this very call: the rule may hear of the worn gear after this frame does.
        Q.nextFrame()
    elseif page.unnamed or id ~= nil and page.asked[id] then
        Q.run(Q.again)
    elseif page.unjudged then
        Q.nextFrame()
    end
end

function Q.listen(events, on)
    if on == (Q.heard[events[1]] == true) then return end
    if Q.events == nil then
        Q.events = _G.CreateFrame("Frame")
        Q.events:SetScript("OnEvent", Q.heardEvent)
    end
    for _, event in ipairs(events) do
        if on then Q.events:RegisterEvent(event) else Q.events:UnregisterEvent(event) end
    end
    Q.heard[events[1]] = on
end

-- The marks as the page stands: the coin on the reward that brings the most, an arrow on each that is an
-- upgrade, else away.
function Q.paint()
    local page, best, priced = Q.page, nil, nil
    local loaded = page ~= nil and Q.loaded(page)
    if loaded then best, priced = Q.best(page) end
    if best ~= nil and (not priced or Q.arm()) then Q.show(best.button) else Q.hide() end
    local waits = Q.point(page)
    if page ~= nil then page.unjudged = waits end
    Q.listen(Q.ITEM_EVENTS, page ~= nil and (not loaded or waits))
    Q.listen(Q.WORN_EVENTS, page ~= nil and callable(BBB.UpgradeGain))
end

-- ── When it looks ───────────────────────────────────────────────────────────

-- `fn` protected: what raised goes on the error list (/bbb errors) and leaves no page and no mark.
function Q.run(fn, ...)
    local ok, err = pcall(fn, ...)
    if ok then return end
    if callable(BBB.NoteFault) then BBB.NoteFault("event", err, "quest rewards") end
    Q.page = nil
    pcall(Q.listen, Q.ITEM_EVENTS, false)
    pcall(Q.listen, Q.WORN_EVENTS, false)
    pcall(Q.hide)
    pcall(Q.point)
end

function Q.on() return BBB:Preference(Q.PREF) == true end

-- `parent` is nil when the game redraws only the rewards. A page without rewards leaves the last
-- rewards frame shown under another parent, so the parent is checked.
function Q.drawn(parent)
    Q.page = nil
    local info = _G.QuestInfoFrame
    local rewards = type(info) == "table" and info.rewardsFrame or nil
    if rewards ~= nil and Q.on() and plain(rewards:IsShown()) == true
        and (parent == nil or rewards:GetParent() == parent) then
        Q.page = Q.open(rewards, plain(info.questLog) == true)
    end
    Q.paint()
end

-- A price, an item or the clock changed while the page is open.
function Q.again()
    if Q.page == nil then return end
    if plain(Q.page.rewards:IsVisible()) ~= true then Q.page = nil end
    Q.paint()
end

function Q.moved() Q.run(Q.again) end

-- Both are needed: `QuestInfo_Display` calls `QuestInfo_ShowRewards` through a stored reference
-- that a hook does not see, and the game calls it by name when items arrive late.
do
    local hook = rawget(_G, "hooksecurefunc")
    if callable(hook) then
        for name, fn in pairs({
            QuestInfo_Display = function(_, parent) Q.run(Q.drawn, parent) end,
            QuestInfo_ShowRewards = function() Q.run(Q.drawn) end,
        }) do
            if callable(rawget(_G, name)) then Q.run(hook, name, fn) end
        end
    end
    if callable(BBB.RegisterPriceSourcesListener) then BBB:RegisterPriceSourcesListener(Q.moved) end
    if callable(BBB.RegisterScanSnapshotListener) then BBB:RegisterScanSnapshotListener(Q.moved) end
end

-- ── The switch ──────────────────────────────────────────────────────────────

-- No AceDB default is declared: a missing value means on, and Restore defaults clears it. It shares
-- the bag value's line because every language has room there.
if callable(BBB.RegisterPreference) then
    BBB:RegisterPreference({
        id = Q.PREF, page = "game", group = "bags", kind = "toggle", default = true, beside = "bags",
        offered = function(self) return self:ProfileTable("bags") ~= nil end,
        read = function(self)
            local section = self:ProfileTable("bags")
            if section == nil then return nil end
            return section.questCoin ~= false
        end,
        write = function(self, on)
            local section = self:ProfileTable("bags")
            if section == nil then return false end
            section.questCoin = on and true or false
            return true
        end,
        reset = function(self)
            local section = self:ProfileTable("bags")
            if section == nil then return false end
            section.questCoin = nil
            return true
        end,
        apply = function() Q.run(Q.drawn) end,
        label = function() return label("PREF_QUEST_COIN_LABEL", "Quests") end,
        text = function()
            if callable(BBB.UpgradeGain) then return label("PREF_QUEST_BOTH", "Mark the best quest rewards") end
            return label("PREF_QUEST_COIN", "Mark the quest reward worth the most")
        end,
        hint = function()
            if callable(BBB.UpgradeGain) then
                return label("PREF_QUEST_BOTH_HINT",
                    "Puts a gold coin on the reward that brings the most, from a vendor or at auction"
                    .. " after the cut, and a green arrow on any better than what you wear.")
            end
            return label("PREF_QUEST_COIN_HINT",
                "Puts a gold coin on the reward that brings the most, from a vendor or at auction"
                .. " after the cut.")
        end,
    })
end
