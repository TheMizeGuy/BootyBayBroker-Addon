-- BagHighlight.lua: rings the carried stacks worth auctioning, holds the player's rules for that,
-- and answers vendor, auction or disenchant for a stack. Retail and WoW Forever only.

local _, BBB = ...

local label = BBB.LocaleLabel

BBB.BAG_HIGHLIGHT_MAX_PROFILES = 8
BBB.BAG_HIGHLIGHT_MAX_NAME_BYTES = 24
-- Copper: the client's gold cap.
BBB.BAG_HIGHLIGHT_MAX_AMOUNT = 99999999999

local PREFERENCE = "bags.highlight"
local PROFILES_PREFERENCE = "bags.highlight.profiles"

local function callable(value) return type(value) == "function" end

local function whole(value, low, high)
    if type(value) ~= "number" or value ~= value or value < low or value > high
        or value ~= math.floor(value) then
        return nil
    end
    return value
end

local function amount(value)
    return whole(value, 0, BBB.StoredBound(BBB.BAG_HIGHLIGHT_MAX_AMOUNT, 99999999999))
end

local function maxProfiles()
    return BBB.StoredBound(BBB.BAG_HIGHLIGHT_MAX_PROFILES, 8)
end

local function cleanName(value)
    if type(value) ~= "string" then return nil end
    local name = BBB.SafeEcho(value, BBB.StoredBound(BBB.BAG_HIGHLIGHT_MAX_NAME_BYTES, 24))
    name = name:gsub("^%s+", ""):gsub("%s+$", "")
    if name == "" then return nil end
    return name
end

-- Copper. The least price equals the least profit, so until the player raises it only the profit
-- decides.
local function shippedAmounts()
    local ok, version = pcall(BBB.GetGameVersion, BBB)
    if ok and version == "retail" then return 30000, 30000 end
    return 300, 300
end

local function settings()
    if not callable(BBB.ProfileTable) then return nil end
    return BBB:ProfileTable("bags")
end

local STORED_POSITIONS = 64

-- Entries that cannot be read are skipped, wherever they stand; nil where nothing readable is
-- stored.
local function storedProfiles(section)
    local list = section and section.highlightProfiles
    if type(list) ~= "table" then return nil end
    local out, seen, cap = {}, {}, maxProfiles()
    for i = 1, STORED_POSITIONS do
        if #out >= cap then break end
        local entry = list[i]
        if type(entry) == "table" then
            local id = whole(entry.id, 1, 2 ^ 31 - 1)
            local minPrice, minGain = amount(entry.minPrice), amount(entry.minGain)
            if id and minPrice and minGain and not seen[id] then
                seen[id] = true
                out[#out + 1] = { id = id, name = cleanName(entry.name),
                    minPrice = minPrice, minGain = minGain }
            end
        end
    end
    if #out == 0 then return nil end
    return out
end

local function profileName(profile, position)
    if profile.name then return profile.name end
    if position == 1 then return label("BAG_HIGHLIGHT_PROFILE_DEFAULT", "Default") end
    return BBB.FormatLabel("BAG_HIGHLIGHT_PROFILE_NUMBERED", "Profile %d", position)
end

-- The list in force and whether it is the shipped one. The shipped rule is never stored, so it can
-- follow a new default.
local function profiles(section)
    local stored = storedProfiles(section)
    if stored then return stored, false end
    local minPrice, minGain = shippedAmounts()
    return { { id = 1, minPrice = minPrice, minGain = minGain } }, true
end

local function activeOf(list, section)
    local wanted = section and section.highlightProfile
    for i = 1, #list do
        if list[i].id == wanted then return list[i], i end
    end
    return list[1], 1
end

local function changed(id)
    if callable(BBB.PreferenceChanged) then BBB:PreferenceChanged(id) end
end

-- A stored value that is not a table is a later build's shape, which a write would destroy.
local function unwritable(section)
    local list = section.highlightProfiles
    return list ~= nil and type(list) ~= "table"
end

local function store(section, list)
    local kept = {}
    for i = 1, #list do
        kept[i] = { id = list[i].id, name = list[i].name,
            minPrice = list[i].minPrice, minGain = list[i].minGain }
    end
    return pcall(function() section.highlightProfiles = kept end)
end

local REFUSAL = {
    unreadable = function()
        return label("BAG_HIGHLIGHT_UNREADABLE",
            "Your bag settings could not be read. Nothing was changed. Type /reload, then try"
                .. " again.")
    end,
    invalid = function()
        return label("AUC_DEFAULT_REFUSED_INVALID",
            "That is not a value this setting takes. Nothing was changed.")
    end,
    name = function()
        return label("BAG_HIGHLIGHT_NAME_REFUSED",
            "A profile needs a name. Nothing was changed.")
    end,
    taken = function()
        return label("BAG_HIGHLIGHT_NAME_TAKEN",
            "Another profile already has that name. Nothing was changed.")
    end,
    full = function()
        return BBB.FormatLabel("BAG_HIGHLIGHT_FULL",
            "You can keep %d profiles. Delete one to add another.", maxProfiles())
    end,
    last = function()
        return label("BAG_HIGHLIGHT_LAST",
            "This is your only profile, so it cannot be deleted.")
    end,
    missing = function()
        return label("BAG_HIGHLIGHT_MISSING", "That profile no longer exists.")
    end,
}

local function refuse(word)
    return nil, word, REFUSAL[word]()
end

function BBB:BagHighlightDefault()
    local ok, version = pcall(self.GetGameVersion, self)
    return ok and version == "forever"
end

function BBB:BagHighlightEnabled()
    local ok, section = pcall(settings)
    if not ok or section == nil then return false end
    local on = section.highlight
    if on == nil then return self:BagHighlightDefault() end
    return on == true
end

--- Answers true, or nil, a refusal word and the sentence to show, like every setter below.
function BBB:SetBagHighlightEnabled(on)
    local ok, section = pcall(settings)
    if not ok or section == nil then return refuse("unreadable") end
    if not pcall(function() section.highlight = on and true or false end) then
        return refuse("unreadable")
    end
    changed(PREFERENCE)
    return true
end

--- Copies of the profiles with their names as drawn, the id in force, and whether the list is the
--- shipped one.
function BBB:BagHighlightProfiles()
    local ok, section = pcall(settings)
    if not ok or section == nil then return nil end
    local list, shipped = profiles(section)
    local out = {}
    for i = 1, #list do
        out[i] = { id = list[i].id, name = profileName(list[i], i),
            minPrice = list[i].minPrice, minGain = list[i].minGain }
    end
    return out, activeOf(list, section).id, shipped
end

function BBB:BagHighlightProfile()
    local list, activeId = self:BagHighlightProfiles()
    if not list then return nil end
    for i = 1, #list do
        if list[i].id == activeId then return list[i] end
    end
    return nil
end

function BBB:SelectBagHighlightProfile(id)
    local ok, section = pcall(settings)
    if not ok or section == nil then return refuse("unreadable") end
    local list = profiles(section)
    for i = 1, #list do
        if list[i].id == id then
            if not pcall(function() section.highlightProfile = id end) then
                return refuse("unreadable")
            end
            changed(PROFILES_PREFERENCE)
            return true
        end
    end
    return refuse("missing")
end

--- The new profile copies the amounts of the one in force and becomes the one in force. Answers its
--- id.
function BBB:AddBagHighlightProfile()
    local ok, section = pcall(settings)
    if not ok or section == nil or unwritable(section) then return refuse("unreadable") end
    local list = profiles(section)
    if #list >= maxProfiles() then return refuse("full") end
    local from = activeOf(list, section)
    local held, taken = {}, {}
    for i = 1, #list do
        held[list[i].id] = true
        taken[profileName(list[i], i)] = true
    end
    -- The smallest free id: one past the largest could be more than a read accepts.
    local id = 1
    while held[id] do id = id + 1 end
    -- Named now, so it keeps its name when a profile before it is deleted.
    local name
    for n = 2, #list + 2 do
        name = BBB.FormatLabel("BAG_HIGHLIGHT_PROFILE_NUMBERED", "Profile %d", n)
        if not taken[name] then break end
    end
    list[#list + 1] = { id = id, name = name, minPrice = from.minPrice,
        minGain = from.minGain }
    if not store(section, list)
        or not pcall(function() section.highlightProfile = id end) then
        return refuse("unreadable")
    end
    changed(PROFILES_PREFERENCE)
    return id
end

