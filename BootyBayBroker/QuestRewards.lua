-- QuestRewards.lua — a gold coin on the quest reward that brings the most gold, where a quest
-- lets the player pick one of several items: on the game's own reward buttons at the giver, at
-- hand-in, in the quest log's window and on the map. Retail and WoW Forever only:
-- `_Mainline.toc` alone lists this file.
--
-- A reward is worth the larger of what a vendor pays for the whole amount and what that amount
-- brings at auction after the house's cut (BBB:StackSaleFigures). No coin before every reward has
-- loaded, on a tie, beside a currency, where one that can be auctioned has no price of its own, or
-- where nothing pays. It marks and never picks.
--
-- NOTHING IS WRITTEN ONTO A BLIZZARD FRAME: the coin is one frame of ours hung in the winning
-- button, so it fades and goes with it, and is unseen where another addon replaces the window.

local _, BBB = ...

local label = BBB.LocaleLabel

-- The file's private functions and its state, in one table.
local Q = {
    PREF = "quest.coin",
    MAX_CHOICES = 32, MAX_BUTTONS = 128, MAX_COUNT = 1000000, MAX_ID = 2 ^ 31 - 1,
    -- An item's data arrived: the client's busiest item events, heard only while a page waits.
    ITEM_EVENTS = { "GET_ITEM_INFO_RECEIVED", "ITEM_DATA_LOAD_RESULT" },
    -- The coin on the icon's top right corner, where the game's button draws nothing (the stack
    -- count is at its foot, a reagent's quality at its left): its share of the icon's height, and
    -- how far it hangs over the corner. Over the glow the game puts round a picked reward.
    SHARE = 0.45, OVER = 3, LEVELS = 3,
    ATLAS = "coin-gold", FILE = "Interface\\MoneyFrame\\UI-GoldIcon",
    page = nil,     -- the choice on screen (Q.open), nil where there is none
    mark = nil,     -- the coin once made
    events = nil,   -- the frame that hears ITEM_EVENTS, `heard` while it does
    heard = false,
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

-- The calls the game's own page reads its rewards by: the offer before the player (the giver's
-- and the hand-in's page), or the quest selected in the log (its window and the map).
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

-- The button the game shows choice `i` of `quest` on: it names both on the button itself. A log
-- page can stand while another quest is selected, whose rewards the log's calls then answer.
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

-- The choice the game has just drawn into `rewards`, or nil where it is none: under two items,
-- or a currency among them (the game's own test, 0 an item).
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

-- Whether the client holds `item`'s data, the three answers a worth rests on read plain: a bind
-- type nobody could read would price a soulbound reward at auction.
function Q.cached(item)
    local name, _, _, _, _, _, _, _, _, _, sell, _, _, bind = _G.C_Item.GetItemInfo(item)
    return words(name) ~= nil and type(plain(sell)) == "number" and type(plain(bind)) == "number"
end

-- One reward's item, amount and link into `offer`, once the client holds them; asks for the
-- item's data once where it does not.
function Q.read(page, i, offer)
    local _, _, count, _, _, id = page.calls.info(i)
    id, count = whole(id, 1, Q.MAX_ID), whole(count, 0, Q.MAX_COUNT)
    if id == nil or count == nil then
        -- The client cannot even name it yet: any item that loads may be the one.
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

-- Whether every reward of the page is read, reading what is missing while the page's quest is
-- still the one the calls answer for.
function Q.loaded(page)
    local missing = false
    for i, offer in ipairs(page.offers) do
        if offer.id == nil and plain(page.calls.quest()) == page.quest then Q.read(page, i, offer) end
        missing = missing or offer.id == nil
    end
    return not missing
end

-- ── What a reward brings ────────────────────────────────────────────────────

-- Whether `figures` are those of the very item `offer` links: an item's price is the cheapest
-- of any of its versions, so a link that names one counts only where the delivery prices it.
function Q.own(offer, figures)
    if figures.exact == true then return true end
    local id, variant, representable = BBB.Containers.ParseItemLink(offer.link)
    if id == offer.id and variant == nil and representable == true then return true end
    -- The shipped suffix table (WoW Forever): an item that comes in no versions, whatever its
    -- link carries.
    return callable(BBB.ItemRollsSuffixes) and BBB:ItemRollsSuffixes(offer.id) == false
end

-- What the reward brings in copper, and whether an auction figure was weighed for it; nil where
-- nobody can say: no vendor value is read, or it can be auctioned and has no figure of its own.
function Q.worth(offer, binds)
    local vendor, figures = BBB:StackSaleFigures(offer.id, offer.link, offer.count)
    if type(vendor) ~= "number" then return nil end
    if BBB:SlotNeverListable(nil, nil, offer.id, nil, binds) then return vendor, false end
    local net = type(figures) == "table" and (figures.buyoutNet or figures.marketNet) or nil
    if net == nil or not Q.own(offer, figures) then return nil end
    return math.max(vendor, net), true
end

-- The reward worth strictly more than every other, and whether an auction figure was weighed for
-- any of them: the pick then stands only while the prices do, a soulbound one's too.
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

-- Arms the next look for the instant a price source first closes by the clock (a page can stand
-- for hours). False where nothing can vouch for that instant: no coin then rests on such a price.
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

-- ── The coin ────────────────────────────────────────────────────────────────

function Q.coin()
    if Q.mark ~= nil then return Q.mark end
    local mark = _G.CreateFrame("Frame", nil, _G.UIParent)
    mark:Hide()
    mark:EnableMouse(false)
    local art = mark:CreateTexture(nil, "OVERLAY")
    art:SetAllPoints(mark)
    local atlases = _G.C_Texture
    if type(atlases) == "table" and callable(atlases.GetAtlasInfo)
        and type(plain(atlases.GetAtlasInfo(Q.ATLAS))) == "table" then
        art:SetAtlas(Q.ATLAS)
    else
        art:SetTexture(Q.FILE)
    end
    Q.mark = mark
    return mark
end

function Q.show(button)
    local icon = button.Icon
    local height, level = plain(icon:GetHeight()), plain(button:GetFrameLevel())
    if height == nil or level == nil then return Q.hide() end
    local mark = Q.coin()
    local side = math.floor(height * Q.SHARE + 0.5)
    mark:SetParent(button)
    mark:SetFrameLevel(level + Q.LEVELS)
    mark:SetSize(side, side)
    mark:ClearAllPoints()
    mark:SetPoint("TOPRIGHT", icon, "TOPRIGHT", Q.OVER, Q.OVER)
    mark:Show()
end

function Q.hide()
    if Q.mark ~= nil then Q.mark:Hide() end
end

function Q.listen(on)
    if on == Q.heard then return end
    if Q.events == nil then
        Q.events = _G.CreateFrame("Frame")
        Q.events:SetScript("OnEvent", function(_, _, itemId)
            local id, page = plain(itemId), Q.page
            if page ~= nil and (page.unnamed or id ~= nil and page.asked[id]) then Q.run(Q.again) end
        end)
    end
    for _, event in ipairs(Q.ITEM_EVENTS) do
        if on then Q.events:RegisterEvent(event) else Q.events:UnregisterEvent(event) end
    end
    Q.heard = on
end

-- The coin as the page stands: on the reward that brings the most, else away.
function Q.paint()
    local page, best, priced = Q.page, nil, nil
    local loaded = page ~= nil and Q.loaded(page)
    Q.listen(page ~= nil and not loaded)
    if loaded then best, priced = Q.best(page) end
    if best ~= nil and (not priced or Q.arm()) then Q.show(best.button) else Q.hide() end
end

-- ── When it looks ───────────────────────────────────────────────────────────

-- `fn` protected: what raised goes on the error list (/bbb errors) and leaves no page and no coin.
function Q.run(fn, ...)
    local ok, err = pcall(fn, ...)
    if ok then return end
    if callable(BBB.NoteFault) then BBB.NoteFault("event", err, "quest rewards") end
    Q.page = nil
    pcall(Q.listen, false)
    pcall(Q.hide)
end

function Q.on() return BBB:Preference(Q.PREF) == true end

-- The game drew a page into `parent`, or (nil) its rewards again: the choice is read afresh. A
-- page without rewards leaves the last one's frame where it was, under another parent.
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

-- A reward, a price or the clock moved while a page stands: judged again on the rewards already
-- read, or forgotten where the page has gone.
function Q.again()
    if Q.page == nil then return end
    if plain(Q.page.rewards:IsVisible()) ~= true then Q.page = nil end
    Q.paint()
end

function Q.moved() Q.run(Q.again) end

-- QuestInfo_Display draws every page off templates that hold QuestInfo_ShowRewards by
-- reference; the game calls the second by name where a page's items arrive late.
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

-- On until switched off, in the profile's `bags` section, whose cell declares no AceDB default:
-- Restore defaults clears it. It stands on the bag value switch's line, which both clients have
-- and where every language has room, so the In game tab grows no taller; under Item tooltips it
-- would hang from the tooltip's prices, which the coin does not need.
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
        text = function() return label("PREF_QUEST_COIN", "Mark the quest reward worth the most") end,
        hint = function()
            return label("PREF_QUEST_COIN_HINT",
                "Puts a gold coin on the reward that brings the most, from a vendor or at auction"
                .. " after the cut.")
        end,
    })
end