--- Each of `changes.name`, `.minPrice` and `.minGain` is optional. A bad value refuses the whole
--- change instead of being clamped.
function BBB:UpdateBagHighlightProfile(id, changes)
    if type(changes) ~= "table" then return refuse("invalid") end
    local ok, section = pcall(settings)
    if not ok or section == nil or unwritable(section) then return refuse("unreadable") end
    local list = profiles(section)
    local target, position
    for i = 1, #list do
        if list[i].id == id then target, position = list[i], i end
    end
    if not target then return refuse("missing") end
    local name = target.name
    if changes.name ~= nil then
        name = cleanName(changes.name)
        if not name then return refuse("name") end
        for i = 1, #list do
            if i ~= position and profileName(list[i], i) == name then return refuse("taken") end
        end
        -- The first profile's shipped name is not stored, so it follows the client's language.
        if position == 1 and name == profileName({}, 1) then name = nil end
    end
    local minPrice, minGain = target.minPrice, target.minGain
    if changes.minPrice ~= nil then minPrice = amount(changes.minPrice) end
    if changes.minGain ~= nil then minGain = amount(changes.minGain) end
    if not minPrice or not minGain then return refuse("invalid") end
    target.name, target.minPrice, target.minGain = name, minPrice, minGain
    if not store(section, list) then return refuse("unreadable") end
    changed(PROFILES_PREFERENCE)
    return true
end

function BBB:RemoveBagHighlightProfile(id)
    local ok, section = pcall(settings)
    if not ok or section == nil or unwritable(section) then return refuse("unreadable") end
    local list = profiles(section)
    if #list <= 1 then return refuse("last") end
    local kept, found = {}, false
    for i = 1, #list do
        if list[i].id == id then found = true else kept[#kept + 1] = list[i] end
    end
    if not found then return refuse("missing") end
    if not store(section, kept) then return refuse("unreadable") end
    if section.highlightProfile == id then
        pcall(function() section.highlightProfile = kept[1].id end)
    end
    changed(PROFILES_PREFERENCE)
    return true
end

-- Bounds what the client may claim.
local MAX_CONTAINER_SLOTS, MAX_STACK = 400, 10000

local function slotIndex(bag, slot)
    return bag * (MAX_CONTAINER_SLOTS + 1) + slot
end

-- What a stack is counted under: its item id, or its link where that names a version (a suffix,
-- bonus ids), since a vendor pays differently for one. A plain item's links also differ in fields
-- no price reads, so those stacks count together.
local function countKey(itemId, link)
    if type(link) ~= "string" then return itemId end
    if BBB.RetailRequiresVariant and BBB.RetailRequiresVariant(itemId) then return link end
    local parse = BBB.Containers.ParseItemLink
    if not callable(parse) then return link end
    local ok, id, variant, representable = pcall(parse, link)
    if ok and id == itemId and variant == nil and representable == true then return itemId end
    return link
end

-- The stacks that have to stay in the bags (BBB:NeededStacks), or nil.
local function keptStacks()
    if not callable(BBB.LevelingKeptStacks) then return nil end
    local ok, walk = pcall(BBB.LevelingKeptStacks, BBB)
    if ok and type(walk) == "table" and type(walk.kept) == "table" then return walk end
    return nil
end

-- The last walk's kept stacks, false for none. The Destroy page's read of a piece (outlet.wins)
-- reuses them instead of walking the bags again.
local lastKept = nil

local function keptAt(walk, bag, slot)
    local row = walk and walk.kept[bag]
    return type(row) == "table" and row[slot] or nil
end

local function foreverClient()
    local getVersion = BBB.GetGameVersion
    if not callable(getVersion) then return false end
    local ok, version = pcall(getVersion, BBB)
    return ok and version == "forever"
end

-- A profession tool or fishing pole on WoW Forever: never marked. Class 2, subclass 20 is a fishing
-- pole.
local function isTool(itemId, forever)
    if not forever then return false end
    local tools = BBB.BAG_SPACE_TOOL_IDS
    if type(tools) == "table" and tools[itemId] then return true end
    local items = rawget(_G, "C_Item")
    local instant = type(items) == "table" and rawget(items, "GetItemInfoInstant")
        or rawget(_G, "GetItemInfoInstant")
    if not callable(instant) then return false end
    local ok, _, _, _, _, _, classId, subclassId = pcall(instant, itemId)
    return ok and BBB.PlainValue(classId) == 2 and BBB.PlainValue(subclassId) == 20
end

function BBB:BagHighlightIsTool(itemId)
    local id = tonumber(itemId)
    return id ~= nil and isTool(id, foreverClient())
end

-- A test of (bag, slot, itemId, link) for the player's Hide list on the Auctioning tab, or nil
-- where nothing is hidden.
local function hiddenTest()
    if not callable(BBB.AHPostHiddenTest) then return nil end
    local ok, test = pcall(BBB.AHPostHiddenTest, BBB)
    return ok and callable(test) and test or nil
end

local function isHidden(test, bag, slot, itemId, link)
    if test == nil then return false end
    local ok, hidden = pcall(test, bag, slot, itemId, link)
    return ok and hidden == true
end

-- Whether the item was bought of the merchant open now (MerchantBooks.lua), as the panel's own list to
-- sell asks it: whoever buys a thing of him wants it, so nothing says to sell it until he closes.
local function boughtHere(itemId)
    return callable(BBB.MerchantBoughtHere) and BBB:MerchantBoughtHere(itemId) > 0
end

-- What the carried bags hold in stacks that can be listed: how many of each, by countKey,
-- into `counts`, with each such slot's key into `slotKeys` and a link's item id into
-- `keyItems` where those are given. `memo` is BBB:SlotNeverListable's. A stack the
-- player locked (BBB.Containers.playerHeld) is neither counted nor keyed, nor a tool, nor a
-- stack that has to stay, whose item id goes into `kept` by slot where given. A counted stack
-- of an item the player hid from Auctioning, or bought at the merchant open now,
-- goes into `hidden` by slot where given: it is never marked. `noValues` takes, by key, whether no
-- merchant buys the stacks counted: false once one of them plainly has a value.
local function carriedCounts(counts, memo, slotKeys, keyItems, kept, hidden, noValues)
    local containers = BBB.Containers
    if type(containers) ~= "table" or not callable(containers.carriedBags)
        or not callable(containers.numSlots) or not callable(containers.slotItem)
        or not callable(BBB.SlotNeverListable) then
        return counts
    end
    local playerHeld = callable(containers.playerHeld) and containers.playerHeld or nil
    local walk, forever = keptStacks(), foreverClient()
    lastKept = walk or false
    local hides = hidden ~= nil and hiddenTest() or nil
    for _, bag in ipairs(containers.carriedBags()) do
        local okSlots, slots = pcall(containers.numSlots, bag)
        slots = okSlots and tonumber(slots) or 0
        if slots ~= slots or slots < 0 then slots = 0 end
        if slots > MAX_CONTAINER_SLOTS then slots = MAX_CONTAINER_SLOTS end
        for slot = 1, math.floor(slots) do
            local ok, itemId, stack, isBound, noValue, link = pcall(containers.slotItem, bag, slot)
            -- A slot whose id or count the client answers as a secret counts for nothing.
            itemId = ok and whole(tonumber(BBB.PlainValue(itemId)), 1, 2 ^ 31 - 1) or nil
            stack = itemId and tonumber(BBB.PlainValue(stack)) or nil
            stack = stack and stack == stack and whole(math.floor(stack), 1, MAX_STACK) or nil
            noValue = BBB.PlainValue(noValue)
            -- This call remembers that no merchant buys the item, for reads that hold no stack.
            if itemId and noValue == true and callable(BBB.MerchantRefuses) then
                BBB:MerchantRefuses(itemId, bag, slot)
            end
            local keptId = itemId and keptAt(walk, bag, slot)
            if keptId and kept then kept[slotIndex(bag, slot)] = keptId end
            if itemId and stack and not keptId and not (playerHeld and playerHeld(bag, slot))
                and not isTool(itemId, forever)
                and not BBB:SlotNeverListable(bag, slot, itemId, isBound, memo) then
                local key = countKey(itemId, link)
                counts[key] = (counts[key] or 0) + stack
                if noValues and (noValue == false or noValues[key] == nil) then
                    noValues[key] = noValue
                end
                if slotKeys then slotKeys[slotIndex(bag, slot)] = key end
                if keyItems and key ~= itemId then keyItems[key] = itemId end
                if hidden and (isHidden(hides, bag, slot, itemId, link) or boughtHere(itemId)) then
                    hidden[slotIndex(bag, slot)] = true
                end
            end
        end
    end
    return counts
end

-- A rule is two amounts, measured on all the player carries of the item: the least auction total,
-- and the least profit over a vendor after the house's cut.
local function meets(profile, total, net, vendor)
    return total >= profile.minPrice and net - vendor >= profile.minGain
end

-- Whether `figures`, BBB:StackSaleFigures' own, are what one seller asks for a version: that proves no
-- market, so nothing says what to do with the stack by them.
local function oneAsks(figures) return type(figures) == "table" and BBB:QuoteOfOneSeller(figures.quote) end

-- Whether `profile` marks `count` of this item. The house's cut is taken once, from the whole sale. A
-- version only one seller asks a price for counts at its item's, as in the bag value.
local function measure(profile, itemId, link, count, noValue)
    if type(count) ~= "number" or count < 1 then return false end
    local ok, total, net, vendor = pcall(BBB.AuctionOverVendor, BBB, itemId, link, count, noValue)
    if ok and link ~= nil and oneAsks((select(2, BBB:StackSaleFigures(itemId, link, 1, noValue)))) then
        -- What a vendor pays stays the version's own.
        ok, total, net = pcall(BBB.AuctionOverVendor, BBB, itemId, nil, count, noValue)
    end
    if not ok or type(total) ~= "number" or type(net) ~= "number"
        or type(vendor) ~= "number" then
        return false
    end
    return meets(profile, total, net, vendor)
end

-- ── Which way one piece of gear brings most ─────────────────────────────────
--
-- Disenchanting must beat every other way by a fifth and by the player's Minimum profit: its figure
-- is an average, most casts give the plain dust, and none can be undone. A piece whose materials
-- win but that must not be broken down is no vendor's either, unless the game itself refuses to
-- break it down.
local outlet = {}

-- Whether the item comes in versions, by the shipped suffix table (WoW Forever); nil where unknown.
function outlet.rolls(id)
    if not callable(BBB.ItemRollsSuffixes) then return nil end
    local ok, listed = pcall(BBB.ItemRollsSuffixes, BBB, id)
    if ok then return listed end
    return nil
end

-- Whether `figures` are this stack's own and not another version's. With no link the item is plain
-- or its link could not be read, so it must not be known to come in versions.
function outlet.own(id, link, figures)
    if figures.exact == true then return true end
    if BBB.RetailRequiresVariant and BBB.RetailRequiresVariant(id) then return false end
    local rolls = outlet.rolls(id)
    return rolls == false or (link == nil and rolls ~= true)
end

-- The slot's record while it still holds `id`.
function outlet.held(id, bag, slot)
    local containers = BBB.Containers
    local api = containers.readApi()
    local record = api and containers.readSlot(api, bag, slot)
    return record and record.itemId == id and record or nil
end

function outlet.refused(self, held)
    local page = self.DestroyLocal
    return type(page) == "table" and page.slotRefused(held.bag, held.slot)
end

-- Whether the materials `made` win over `other`, the most another way brings. False and a reason
-- where they win but the piece must not be broken down. The Destroy page is asked last, because it
-- reads the most.
function outlet.wins(self, held, made, other)
    local net = type(made) == "table" and (made.net or made.floor) or nil
    if net == nil or net * 5 < other * 6 or net - other < (self:VendorWarnMinGain()) then
        return false
    end
    local page = self.DestroyLocal
    if type(page) ~= "table" then return false end
    local memo = page.newMemo(self:DestroyLocalMethods())
    memo.keep = lastKept
    local piece, wornLevel = page.piece(self.Containers.readApi(), held.bag, held.slot, memo)
    -- Before `page.judge`, which names only the first reason it meets.
    if piece.refusedByGame == true or piece.refusedThisSession then return false, "refused" end
    local verdict, why = page.judge(piece, wornLevel)
    if verdict == "listed" and piece.quality == 2 and made.net ~= nil then return true end
    return false, why or "unpriced"
end

function outlet.better(self, id, link, bag, slot)
    if self:CanDisenchant() == false then return false end
    local held = outlet.held(id, bag, slot)
    if held == nil then return false end
    -- Asked before the stack is priced: most carried items break down into nothing.
    local made, loading = self:DisenchantFigures(id, held.link)
    if loading and (BBB.PlainValue(held.quality) or 2) > 1 then
        return false, outlet.refused(self, held) and "refused" or "unknown"
    end
    if type(made) ~= "table" then return false end
    local vendor, figures = self:StackSaleFigures(id, link, 1, held.noValue)
    if type(vendor) ~= "number" or type(figures) ~= "table"
        or not outlet.own(id, link, figures) or oneAsks(figures) then
        return false
    end
    return outlet.wins(self, held, made,
        math.max(vendor, figures.buyoutNet or 0, figures.marketNet or 0))
end

-- Whether the stack is better disenchanted, else false and why: also "raised" where a read raised,
-- and "unknown" while the client still loads the piece. `link` is countKey's, nil for a plain item.
function outlet.breaks(self, id, link, bag, slot)
    if not callable(self.DisenchantFigures) or not callable(self.CanDisenchant) then return false end
    local ok, better, why = pcall(outlet.better, self, id, link, bag, slot)
    if not ok then return false, "raised" end
    return better == true, why
end

-- The piece is worth more broken down and something other than the game's refusal holds it back, so
-- a vendor must not have it.
function outlet.doubt(why) return why ~= nil and why ~= "refused" end

BBB.UPGRADE_ADVICE_ENABLED = true

-- Why the upgrade rule (BBB:UpgradeGain, WoW Forever) holds the piece in (bag, slot) back, nil where it
-- does not: "upgrade" where it plainly calls it at least one in a hundred better than the worn one, by
-- its figure and its list's own verdict, and "unread" while the client still loads one of the two. A
-- rule that raises is no such no: it is left to raise, and the answer is "unread".
function outlet.upgrade(self, id, bag, slot)
    if BBB.UPGRADE_ADVICE_ENABLED ~= true or not callable(self.UpgradeGain) then return nil end
    local held = outlet.held(id, bag, slot)
    if held == nil or held.link == nil then return nil end
    local gain, detail = self:UpgradeGain(held.link)
    gain, detail = BBB.PlainValue(gain), BBB.PlainValue(detail)
    if gain == nil and detail == "wait" then return "unread" end
    if type(gain) ~= "number" or gain ~= gain or gain < 1 then return nil end
    return (type(detail) ~= "table" or detail.upgrade ~= false) and "upgrade" or nil
end

-- Whether the walk `on` leaves this stack without a ring because it is better disenchanted.
function outlet.leaves(on, index)
    local leaves = on.leaves[index]
    if leaves == nil then
        local key = on.slotKeys[index]
        local link = type(key) == "string" and key or nil
        local bag = math.floor(index / (MAX_CONTAINER_SLOTS + 1))
        leaves = outlet.breaks(BBB, link and on.keyItems[key] or key, link, bag,
            index - slotIndex(bag, 0))
        on.leaves[index] = leaves
    end
    return leaves
end

local function isCarried(bag)
    for _, carried in ipairs(BBB.Containers.carriedBags()) do
        if carried == bag then return true end
    end
    return false
end

-- The word on a soulbound stack, or nil and why. Only gear that BoundGear.lua would offer to sell
-- gets one, whether or not that list is switched on. WoW Forever alone.
function outlet.bound(self, id, bag, slot)
    if not callable(self.DisenchantFigures) or not callable(self.CanDisenchant)
        or not callable(self.BoundGearOffer) or not isCarried(bag) then
        return nil
    end
    local held = outlet.held(id, bag, slot)
    if held == nil or held.bound ~= true or self.Containers.playerHeld(bag, slot) then return nil end
    -- First, and for every piece: the checks below know item level only, and an upgrade must not be
    -- sold.
    local holds = outlet.upgrade(self, id, bag, slot)
    if holds then return nil, holds end
    if self:BoundGearOffer(held) ~= true then return nil end
    local vendor = self:VendorSellValue(id, held.link, held.noValue)
    if type(vendor) ~= "number" then return nil end
    local can = self:CanDisenchant()
    if can ~= false then
        local made = self:DisenchantFigures(id, held.link)
        if made ~= false then
            local wins, why = outlet.wins(self, held, made, vendor)
            if wins then return "disenchant" end
            if outlet.doubt(why) then return nil, "disenchant" end
            -- What the materials would bring is unknown, so a vendor is not known to be better,
            -- unless the game refuses to break the piece down.
            if (can == nil or type(made) ~= "table" or made.net == nil)
                and not outlet.refused(self, held) then
                return nil
            end
        end
    end
    if vendor <= 0 or not callable(self.VendorHeldOff) or self:VendorHeldOff(held) ~= nil then return nil end
    return "vendor"
end

--- Whether the rule in force marks this stack. Without `count`, the carried bags are walked here
--- and the slot's own stack is judged where (bag, slot) holds the item. With `count`, the caller
--- has already judged whether the character needs the stack, whether it is better disenchanted and
--- whether it was bought at the merchant open now, so none of these is asked again. What the player
--- hid from Auctioning is left out only where (bag, slot) names the stack. `memo` is one table per
--- walk of the bags.
function BBB:BagHighlightVerdict(itemId, isBound, bag, slot, memo, link, count, noValue)
    local profile = self:BagHighlightProfile()
    if not profile or not callable(self.AuctionOverVendor) then return false end
    if type(memo) ~= "table" then memo = {} end
    if type(link) ~= "string" then link = nil end
    local ok, marked = pcall(function()
        if callable(self.SlotNeverListable)
            and self:SlotNeverListable(bag, slot, itemId, isBound, memo) then
            return false
        end
        local containers = self.Containers
        local named = type(bag) == "number" and type(slot) == "number"
        if named and type(containers) == "table"
            and callable(containers.playerHeld) and containers.playerHeld(bag, slot) then
            return false
        end
        local id = tonumber(itemId)
        if id and isTool(id, foreverClient()) then return false end
        local key = id and countKey(id, link)
        if count == nil then
            -- The slot's own key, so a caller with no link still asks about the version it named.
            local slotKeys, keyItems, kept, hidden, noValues = {}, {}, {}, {}, {}
            local counts = carriedCounts({}, memo, slotKeys, keyItems, kept, hidden, noValues)
            if named and (kept[slotIndex(bag, slot)] ~= nil or hidden[slotIndex(bag, slot)]) then
                return false
            end
            local held = named and slotKeys[slotIndex(bag, slot)] or nil
            if held ~= nil and (held == id or keyItems[held] == id) then key = held end
            count, noValue = counts[key], noValues[key]
        elseif named then
            local test = hiddenTest()
            if test ~= nil and type(containers) == "table" and callable(containers.slotItem) then
                local read, slotId, _, _, _, slotLink = pcall(containers.slotItem, bag, slot)
                slotId = read and tonumber(BBB.PlainValue(slotId)) or nil
                if slotId == id and isHidden(test, bag, slot, id, slotLink) then return false end
            end
            named = false
        end
        local version = type(key) == "string" and key or nil
        return measure(profile, id, version, count, noValue)
            and not (named and outlet.breaks(self, id, version, bag, slot))
    end)
    return ok and marked == true
end

--- The rule in force as one sentence for a hover, or nil where it cannot be read.
function BBB:BagHighlightRuleText()
    local profile = self:BagHighlightProfile()
    if not profile or not callable(self.FormatChatMoney) then return nil end
    local okPrice, price = pcall(self.FormatChatMoney, self, profile.minPrice)
    local okGain, gain = pcall(self.FormatChatMoney, self, profile.minGain)
    if not okPrice or not okGain or type(price) ~= "string" or type(gain) ~= "string" then
        return nil
    end
    return BBB.FormatLabel("BAG_HIGHLIGHT_RULE",
        "Marks items that would sell at auction for at least %s in total, and for at least %s more"
            .. " than a vendor pays, after the auction house's cut.",
        price, gain)
end

-- ── The marks ───────────────────────────────────────────────────────────────
--
-- Each marked button is ringed outside its edges, in the gap Blizzard leaves, so its icon, borders
-- and count stay in view. Write nothing onto a Blizzard frame: a key set from addon code taints the
-- button the player's clicks use items through. The textures are kept here, keyed weakly by button.
-- A mark rests on a price, so it goes dark when its source closes.
local marks = {
    -- Units between two item buttons, where the window's own buttons do not say.
    GAP = 5,
    -- Physical pixels, where the gap has room.
    BAND = 2, KEYLINE = 1,
    -- The alpha a search's or an item context's overlay leaves of what it covers.
    DIMMED = 0.2,
    OVERLAYS = { "searchOverlay", "ItemContextOverlay" },
    -- Bounds what the client may claim.
    FRAMES_DEFAULT = 13, MAX_FRAMES = 32, MAX_BUTTONS = 400,
    -- button -> its eight bars (the band's four, then the keyline's), or false
    textures = setmetatable({}, { __mode = "k" }),
    laid = setmetatable({}, { __mode = "k" }),      -- button -> the pixel ratio laid at
    laidGap = setmetatable({}, { __mode = "k" }),   -- button -> the gap laid beside
    gap = nil,         -- the window being walked: the gap between its buttons, in units
    lit = setmetatable({}, { __mode = "k" }),       -- button -> true while its mark shows
    stamp = setmetatable({}, { __mode = "k" }),     -- button -> the walk that last lit it
    walk = 0,
    listener = nil,    -- the search's listener once made, false where it could not be
    pending = false,   -- a repaint is queued for the next frame
    retraction = nil,  -- the one withdrawal pending, `{ deadline }`
    -- Per walk, emptied at its start. The tables are carriedCounts', then the rule's answer by key
    -- (`verdicts`), the slots better disenchanted (`leaves`) and BBB:SlotNeverListable's memo
    -- (`listable`).
    windows = {}, counts = {}, slotKeys = {}, keyItems = {}, verdicts = {}, listable = {},
    hidden = {}, leaves = {}, noValues = {}, band = {}, keyline = {}, profile = nil,
}

local function emptied(list)
    for key in pairs(list) do list[key] = nil end
    return list
end

-- Blizzard's bag windows on screen, into `marks.windows`; answers how many. A window with no `size`
-- yet is skipped: its enumerator calls GetBagSize, which would write the size from our code and
-- taint the window.
function marks.findWindows()
    local windows = emptied(marks.windows)
    local count = tonumber(rawget(_G, "NUM_CONTAINER_FRAMES"))
    if not count or count ~= count or count < 1 then count = marks.FRAMES_DEFAULT end
    count = math.min(math.floor(count), marks.MAX_FRAMES)
    for i = 0, count do
        local frame = i == 0 and rawget(_G, "ContainerFrameCombinedBags")
            or rawget(_G, "ContainerFrame" .. i)
        -- Not IsShown: a bag addon may keep the window under a hidden parent, with no points or at
        -- no scale.
        if BBB.OnScreen(frame, false) and callable(frame.EnumerateValidItems)
            and type(frame.size) == "number" then
            windows[#windows + 1] = frame
        end
    end
    return #windows
end

function marks.wanted()
    return BBB.IN_GAME_PRICE_DELIVERY_ENABLED and callable(BBB.BagHighlightEnabled)
        and BBB:BagHighlightEnabled() and true or false
end

local function hideMark(button)
    marks.lit[button] = nil
    local mark = marks.textures[button]
    if mark then
        for _, bar in ipairs(mark) do pcall(bar.Hide, bar) end
    end
end

function marks.clear()
    for button in pairs(marks.lit) do hideMark(button) end
end

-- One hidden bar. `_decoration` tells the interface kit that it may lie past its owner's edge. Nil
-- where the client cannot make it whole.
local function markBar(button)
    local ok, made = pcall(button.CreateTexture, button, nil, "OVERLAY", nil, 2)
    if not ok or type(made) ~= "table" then return nil end
    for _, method in ipairs({ "SetColorTexture", "SetPoint", "ClearAllPoints", "SetWidth",
        "SetHeight", "Show", "Hide" }) do
        if not callable(made[method]) then return nil end
    end
    pcall(made.Hide, made)
    made._decoration = true
    return made
end

-- The button's ring, made on first need; nil where the client cannot make one.
function marks.texture(button)
    local mark = marks.textures[button]
    if mark ~= nil then return mark or nil end
    marks.textures[button] = false
    if not callable(button.CreateTexture) then return nil end
    mark = {}
    for i = 1, 8 do
        local bar = markBar(button)
        if not bar then return nil end
        mark[i] = bar
    end
    marks.textures[button] = mark
    return mark
end

-- Physical pixels per unit of `button`, else 1.
function marks.ratio(button)
    local theme = BBB.UI and BBB.UI.Theme
    if type(theme) == "table" and callable(theme.pixelRatio) then
        local ok, ratio = pcall(theme.pixelRatio, button)
        if ok and type(ratio) == "number" and ratio > 0 and ratio < math.huge then
            return ratio
        end
    end
    return 1
end

-- A ring takes at most half the gap, so two marked neighbours never share a pixel. The band keeps
-- two pixels where it can; the keyline is given up first.
function marks.ringPixels(ratio, gap)
    local room = math.max(1, math.floor((gap or marks.GAP) * ratio / 2 + 1e-6))
    if room <= 2 then return room, 0 end
    return math.min(3, room - marks.KEYLINE), marks.KEYLINE
end

local function rectOf(button)
    if type(button) ~= "table" or not callable(button.GetRect) then return nil end
    local ok, left, bottom, width, height = pcall(button.GetRect, button)
    if ok then
        local plain = BBB.PlainValue
        left, bottom, width, height = plain(left), plain(bottom), plain(width), plain(height)
    end
    if not ok or type(left) ~= "number" or type(bottom) ~= "number"
        or type(width) ~= "number" or type(height) ~= "number" then
        return nil
    end
    return left, bottom, width, height
end

-- The gap between two buttons in one row or column, in units, or nil where their rectangles do not
-- say.
function marks.gapBetween(a, b)
    local al, ab, aw, ah = rectOf(a)
    local bl, bb, bw, bh = rectOf(b)
    if al == nil or bl == nil then return nil end
    local gap = nil
    if math.abs(ab - bb) < 0.5 then
        gap = math.max(bl - (al + aw), al - (bl + bw))
    elseif math.abs(al - bl) < 0.5 then
        gap = math.max(bb - (ab + ah), ab - (bb + bh))
    end
    if gap ~= nil and gap > 0 and gap < math.min(aw, ah) then return gap end
    return nil
end

-- Read off the window's first two buttons.
function marks.windowGap(frame)
    local ok, iterator, state, index = pcall(frame.EnumerateValidItems, frame)
    if not ok or not callable(iterator) then return nil end
    local first = nil
    for _ = 1, 2 do
        local read, nextIndex, button = pcall(iterator, state, index)
        if not read or nextIndex == nil then return nil end
        index = nextIndex
        if first == nil then first = button else return marks.gapBetween(first, button) end
    end
    return nil
end

-- One side of a ring between `inner` and `outer` units out from the button's edge. Sides: 1 top, 2
-- bottom, 3 left, 4 right.
local function laySide(bar, button, side, inner, outer)
    pcall(bar.ClearAllPoints, bar)
    if side <= 2 then
        local y = side == 1 and outer or -outer
        local from, to = side == 1 and "TOPLEFT" or "BOTTOMLEFT",
            side == 1 and "TOPRIGHT" or "BOTTOMRIGHT"
        pcall(bar.SetPoint, bar, from, button, from, -outer, y)
        pcall(bar.SetPoint, bar, to, button, to, outer, y)
        pcall(bar.SetHeight, bar, outer - inner)
    else
        local x = side == 3 and -outer or outer
        local from, to = side == 3 and "TOPLEFT" or "TOPRIGHT",
            side == 3 and "BOTTOMLEFT" or "BOTTOMRIGHT"
        pcall(bar.SetPoint, bar, from, button, from, x, inner)
        pcall(bar.SetPoint, bar, to, button, to, x, -inner)
        pcall(bar.SetWidth, bar, outer - inner)
    end
end

-- Lays the ring again only when the pixel ratio or the gap changed. `mark.keyline` says whether the
-- keyline has room.
function marks.lay(button, mark)
    local ratio, gap = marks.ratio(button), marks.gap or marks.GAP
    if marks.laid[button] == ratio and marks.laidGap[button] == gap then return end
    local band, keyline = marks.ringPixels(ratio, gap)
    local edges = { 0, band / ratio, (band + keyline) / ratio }
    for i = 1, 8 do
        local ring = i <= 4 and 1 or 2
        laySide(mark[i], button, (i - 1) % 4 + 1, edges[ring], edges[ring + 1])
    end
    mark.keyline = keyline > 0
    marks.laid[button], marks.laidGap[button] = ratio, gap
end

-- A bag search moves Blizzard's overlays without a repaint of ours, so the first mark lit listens
-- for it.
function marks.listen()
    if marks.listener ~= nil then return end
    marks.listener = false
    local create = rawget(_G, "CreateFrame")
    if not callable(create) then return end
    local ok, frame = pcall(create, "Frame")
    if not ok or type(frame) ~= "table" or not callable(frame.RegisterEvent)
        or not callable(frame.SetScript) then
        return
    end
    if pcall(frame.RegisterEvent, frame, "INVENTORY_SEARCH_UPDATE") then
        pcall(frame.SetScript, frame, "OnEvent", function() BBB:RequestBagMarks() end)
        marks.listener = frame
    end
end

local function dimmed(button)
    for _, key in ipairs(marks.OVERLAYS) do
        local overlay = button[key]
        if type(overlay) == "table" and callable(overlay.IsShown) then
            local ok, on = pcall(overlay.IsShown, overlay)
            if ok and BBB.PlainValue(on) then return true end
        end
    end
    return false
end

function marks.verdict(key)
    local known = marks.verdicts[key]
    if known == nil then
        local link = type(key) == "string" and key or nil
        local ok, marked = pcall(measure, marks.profile, link and marks.keyItems[key] or key,
            link, marks.counts[key], marks.noValues[key])
        known = ok and marked == true
        marks.verdicts[key] = known
    end
    return known
end

function marks.paintButton(button)
    if type(button) ~= "table" or not callable(button.GetBagID)
        or not callable(button.GetID) then
        return
    end
    local okBag, bag = pcall(button.GetBagID, button)
    local okSlot, slot = pcall(button.GetID, button)
    if not okBag or not okSlot or type(bag) ~= "number" or type(slot) ~= "number" then
        return
    end
    -- Only a carried stack that can be listed has a key.
    local index = slotIndex(bag, slot)
    local key = marks.slotKeys[index]
    if key == nil or marks.hidden[index] or not marks.verdict(key)
        or outlet.leaves(marks, index) then
        return
    end
    local mark = marks.texture(button)
    if not mark then return end
    marks.lay(button, mark)
    marks.listen()
    -- Coloured at every lighting, since the palette or a search can change under a mark.
    local alpha = dimmed(button) and marks.DIMMED or 1
    for i, bar in ipairs(mark) do
        local ink = i <= 4 and marks.band or marks.keyline
        pcall(bar.SetColorTexture, bar, ink[1], ink[2], ink[3], alpha)
        if i <= 4 or mark.keyline then pcall(bar.Show, bar) else pcall(bar.Hide, bar) end
    end
    marks.lit[button] = true
    marks.stamp[button] = marks.walk
end

-- Arms the withdrawal of the marks at the earliest instant a price source closes. Answers whether
-- the marks may stand: a callback is pending, or no open source ends by the clock.
function marks.arm()
    if not callable(BBB.PriceSurfaceExpiresAt) or not callable(BBB.ServerNow) then
        return false
    end
    local ok, deadline, openEnded = pcall(BBB.PriceSurfaceExpiresAt, BBB)
    if not ok then return false end
    if type(deadline) ~= "number" then return openEnded == true end
    local now = BBB:ServerNow()
    local delay = type(now) == "number" and deadline - now or nil
    if not delay or delay ~= delay or delay <= 0 then return false end
    local pending = marks.retraction
    if pending and pending.deadline <= deadline then return true end
    local mine = { deadline = deadline }
    if not BBB.ClientAfter(delay, function()
        if marks.retraction ~= mine then return end
        marks.retraction = nil
        marks.run()
    end) then
        return false
    end
    marks.retraction = mine
    return true
end

function marks.rule()
    if not callable(BBB.AuctionOverVendor) or not callable(BBB.BagHighlightProfile) then
        return nil
    end
    local ok, profile = pcall(BBB.BagHighlightProfile, BBB)
    return ok and type(profile) == "table" and profile or nil
end

function marks.paint()
    marks.walk = marks.walk + 1
    marks.profile = marks.wanted() and marks.rule() or nil
    if marks.profile and marks.findWindows() > 0 then
        emptied(marks.verdicts)
        emptied(marks.leaves)
        carriedCounts(emptied(marks.counts), emptied(marks.listable), emptied(marks.slotKeys),
            emptied(marks.keyItems), nil, emptied(marks.hidden), emptied(marks.noValues))
        local band, keyline = marks.band, marks.keyline
        band[1], band[2], band[3] = BBB.PaletteRGB("token", "mark.bag", 1, 1, 1)
        keyline[1], keyline[2], keyline[3] = BBB.PaletteRGB("token", "edge.window", 0.02,
            0.02, 0.02)
        for _, frame in ipairs(marks.windows) do
            marks.gap = marks.windowGap(frame)
            local ok, iterator, state, index = pcall(frame.EnumerateValidItems, frame)
            if ok and callable(iterator) then
                for _ = 1, marks.MAX_BUTTONS do
                    local read, nextIndex, button = pcall(iterator, state, index)
                    if not read or nextIndex == nil then break end
                    index = nextIndex
                    marks.paintButton(button)
                end
            end
        end
        emptied(marks.windows)
        marks.gap = nil
    end
    -- What this walk did not light goes dark.
    for button in pairs(marks.lit) do
        if marks.stamp[button] ~= marks.walk then hideMark(button) end
    end
    if next(marks.lit) ~= nil and not marks.arm() then marks.clear() end
end

-- A walk that raised leaves no mark standing.
function marks.run()
    marks.pending = false
    if not pcall(marks.paint) then pcall(marks.clear) end
    pcall(marks.foreignSync)
end

--- Repaint the marks on the next frame, however many callers ask before it. The answer kept by
--- BBB:StackSellAdvice is dropped at once, since what moves a mark also moves that word.
function BBB:RequestBagMarks()
    if marks.forget then marks.forget() end
    marks.foreign.serial = marks.foreign.serial + 1
    if marks.pending then return end
    if next(marks.lit) == nil and next(marks.foreign.lit) == nil
        and not (marks.wanted() and (marks.foreignShown() or marks.findWindows() > 0)) then
        -- Nothing is checked now, so the next check that marks a stack must ask for a repaint.
        marks.foreign.marked = ""
        return
    end
    marks.pending = BBB.ClientAfter(0, marks.run) and true or false
    if not marks.pending then marks.run() end
end

-- Neither change moves a stack, so no bag event follows: hiding an item on the Auctioning list, and
-- the Minimum profit, which disenchanting must beat.
if callable(BBB.OnPreferenceChanged) then
    BBB:OnPreferenceChanged(function(id)
        if id == "auctioning.hidden" or id == "vendor.gain" then BBB:RequestBagMarks() end
    end)
end

-- ── The marks in another addon's bags (BagAddons.lua) ───────────────────────
--
-- The same ring on a frame of ours hung in each of their buttons: outside the button where their
-- gap has room, else partly or wholly inside, two units deep at most so it never reaches the stack
-- count. The bags are walked once a frame, never once a button, and not at all with no window of
-- theirs on screen. The bars are our own regions, so they may change in combat too.
marks.foreign = {
    -- Seconds from an item's data arriving to the walk that judges it again, so that one walk
    -- serves a burst.
    READ = 0.2,
    -- When the last walk ran (GetTime) and at which `serial`, which moves with every bag event and
    -- repaint.
    stamp = nil, serial = 0, walked = -1, profile = nil, armed = nil,
    counts = {}, slotKeys = {}, keyItems = {}, listable = {}, verdicts = {}, hidden = {},
    leaves = {}, noValues = {}, band = {}, keyline = {},
    rings = setmetatable({}, { __mode = "k" }),     -- our frame -> its eight bars, or false
    lit = setmetatable({}, { __mode = "k" }),       -- our frame -> the slot index it rings
    laid = setmetatable({}, { __mode = "k" }),      -- our frame -> the pixel ratio laid at
    laidGap = setmetatable({}, { __mode = "k" }),   -- our frame -> the gap laid beside
    gaps = setmetatable({}, { __mode = "k" }),      -- a parent of theirs -> { walk, gap }
    marked = "",        -- the marked slots at the last check, as one string
    opened = false,     -- a window opened since that check
    listening = nil,
    -- Items whose data was missing when judged, and those answered since and still without it.
    unread = {}, answered = {}, reading = false, hears = false,
}

function marks.foreignClock()
    local getTime = rawget(_G, "GetTime")
    if not callable(getTime) then return nil end
    local ok, now = pcall(getTime)
    now = ok and BBB.PlainValue(now) or nil
    if type(now) == "number" and now == now then return now end
    return nil
end

-- This frame's walk. `steady` accepts one up to a second old that nothing has moved since;
-- BagFinder.lua asks so for buttons nothing repaints.
function marks.foreignWalk(steady)
    local f = marks.foreign
    marks.foreignListen()
    local now = marks.foreignClock()
    if now ~= nil and f.stamp ~= nil and f.walked == f.serial
        and (f.stamp == now or steady and now > f.stamp and now - f.stamp < 1) then
        return f
    end
    f.stamp, f.walked, f.armed = now, f.serial, nil
    emptied(f.verdicts)
    emptied(f.leaves)
    emptied(f.counts)
    emptied(f.listable)
    emptied(f.slotKeys)
    emptied(f.keyItems)
    emptied(f.hidden)
    f.profile = marks.wanted() and marks.rule() or nil
    if f.profile then
        carriedCounts(f.counts, f.listable, f.slotKeys, f.keyItems, nil, f.hidden, emptied(f.noValues))
    end
    local band, keyline = f.band, f.keyline
    band[1], band[2], band[3] = BBB.PaletteRGB("token", "mark.bag", 1, 1, 1)
    keyline[1], keyline[2], keyline[3] = BBB.PaletteRGB("token", "edge.window", 0.02, 0.02, 0.02)
    return f
end

function marks.foreignVerdict(key)
    local f = marks.foreign
    local known = f.verdicts[key]
    if known == nil then
        local link = type(key) == "string" and key or nil
        local id = link and f.keyItems[key] or key
        local ok, yes = pcall(measure, f.profile, id, link, f.counts[key], f.noValues[key])
        known = ok and yes == true
        f.verdicts[key] = known
        pcall(marks.foreignAwait, known, id, link, f.noValues[key])
    end
    return known
end

-- While the vendor price of the stack is still to load, wait for its item's data, once.
function marks.foreignAwait(known, id, link, noValue)
    local f = marks.foreign
    if known or f.profile == nil or BBB:VendorSellValue(id, link, noValue) ~= nil then
        f.answered[id] = nil
    elseif not f.answered[id] then
        f.unread[id] = true
        marks.foreignHears(true)
    end
end

-- A very busy client event, so it is heard only while an item is waited for.
function marks.foreignHears(on)
    local f = marks.foreign
    if f.hears == on or not f.listening then return end
    f.hears = on
    pcall(on and f.listening.RegisterEvent or f.listening.UnregisterEvent, f.listening,
        "GET_ITEM_INFO_RECEIVED")
end

function marks.foreignRead(id)
    local f = marks.foreign
    if id == nil or not f.unread[id] then return end
    f.unread[id], f.answered[id] = nil, true
    -- With no window of theirs on screen nothing is judged: its opening asks again.
    local shown = marks.foreignShown()
    if not shown then emptied(f.unread) end
    if next(f.unread) == nil then marks.foreignHears(false) end
    if f.reading or not shown then return end
    f.reading = BBB.ClientAfter(f.READ, function()
        f.reading = false
        BBB:RequestBagMarks()
    end) and true or false
end

function marks.foreignAt(index)
    local f = marks.foreign
    local key = f.slotKeys[index]
    return key ~= nil and not f.hidden[index] and marks.foreignVerdict(key)
        and not outlet.leaves(f, index)
end

function marks.foreignMarked(bag, slot, steady)
    local f = marks.foreignWalk(steady)
    if not f.profile or type(bag) ~= "number" or type(slot) ~= "number" then return false end
    return marks.foreignAt(slotIndex(bag, slot))
end

function marks.foreignWants(bag, slot, steady)
    local ok, yes = pcall(marks.foreignMarked, bag, slot, steady)
    return ok and yes == true
end

-- The gap the bag addon lays beside `anchor`, in units: to the nearest sibling, else the room
-- inside its parent, else the same one level up for a button nested in one of its own. Read once a
-- walk per parent.
function marks.foreignGap(anchor)
    local f = marks.foreign
    local from = anchor
    for _ = 1, 2 do
        local okUp, parent = pcall(from.GetParent, from)
        if not okUp or type(parent) ~= "table" then break end
        local known = f.gaps[parent]
        if known and known.walk == f.walked and known.stamp == f.stamp then
            if known.gap then return known.gap end
        else
            local gap
            local okKids, kids = pcall(function() return { parent:GetChildren() } end)
            for _, kid in ipairs(okKids and kids or {}) do
                if kid ~= from then
                    local between = marks.gapBetween(from, kid)
                    if between and (gap == nil or between < gap) then gap = between end
                end
            end
            gap = gap or marks.roomIn(from, parent)
            f.gaps[parent] = { walk = f.walked, stamp = f.stamp, gap = gap }
            if gap then return gap end
        end
        from = parent
    end
    return marks.GAP
end

-- With no sibling, twice the room left inside `parent` on the nearest side, since a ring takes half
-- a gap; nil where `anchor` fills the parent.
function marks.roomIn(anchor, parent)
    local al, ab, aw, ah = rectOf(anchor)
    local pl, pb, pw, ph = rectOf(parent)
    if al == nil or pl == nil then return nil end
    local room = math.min(al - pl, ab - pb, pl + pw - al - aw, pb + ph - ab - ah)
    if room > 0 and room < math.min(aw, ah) then return 2 * room end
    return nil
end

-- Pixels of the band, of the keyline, and of the band inside the edge: all of it where the gap has
-- no whole pixel a side, one of two where it has one. Where a unit is under a pixel one stands
-- alone, since a second would be over a unit deep.
function marks.foreignPixels(ratio, gap)
    if gap * ratio / 2 < 1 - 1e-6 then
        local deep = math.max(1, math.floor(2 * ratio + 1e-6))
        return deep, 0, deep
    end
    local band, keyline = marks.ringPixels(ratio, gap)
    if band == 1 and ratio >= 1 - 1e-6 then return 2, 0, 1 end
    return band, keyline, 0
end

function marks.layForeign(frame, bars, anchor)
    local f = marks.foreign
    local ratio = marks.ratio(anchor)
    -- BagFinder.lua already read the gap of its own windows.
    local gap = BBB.BagAddons.gapOf(frame)
    if gap == nil then gap = marks.foreignGap(anchor) end
    gap = gap or marks.GAP
    if f.laid[frame] == ratio and f.laidGap[frame] == gap then return end
    local band, keyline, inner = marks.foreignPixels(ratio, gap)
    local edges = { -inner / ratio, (band - inner) / ratio, (band - inner + keyline) / ratio }
    for i = 1, keyline > 0 and 8 or 4 do
        local ring = i <= 4 and 1 or 2
        laySide(bars[i], anchor, (i - 1) % 4 + 1, edges[ring], edges[ring + 1])
    end
    bars.keyline = keyline > 0
    f.laid[frame], f.laidGap[frame] = ratio, gap
end

-- Our frame for one of their buttons: hung from `parent`, the ring laid round `anchor`, taking no
-- pointer.
function marks.foreignMake(_, parent, anchor)
    local create = rawget(_G, "CreateFrame")
    if not callable(create) then return nil end
    local ok, frame = pcall(create, "Frame", nil, parent)
    if not ok or type(frame) ~= "table" then return nil end
    pcall(frame.EnableMouse, frame, false)
    marks.foreignMove(frame, anchor)
    pcall(frame.Hide, frame)
    local bars = {}
    for i = 1, 8 do
        bars[i] = markBar(frame)
        if not bars[i] then
            marks.foreign.rings[frame] = false
            return frame
        end
    end
    marks.foreign.rings[frame] = bars
    marks.foreignListen()
    return frame
end

-- The bars follow at the next paint.
function marks.foreignMove(frame, anchor)
    marks.foreign.laid[frame] = nil
    pcall(frame.ClearAllPoints, frame)
    pcall(frame.SetAllPoints, frame, anchor)
end

function marks.foreignHide(frame)
    marks.foreign.lit[frame] = nil
    local bars = marks.foreign.rings[frame]
    if bars then
        for _, bar in ipairs(bars) do pcall(bar.Hide, bar) end
    end
end

-- Answers whether the ring shows.
function marks.foreignPaint(frame, anchor, bag, slot, steady)
    local ok, shown = pcall(marks.foreignPaints, frame, anchor, bag, slot, steady)
    if ok and shown == true then return true end
    marks.foreignHide(frame)
    return false
end

function marks.foreignPaints(frame, anchor, bag, slot, steady)
    local f = marks.foreign
    local bars = f.rings[frame]
    if not bars or type(anchor) ~= "table" or not marks.foreignMarked(bag, slot, steady) then
        return false
    end
    -- One withdrawal serves these marks and those on Blizzard's bags.
    if f.armed == nil then f.armed = marks.arm() end
    if not f.armed then return false end
    marks.layForeign(frame, bars, anchor)
    for i, bar in ipairs(bars) do
        local ink = i <= 4 and f.band or f.keyline
        pcall(bar.SetColorTexture, bar, ink[1], ink[2], ink[3], 1)
        if i <= 4 or bars.keyline then pcall(bar.Show, bar) else pcall(bar.Hide, bar) end
    end
    f.lit[frame] = slotIndex(bag, slot)
    marks.listen()
    return true
end

-- The end of a burst asks for a repaint, since a count that changed in one bag can change the mark
-- of the same item in a bag the addon did not repaint.
function marks.foreignListen()
    local f = marks.foreign
    if f.listening ~= nil then return end
    f.listening = false
    local create = rawget(_G, "CreateFrame")
    if not callable(create) then return end
    local ok, frame = pcall(create, "Frame")
    if not ok or type(frame) ~= "table" or not callable(frame.RegisterEvent)
        or not callable(frame.SetScript) then
        return
    end
    pcall(frame.SetScript, frame, "OnEvent", function(_, event, id)
        if event == "GET_ITEM_INFO_RECEIVED" then return marks.foreignRead(BBB.PlainValue(id)) end
        f.serial = f.serial + 1
        if event == "BAG_UPDATE_DELAYED" then BBB:RequestBagMarks() end
    end)
    pcall(frame.RegisterEvent, frame, "BAG_UPDATE")
    pcall(frame.RegisterEvent, frame, "BAG_UPDATE_DELAYED")
    f.listening = frame
end

-- Judges every lit ring again and darkens those that no longer hold. The bag addon is asked to
-- repaint where that happened, or where a marked stack has no ring after the marks changed or a
-- window opened.
function marks.foreignSync()
    local f = marks.foreign
    if not (marks.wanted() and marks.foreignShown()) then
        for frame in pairs(f.lit) do marks.foreignHide(frame) end
        f.marked, f.opened = "", false
        return
    end
    f.serial = f.serial + 1
    marks.foreignWalk()
    local reach = BBB.BagAddons
    local slotOf = type(reach) == "table" and reach.slotOf or nil
    local withdrawn, worn = false, {}
    for frame, index in pairs(f.lit) do
        local bag, slot
        if callable(slotOf) then bag, slot = slotOf(frame) end
        if bag == nil or slotIndex(bag, slot) ~= index or not marks.foreignMarked(bag, slot) then
            marks.foreignHide(frame)
            withdrawn = true
        else
            worn[index] = true
        end
    end
    local list, bare = {}, false
    if f.profile then
        for index in pairs(f.slotKeys) do
            if marks.foreignAt(index) then
                list[#list + 1] = index
                bare = bare or not worn[index]
            end
        end
    end
    table.sort(list)
    local signature = table.concat(list, ",")
    bare = bare and (f.opened or signature ~= f.marked)
    if (withdrawn or bare) and type(reach) == "table" and callable(reach.refresh) then
        pcall(reach.refresh, "mark")
    end
    f.marked, f.opened = signature, false
    -- Rings that go dark because no withdrawal can be armed come back at the next sync that can arm
    -- one.
    if f.armed == false or (next(f.lit) ~= nil and not marks.arm()) then
        for frame in pairs(f.lit) do marks.foreignHide(frame) end
        f.marked = ""
    end
end

-- A bag addon that cannot be asked is taken to be on screen while a ring of ours is lit.
function marks.foreignShown()
    local reach = BBB.BagAddons
    if type(reach) ~= "table" or not callable(reach.shown) then return false end
    local ok, yes = pcall(reach.shown, "mark")
    if ok and yes == nil then return next(marks.foreign.lit) ~= nil end
    return ok and yes == true
end

-- BagFinder.lua ("found") draws all its own buttons at an opening, so it needs no repaint.
function marks.foreignOpened(kind)
    marks.foreign.opened = marks.foreign.opened or kind ~= "found"
    BBB:RequestBagMarks()
end

do
    local reach = BBB.BagAddons
    if BBB.IN_GAME_PRICE_DELIVERY_ENABLED and type(reach) == "table"
        and callable(reach.register) then
        reach.register("mark", { make = marks.foreignMake, move = marks.foreignMove,
            paint = marks.foreignPaint, wants = marks.foreignWants, hidden = marks.foreignHide,
            opened = marks.foreignOpened, wanted = marks.wanted, onScreen = true, dims = true })
    end
end

-- ── The item tooltip's word on a carried stack ──────────────────────────────
--
-- "auction" stands only where the rule marks the stack. "vendor" and "disenchant" need figures that
-- are the stack's own, and neither stands on a piece better than the one worn. What was bought at
-- the merchant open now is called neither "auction" nor "vendor". Retail redraws the tooltip
-- several times a second, so the bags are walked once per bag change and the last answer is kept
-- for a second at most, since a price source can also close by the clock.
local advice = {
    -- What the answer rests on that moves with no bag event, or before it.
    EVENTS = { "PLAYER_EQUIPMENT_CHANGED", "EQUIPMENT_SETS_CHANGED", "SPELLS_CHANGED" },
    -- carriedCounts' tables, and whether they still stand for the bags and for what has to stay in
    -- them (`serial`).
    counts = {}, slotKeys = {}, keyItems = {}, listable = {}, kept = {}, noValues = {}, walked = false,
    serial = nil,
    -- false where no bag event can be heard, so every answer walks the bags again.
    listening = nil,
    -- The last answer; `at` is by GetTime.
    bag = nil, slot = nil, id = nil, key = nil, count = nil, at = nil, word = nil, why = nil,
    MEMO_SECONDS = 1,
}

function advice.forget() advice.at = nil end
marks.forget = advice.forget

function advice.bagsMoved()
    advice.walked = false
    advice.at = nil
end

function advice.heard(_, event)
    if event == "BAG_UPDATE_DELAYED" then return advice.bagsMoved() end
    BBB:RequestBagMarks()
end

function advice.listen()
    if advice.listening ~= nil then return end
    advice.listening = false
    local create = rawget(_G, "CreateFrame")
    if callable(create) then
        local ok, frame = pcall(create, "Frame")
        if ok and type(frame) == "table" and callable(frame.RegisterEvent)
            and callable(frame.SetScript)
            and pcall(frame.RegisterEvent, frame, "BAG_UPDATE_DELAYED")
            and pcall(frame.SetScript, frame, "OnEvent", advice.heard) then
            advice.frame, advice.listening = frame, true
            for _, event in ipairs(advice.EVENTS) do pcall(frame.RegisterEvent, frame, event) end
        end
    end
    if callable(BBB.RegisterPriceSourcesListener) then
        pcall(BBB.RegisterPriceSourcesListener, BBB, advice.forget)
    end
    if callable(BBB.RegisterScanSnapshotListener) then
        pcall(BBB.RegisterScanSnapshotListener, BBB, advice.forget)
    end
    if callable(BBB.OnPreferenceChanged) then pcall(BBB.OnPreferenceChanged, BBB, advice.forget) end
    -- A lock pressed or released changes which stacks are counted, with no bag event.
    local lock = BBB.ItemLock
    if type(lock) == "table" and callable(lock.onChange) then
        pcall(lock.onChange, advice.bagsMoved)
    end
    -- BagSpace.lua loads after this file, so it is asked at the first tooltip.
    local space = BBB.BagSpace
    if type(space) == "table" and callable(space.onKeptChange) then
        pcall(space.onKeptChange, advice.forget)
    end
end

function advice.clock()
    local getTime = rawget(_G, "GetTime")
    if not callable(getTime) then return nil end
    local ok, now = pcall(getTime)
    if ok and type(now) == "number" and now == now then return now end
    return nil
end

function advice.measure(self, id, bag, slot, key, count)
    local link = type(key) == "string" and key or nil
    local noValue = advice.noValues[key]
    local vendor, figures, vendorPaysMore = self:StackSaleFigures(id, link, count, noValue)
    if type(figures) ~= "table" then return nil end
    local own, breaks, why = outlet.own(id, link, figures) and not oneAsks(figures), false, nil
    if own then breaks, why = outlet.breaks(self, id, link, bag, slot) end
    if breaks then return "disenchant" end
    if self:BagHighlightVerdict(id, nil, bag, slot, advice.listable, link, count, noValue) then
        -- A version nobody or one seller lists is ringed on the cheapest price of any version. WoW
        -- Forever says the same word there; Retail says none.
        return (own or foreverClient()) and "auction" or nil
    end
    if why == "raised" then return nil, "unread" end
    if why == "unknown" then return nil end
    if outlet.doubt(why) then return nil, "disenchant" end
    if not own or type(vendor) ~= "number" or vendor <= 0 then return nil end
    local held = outlet.held(id, bag, slot)
    if held == nil or held.noValue == true then return nil end
    -- The larger figure, so one cheap listing does not send a stack to a vendor while its market
    -- value brings more.
    if not callable(self.VendorIsBetter) or not callable(self.VendorHeldOff)
        or not self:VendorIsBetter(held.quality, vendor,
            math.max(figures.buyoutNet or 0, figures.marketNet or 0), vendorPaysMore)
        or self:VendorHeldOff(held) ~= nil then
        return nil
    end
    -- The list to sell never offers an item the player keeps.
    if callable(self.VendorSellKept) and self:VendorSellKept(id) ~= false then return nil end
    return "vendor"
end

-- What has to stay moves with no bag event.
function advice.keepSerial(self)
    if not callable(self.LevelingKeepSerial) then return nil end
    local ok, serial = pcall(self.LevelingKeepSerial, self)
    return ok and serial or nil
end

function advice.judge(self, id, bag, slot)
    advice.listen()
    local serial = advice.keepSerial(self)
    if not advice.walked or advice.serial ~= serial then
        carriedCounts(emptied(advice.counts), emptied(advice.listable),
            emptied(advice.slotKeys), emptied(advice.keyItems), emptied(advice.kept), nil,
            emptied(advice.noValues))
        advice.walked, advice.serial, advice.at = advice.listening == true, serial, nil
    end
    if advice.kept[slotIndex(bag, slot)] == id then return "keep" end
    -- No key: a stack no listing can take, one the player locked, or a tool.
    local key = advice.slotKeys[slotIndex(bag, slot)]
    if key ~= nil and key ~= id and advice.keyItems[key] ~= id then return nil end
    local count = key ~= nil and advice.counts[key] or nil
    local now, at = advice.clock(), advice.at
    if at ~= nil and now ~= nil and now >= at and now - at < advice.MEMO_SECONDS
        and advice.bag == bag and advice.slot == slot and advice.id == id
        and advice.key == key and advice.count == count then
        return advice.word, advice.why
    end
    local word, why
    if key ~= nil then
        word, why = advice.measure(self, id, bag, slot, key, count)
        local holds = word ~= "auction" and outlet.upgrade(self, id, bag, slot)
        if holds then word, why = nil, holds end
    else
        word, why = outlet.bound(self, id, bag, slot)
    end
    if (word == "auction" or word == "vendor") and boughtHere(id) then word = nil end
    advice.bag, advice.slot, advice.id, advice.key, advice.count = bag, slot, id, key, count
    advice.word, advice.why, advice.at = word, why, now
    return word, why
end

--- The one answer for a carried stack, which the tooltip, the ring, the list to sell and the
--- Disenchant page all follow: "auction", "vendor", "disenchant" (WoW Forever), "keep" (it has to
--- stay in the bags) or nil. Beside nil may stand a reason: "upgrade", better than the worn piece;
--- "disenchant", worth more broken down but not to be; "unread", a read raised, so no list may sell
--- it.
function BBB:StackSellAdvice(itemId, bag, slot)
    local id = whole(tonumber(itemId), 1, 2 ^ 31 - 1)
    if not id or type(bag) ~= "number" or type(slot) ~= "number"
        or not callable(self.StackSaleFigures) then
        return nil
    end
    local ok, word, why = pcall(advice.judge, self, id, bag, slot)
    if ok then return word, why end
    return nil, "unread"
end

-- Whether `word` still holds with the auction house asking `unit` copper each. A soulbound piece's
-- word rests on no auction price, so it always does.
function advice.holds(self, word, id, bag, slot, unit)
    local held = outlet.held(id, bag, slot)
    if held == nil then return false end
    if BBB.PlainValue(held.bound) == true then return true end
    local key = advice.slotKeys[slotIndex(bag, slot)]
    local link, count = type(key) == "string" and key or nil, key ~= nil and advice.counts[key] or 1
    local noValue = held.noValue
    if key ~= nil then noValue = advice.noValues[key] end
    local each, bps, total = self:VendorSellValue(id, link, noValue), self:AHPostVendorCutBps(), unit * count
    if type(each) ~= "number" then return false end
    local net, vendor = total - math.floor(total * bps / 10000), each * count
    if word == "auction" then
        local profile = self:BagHighlightProfile()
        return profile ~= nil and meets(profile, total, net, vendor)
    elseif word == "disenchant" then
        -- One piece against one, however many are carried, as outlet.better compares.
        return outlet.wins(self, held, self:DisenchantFigures(id, held.link),
            math.max(each, unit - math.floor(unit * bps / 10000))) == true
    elseif word == "vendor" then
        local pays = each > 0 and unit * (10000 - bps) < each * 10000
        return self:VendorIsBetter(held.quality, vendor, net, pays), pays
    end
    return false
end

--- Whether `word`, BBB:StackSellAdvice's answer just now for the stack in (bag, slot), is as true at
--- `unit` copper for one: a listing the player has seen since the price that answer rests on, or a
--- guildmate's (Tooltip.lua), or the one a bags row was looked up at (AHPost.lua). Beside "vendor", a
--- second answer: whether a vendor pays more than that would bring after the house's cut.
function BBB:SellAdviceHolds(word, itemId, bag, slot, unit)
    local id = whole(tonumber(itemId), 1, 2 ^ 31 - 1)
    if not id or type(bag) ~= "number" or type(slot) ~= "number" or type(unit) ~= "number" then
        return false
    end
    local ok, holds, pays = pcall(advice.holds, self, word, id, bag, slot, unit)
    return ok and holds == true, ok and pays == true
end

function outlet.read(self, id, link, bag, slot)
    local held = type(bag) == "number" and type(slot) == "number"
        and outlet.held(id, bag, slot) or nil
    -- A slot that holds something else now says nothing of this piece.
    if held == nil then bag, slot = nil, nil end
    link = held and held.link or link
    if type(link) ~= "string" then link = nil end
    local key = countKey(id, link)
    local vendor, figures = self:StackSaleFigures(id, link, 1, held and held.noValue)
    local out = {}
    if type(vendor) == "number" and vendor > 0
        and not (held and BBB.PlainValue(held.noValue) == true) then
        out.vendor = vendor
    end
    if type(figures) == "table"
        and outlet.own(id, type(key) == "string" and key or nil, figures)
        and not self:SlotNeverListable(bag, slot, id, held and held.bound, {}) then
        out.auction = figures.buyoutNet or figures.marketNet
    end
    local made = callable(self.DisenchantFigures) and self:DisenchantFigures(id, link)
    if type(made) == "table" and not (held and outlet.refused(self, held)) then
        out.disenchant = made.net
    end
    if held then
        local word, why = self:StackSellAdvice(id, bag, slot)
        out.best, out.why = word ~= "keep" and word or nil, why
    end
    return out
end

--- What one piece brings by each outlet, in copper after the house's cut; nil where that way is
--- closed or unpriced. With (bag, slot), `best` and `why` are BBB:StackSellAdvice's, "keep" left
--- out, so `best` can be "auction" with no `auction` figure: a version nobody lists. What one seller
--- asks for a version is a figure here, on which `best` never rests.
function BBB:GearOutlets(itemId, link, bag, slot)
    local id = whole(tonumber((BBB.PlainValue(itemId))), 1, 2 ^ 31 - 1)
    if not id or not callable(self.StackSaleFigures) then return nil end
    local ok, out = pcall(outlet.read, self, id, BBB.PlainValue(link), bag, slot)
    return ok and out or nil
end

--- For a list that names no price: whether the piece brings more broken down than a merchant pays,
--- whoever can break it. False for one to auction, one better than the worn piece, or one that
--- could not be read.
function BBB:WorthDisenchanting(itemId, link, bag, slot)
    local out = self:GearOutlets(itemId, link, bag, slot)
    return type(out) == "table" and type(out.disenchant) == "number" and out.disenchant > (out.vendor or 0)
        and out.best ~= "auction" and out.why ~= "upgrade" and out.why ~= "unread"
end
