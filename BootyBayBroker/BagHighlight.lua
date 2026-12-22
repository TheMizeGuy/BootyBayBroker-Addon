-- BagHighlight.lua — which carried items the bag window marks as worth auctioning, the
-- player's named rules for it, and the marks themselves. Retail and WoW Forever only:
-- `_Mainline.toc` alone lists this file, and Bags.lua draws the tickbox and the split
-- total, and asks for the marks, only where it loaded.
--
-- A RULE is two amounts, measured on what the player carries of an item in the stacks that
-- can be listed: its stacks are marked when their auction figure together is at least the
-- first, and after the auction house's cut they bring at least the second more than a
-- vendor pays for them. The measurement is VendorHistory.lua's (BBB:AuctionOverVendor), so
-- the mark and the vendor warning measure a sale alike. This file reads no price itself.
--
-- The rules are kept in the `bags` settings table: `highlight` (the tickbox; unset, the
-- edition decides),
-- `highlightProfile` (the rule in force, by id) and `highlightProfiles` (the list, written
-- only once the player changes it, so the shipped rule can follow a new default).

local _, BBB = ...

local label = BBB.LocaleLabel

BBB.BAG_HIGHLIGHT_MAX_PROFILES = 8
BBB.BAG_HIGHLIGHT_MAX_NAME_BYTES = 24
-- The gold cap in copper: the most either amount may be.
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

-- A typed name made safe to keep and draw, or nil where nothing readable is left.
local function cleanName(value)
    if type(value) ~= "string" then return nil end
    local name = BBB.SafeEcho(value, BBB.StoredBound(BBB.BAG_HIGHLIGHT_MAX_NAME_BYTES, 24))
    name = name:gsub("^%s+", ""):gsub("%s+$", "")
    if name == "" then return nil end
    return name
end

-- The shipped rule's amounts: silver decides on WoW Forever, gold on Retail. The least
-- price is the least profit, so until the player raises it only the profit decides.
local function shippedAmounts()
    local ok, version = pcall(BBB.GetGameVersion, BBB)
    if ok and version == "retail" then return 30000, 30000 end
    return 300, 300
end

local function settings()
    if not callable(BBB.ProfileTable) then return nil end
    return BBB:ProfileTable("bags")
end

-- How far into a stored list a read looks for entries it can keep.
local STORED_POSITIONS = 64

-- The stored list as this build can read it: each entry whole or left out, ids unique,
-- the first `maxProfiles()` entries that are whole, wherever in the list's first
-- STORED_POSITIONS they stand. nil where nothing readable is stored.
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

-- The list in force and whether it is the shipped one (nothing readable stored).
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

-- A stored list that is there and not a table: a later build's shape, which a write from
-- this one would replace.
local function unwritable(section)
    local list = section.highlightProfiles
    return list ~= nil and type(list) ~= "table"
end

-- Write `list` as the stored list. False where the settings table refuses the write.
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

--- The tickbox where the player never set it: on for WoW Forever, off on Retail.
function BBB:BagHighlightDefault()
    local ok, version = pcall(self.GetGameVersion, self)
    return ok and version == "forever"
end

--- Is the tickbox on? An unset cell reads the edition's default; false for every
--- unreadable answer.
function BBB:BagHighlightEnabled()
    local ok, section = pcall(settings)
    if not ok or section == nil then return false end
    local on = section.highlight
    if on == nil then return self:BagHighlightDefault() end
    return on == true
end

--- Tick or untick it. Answers true, or nil, `unreadable` and the sentence to show.
function BBB:SetBagHighlightEnabled(on)
    local ok, section = pcall(settings)
    if not ok or section == nil then return refuse("unreadable") end
    if not pcall(function() section.highlight = on and true or false end) then
        return refuse("unreadable")
    end
    changed(PREFERENCE)
    return true
end

--- The player's profiles in order, each `{ id, name, minPrice, minGain }` (a copy, the
--- name as drawn), then the id of the one in force and whether the list is the shipped
--- one. nil where the settings cannot be read.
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

--- The profile in force, as BagHighlightProfiles spells one, or nil.
function BBB:BagHighlightProfile()
    local list, activeId = self:BagHighlightProfiles()
    if not list then return nil end
    for i = 1, #list do
        if list[i].id == activeId then return list[i] end
    end
    return nil
end

--- Put the profile `id` in force. Answers true, or nil, the refusal word and its sentence.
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

--- Add a profile carrying the amounts of the one in force, and put it in force. Answers
--- its id, or nil, the refusal word (`full`, `unreadable`) and its sentence.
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
    -- The smallest id no profile holds: always a few past one, never past what a read keeps.
    local id = 1
    while held[id] do id = id + 1 end
    -- Named when made, so a profile keeps its name when one before it is deleted.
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

--- Change a profile: `changes.name`, `changes.minPrice` and `changes.minGain`, each
--- optional. Refused whole rather than clamped; answers true, or nil, the refusal word
--- (`missing`, `name`, `taken`, `invalid`, `unreadable`) and its sentence.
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
        -- The first profile's shipped word is not a stored name.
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

--- Delete a profile; the first one left takes its place where it was in force. Answers
--- true, or nil, the refusal word (`last`, `missing`, `unreadable`) and its sentence.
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

-- Ceilings on what the client may claim, as Bags.lua bounds its own walk.
local MAX_CONTAINER_SLOTS, MAX_STACK = 400, 10000

-- One carried slot's place in a per-walk table: no bag holds MAX_CONTAINER_SLOTS + 1.
local function slotIndex(bag, slot)
    return bag * (MAX_CONTAINER_SLOTS + 1) + slot
end

-- What a stack is counted under: its item id, or its own link where that names a version
-- of the item (a suffix, bonus ids, or a link this file cannot read into the base item),
-- since a vendor pays differently for one of those. A plain item's link carries fields no
-- price reads, and stacks of it must not count apart for them.
local function countKey(itemId, link)
    if type(link) ~= "string" then return itemId end
    local parse = BBB.Containers.ParseItemLink
    if not callable(parse) then return link end
    local ok, id, variant, representable = pcall(parse, link)
    if ok and id == itemId and variant == nil and representable == true then return itemId end
    return link
end

-- The stacks the held leveling routes keep (Leveling.lua, WoW Forever), read now, or nil.
local function keptStacks()
    if not callable(BBB.LevelingKeptStacks) then return nil end
    local ok, walk = pcall(BBB.LevelingKeptStacks, BBB)
    if ok and type(walk) == "table" and type(walk.kept) == "table" then return walk end
    return nil
end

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

-- A profession tool or fishing pole on WoW Forever (Bag space's own list): never marked.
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

-- The player's Hide list on the Auctioning tab read once (AHPost.lua `BBB:AHPostHiddenTest`):
-- a test of (bag, slot, itemId, link), or nil where nothing is hidden.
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

-- What the carried bags hold in stacks that can be listed: how many of each, by countKey,
-- into `counts`, with each such slot's key into `slotKeys` and a link's item id into
-- `keyItems` where those are given. `memo` is BBB:SlotNeverListable's. A stack the
-- player locked (BBB.Containers.playerHeld) is neither counted nor keyed, nor a tool, nor a
-- stack a held leveling route keeps, whose item id goes into `kept` by slot where given. A
-- counted stack of an item the player hid from Auctioning goes into `hidden` by slot where
-- given: it is never marked.
local function carriedCounts(counts, memo, slotKeys, keyItems, kept, hidden)
    local containers = BBB.Containers
    if type(containers) ~= "table" or not callable(containers.carriedBags)
        or not callable(containers.numSlots) or not callable(containers.slotItem)
        or not callable(BBB.SlotNeverListable) then
        return counts
    end
    local playerHeld = callable(containers.playerHeld) and containers.playerHeld or nil
    local walk, forever = keptStacks(), foreverClient()
    local hides = hidden ~= nil and hiddenTest() or nil
    for _, bag in ipairs(containers.carriedBags()) do
        local okSlots, slots = pcall(containers.numSlots, bag)
        slots = okSlots and tonumber(slots) or 0
        if slots ~= slots or slots < 0 then slots = 0 end
        if slots > MAX_CONTAINER_SLOTS then slots = MAX_CONTAINER_SLOTS end
        for slot = 1, math.floor(slots) do
            local ok, itemId, stack, isBound, _, link = pcall(containers.slotItem, bag, slot)
            -- A slot whose id or count the client answers as a secret counts for nothing.
            itemId = ok and whole(tonumber(BBB.PlainValue(itemId)), 1, 2 ^ 31 - 1) or nil
            stack = itemId and tonumber(BBB.PlainValue(stack)) or nil
            stack = stack and stack == stack and whole(math.floor(stack), 1, MAX_STACK) or nil
            local keptId = itemId and keptAt(walk, bag, slot)
            if keptId and kept then kept[slotIndex(bag, slot)] = keptId end
            if itemId and stack and not keptId and not (playerHeld and playerHeld(bag, slot))
                and not isTool(itemId, forever)
                and not BBB:SlotNeverListable(bag, slot, itemId, isBound, memo) then
                local key = countKey(itemId, link)
                counts[key] = (counts[key] or 0) + stack
                if slotKeys then slotKeys[slotIndex(bag, slot)] = key end
                if keyItems and key ~= itemId then keyItems[key] = itemId end
                if isHidden(hides, bag, slot, itemId, link) then
                    hidden[slotIndex(bag, slot)] = true
                end
            end
        end
    end
    return counts
end

-- Does `profile` mark `count` of this item, carried in stacks that can be listed? Both
-- amounts are measured on the count: what that many are priced at, and what they bring
-- over a vendor once the house took its cut of the whole sale.
local function measure(profile, itemId, link, count)
    if type(count) ~= "number" or count < 1 then return false end
    local ok, total, net, vendor = pcall(BBB.AuctionOverVendor, BBB, itemId, link, count)
    if not ok or type(total) ~= "number" or type(net) ~= "number"
        or type(vendor) ~= "number" then
        return false
    end
    return total >= profile.minPrice and net - vendor >= profile.minGain
end

--- Does the rule in force mark this stack? True only on a positive reading: the stack
--- can be listed (BBB:SlotNeverListable; `memo` is the caller's per-walk table), its item
--- is not one the player hid from Auctioning (where the stack is named by its slot), a source
--- of the player's own prices it, and both amounts are met by `count` of the item, against
--- what a vendor pays for the stack `link` names where that is a version of the item.
--- `count` left out is what the carried bags hold of it in stacks that can be listed, read
--- here by one walk: of the stack in (bag, slot) where that slot holds this item, else of
--- `link`, else of the plain item. A boolean and nothing else: the figures are
--- BBB:AuctionOverVendor's to give.
function BBB:BagHighlightVerdict(itemId, isBound, bag, slot, memo, link, count)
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
            -- The slot's own key where it holds this item, so a caller with no link asks
            -- about the stack it named.
            local slotKeys, keyItems, kept, hidden = {}, {}, {}, {}
            local counts = carriedCounts({}, memo, slotKeys, keyItems, kept, hidden)
            if named and (kept[slotIndex(bag, slot)] ~= nil or hidden[slotIndex(bag, slot)]) then
                return false
            end
            local held = named and slotKeys[slotIndex(bag, slot)] or nil
            if held ~= nil and (held == id or keyItems[held] == id) then key = held end
            count = counts[key]
        elseif named and keptAt(keptStacks(), bag, slot) ~= nil then
            return false
        elseif named then
            -- The stack in the named slot, where its item is one the player hid.
            local test = hiddenTest()
            if test ~= nil and type(containers) == "table" and callable(containers.slotItem) then
                local read, slotId, _, _, _, slotLink = pcall(containers.slotItem, bag, slot)
                slotId = read and tonumber(BBB.PlainValue(slotId)) or nil
                if slotId == id and isHidden(test, bag, slot, id, slotLink) then return false end
            end
        end
        return measure(profile, id, type(key) == "string" and key or nil, count)
    end)
    return ok and marked == true
end

--- The rule in force as one sentence for a hover, or nil where it cannot be read. Its
--- amounts are written as money in a sentence is ("10s 0c", never "0g 10s 0c").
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
-- On Blizzard's own bag windows (the merged ContainerFrameCombinedBags and the pooled
-- ContainerFrameN), each item button whose stack the rule marks is ringed OUTSIDE its
-- edges, in the gap Blizzard leaves between buttons: a light band against the edge (the
-- palette's `mark.bag`) and a dark keyline round it, each a whole number of physical
-- pixels, so the client draws every side alike. No border of Blizzard's stands there:
-- the icon, its quality or quest border, its count and every glyph on it stay in view,
-- and where two marked buttons stand side by side a pixel of the gap stays between
-- their rings.
--
-- A bag search dims what it filters out, and an item context what it rules out, with an
-- overlay over the button alone, which the ring stands clear of: while either shows, a
-- repaint dims the ring as the overlay dims the button, and a search asks for one.
--
-- NOTHING IS WRITTEN ONTO A BLIZZARD FRAME: a key set from addon code taints the button
-- the player's clicks use items through. Each texture is made by the button's own
-- CreateTexture and kept here, keyed weakly by the button.
--
-- A mark stands on a price, so it is withdrawn as the bag line's figure is. One walk per
-- repaint, over the carried bags and not the buttons, since the rule counts what a shut
-- bag holds too: Bags.lua asks for one on every trigger that can change an answer
-- (BBB:RequestBagMarks), coalesced to one a frame, and one callback is armed for the
-- earliest instant a source closes by the clock. A mark that could not be withdrawn
-- then is not drawn.
local marks = {
    -- The gap Blizzard lays between two item buttons, in units, where the window's own
    -- buttons do not say: a ring takes at most half of it less a pixel a side.
    GAP = 5,
    -- The band's thickness where the gap has room for it, and the keyline's, in
    -- physical pixels.
    BAND = 2, KEYLINE = 1,
    -- What a search's or an item context's overlay leaves of what it covers.
    DIMMED = 0.2,
    OVERLAYS = { "searchOverlay", "ItemContextOverlay" },
    -- Ceilings on what the client may claim, as Bags.lua bounds its own walk.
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
    -- Per walk, emptied at its start: the windows; what the carried bags hold in stacks
    -- that can be listed (carriedCounts: the count by link else id, each such slot's key,
    -- a link's item id, the slots whose item the player hid from Auctioning); the rule's
    -- answer by that key; and BBB:SlotNeverListable's own memo. `band` and `keyline` are
    -- the ring's inks; `profile` the rule in force, read once.
    windows = {}, counts = {}, slotKeys = {}, keyItems = {}, verdicts = {}, listable = {},
    hidden = {}, band = {}, keyline = {}, profile = nil,
}

local function emptied(list)
    for key in pairs(list) do list[key] = nil end
    return list
end

-- Blizzard's bag windows on screen that enumerate their item buttons, into
-- `marks.windows`; answers how many. A bag addon's own window is none of them, nor is a
-- window Blizzard has not sized yet: its GetBagSize, which the enumerator asks, writes the
-- size where none is set, and a write made from here would taint it.
function marks.findWindows()
    local windows = emptied(marks.windows)
    local count = tonumber(rawget(_G, "NUM_CONTAINER_FRAMES"))
    if not count or count ~= count or count < 1 then count = marks.FRAMES_DEFAULT end
    count = math.min(math.floor(count), marks.MAX_FRAMES)
    for i = 0, count do
        local frame = i == 0 and rawget(_G, "ContainerFrameCombinedBags")
            or rawget(_G, "ContainerFrame" .. i)
        -- On the screen, not merely shown: a bag addon may keep the window under a hidden
        -- parent, with no points or at a scale of nothing (BBB.OnScreen).
        if BBB.OnScreen(frame, false) and callable(frame.EnumerateValidItems)
            and type(frame.size) == "number" then
            windows[#windows + 1] = frame
        end
    end
    return #windows
end

-- The kill switch, then the player's tickbox. A switch only hides.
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

-- One bar of the ring on `button`, hidden, at sublevel 2 of the overlay. Declared
-- decoration, the kit's word for a region that lies past its owner's edge by design.
-- Nil where the client cannot make it whole.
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

-- The button's ring, its eight bars, made on first need; nil where the client cannot
-- make one.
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

-- Physical pixels per unit of `button` (the kit's own reading), else 1.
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

-- The band's and the keyline's physical pixels at `ratio` beside a `gap`-unit gap: a ring
-- takes at most half the gap a side, so two marked neighbours' rings never share a pixel.
-- The band keeps two pixels wherever the gap has them and gives the keyline up first.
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

-- The gap between two item buttons side by side or one over the other, in units, or nil
-- where their rectangles do not say.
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

-- The gap a window lays between its buttons, read off its first two once a walk.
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

-- One side of a ring whose inner edge stands `inner` units out from the button's edge and
-- whose outer edge `outer`: the top and bottom run the ring's whole width, the sides the
-- height between them. 1 top, 2 bottom, 3 left, 4 right.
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

-- Lay the ring at the button's pixel ratio beside the walked window's gap, again only
-- when either moved. `mark.keyline` says whether the keyline has room to show.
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

-- A bag search moves Blizzard's overlays with no paint pass of its own, so the first mark
-- lit sets one listener for it, a frame of this file's own.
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

-- Is the button under one of Blizzard's dimming overlays?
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

-- Does the rule in force mark the stacks `key` names (carriedCounts)? Judged once per
-- walk.
function marks.verdict(key)
    local known = marks.verdicts[key]
    if known == nil then
        local link = type(key) == "string" and key or nil
        local ok, marked = pcall(measure, marks.profile, link and marks.keyItems[key] or key,
            link, marks.counts[key])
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
    -- A slot with a key is a carried stack that can be listed.
    local key = marks.slotKeys[slotIndex(bag, slot)]
    if key == nil or marks.hidden[slotIndex(bag, slot)] or not marks.verdict(key) then return end
    local mark = marks.texture(button)
    if not mark then return end
    marks.lay(button, mark)
    marks.listen()
    -- Painted at every lighting: the palette, or a search, can change under a mark.
    local alpha = dimmed(button) and marks.DIMMED or 1
    for i, bar in ipairs(mark) do
        local ink = i <= 4 and marks.band or marks.keyline
        pcall(bar.SetColorTexture, bar, ink[1], ink[2], ink[3], alpha)
        if i <= 4 or mark.keyline then pcall(bar.Show, bar) else pcall(bar.Hide, bar) end
    end
    marks.lit[button] = true
    marks.stamp[button] = marks.walk
end

-- Arm the withdrawal of the marks just lit at the earliest open deadline
-- (BBB:PriceSurfaceExpiresAt), reusing one already pending for that instant or sooner.
-- Answers whether the marks may stand: a callback is pending, or every open source is
-- open-ended and nothing ends by the clock.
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

-- The rule in force for this walk, or nil where none can be read or measured.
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
        carriedCounts(emptied(marks.counts), emptied(marks.listable), emptied(marks.slotKeys),
            emptied(marks.keyItems), nil, emptied(marks.hidden))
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
    -- What this walk did not light goes dark: a window that shut, a stack that moved, a
    -- rule or a source that no longer marks it.
    for button in pairs(marks.lit) do
        if marks.stamp[button] ~= marks.walk then hideMark(button) end
    end
    if next(marks.lit) ~= nil and not marks.arm() then marks.clear() end
end

-- One repaint. A walk that raised leaves no mark standing.
function marks.run()
    marks.pending = false
    if not pcall(marks.paint) then pcall(marks.clear) end
    pcall(marks.foreignSync)
end

--- Repaint the marks on the next frame, however many callers ask before it. A trigger,
--- like BBB:RefreshBagValue: every path runs the rule again, so it cannot light a mark the
--- gates refused. With nothing lit and nothing to light it arms nothing.
function BBB:RequestBagMarks()
    marks.foreign.serial = marks.foreign.serial + 1
    if marks.pending then return end
    if next(marks.lit) == nil and next(marks.foreign.lit) == nil
        and not (marks.wanted() and (marks.foreignShown() or marks.findWindows() > 0)) then
        return
    end
    marks.pending = BBB.ClientAfter(0, marks.run) and true or false
    if not marks.pending then marks.run() end
end

-- A Hide or a Show again on the Auctioning list moves no stack, so no bag event follows it:
-- the marks follow the list's own notice (AHPost.lua `hiddenChanged`).
if callable(BBB.OnPreferenceChanged) then
    BBB:OnPreferenceChanged(function(id)
        if id == "auctioning.hidden" then BBB:RequestBagMarks() end
    end)
end

-- ── The marks in another addon's bags (BagAddons.lua) ───────────────────────
--
-- A bag addon's own item buttons wear the same ring, on a frame of ours an adapter hangs in each
-- of their buttons: outside the button where the gap that addon lays leaves a whole pixel a side,
-- inside the edge where it does not, two units at most there so it never reaches the stack count.
-- What a button shows is judged from the slot it names by one walk of the carried bags a frame,
-- never one per button, and with the tickbox or the kill switch off, or with no ring lit and no
-- window of theirs on screen, nothing is walked. Nothing of ours dims a ring: a bag addon's search
-- that dims the frame ours hangs in dims the ring with it.
-- Every ring lit is judged again at each repaint of ours, in combat too:
-- its bars are our own regions, so a source that closes takes them on time, and the bag addon is
-- asked to repaint once the marked stacks change.
marks.foreign = {
    -- The walk: when (GetTime) and at which serial; a bag event, a trigger of
    -- BBB:RequestBagMarks and every repaint of ours move the serial.
    stamp = nil, serial = 0, walked = -1, profile = nil, armed = nil,
    counts = {}, slotKeys = {}, keyItems = {}, listable = {}, verdicts = {}, hidden = {},
    band = {}, keyline = {},
    rings = setmetatable({}, { __mode = "k" }),     -- our frame -> its eight bars, or false
    lit = setmetatable({}, { __mode = "k" }),       -- our frame -> the slot index it rings
    laid = setmetatable({}, { __mode = "k" }),      -- our frame -> the pixel ratio laid at
    laidGap = setmetatable({}, { __mode = "k" }),   -- our frame -> the gap laid beside
    gaps = setmetatable({}, { __mode = "k" }),      -- a parent of theirs -> { walk, gap }
    marked = "",        -- the marked slots at the last check, as one string
    listening = nil,
}

function marks.foreignClock()
    local getTime = rawget(_G, "GetTime")
    if not callable(getTime) then return nil end
    local ok, now = pcall(getTime)
    now = ok and BBB.PlainValue(now) or nil
    if type(now) == "number" and now == now then return now end
    return nil
end

-- The walk this frame stands on, made where none does.
function marks.foreignWalk()
    local f = marks.foreign
    marks.foreignListen()
    local now = marks.foreignClock()
    if now ~= nil and f.stamp == now and f.walked == f.serial then return f end
    f.stamp, f.walked, f.armed = now, f.serial, nil
    emptied(f.verdicts)
    emptied(f.counts)
    emptied(f.listable)
    emptied(f.slotKeys)
    emptied(f.keyItems)
    emptied(f.hidden)
    f.profile = marks.wanted() and marks.rule() or nil
    if f.profile then carriedCounts(f.counts, f.listable, f.slotKeys, f.keyItems, nil, f.hidden) end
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
        local ok, yes = pcall(measure, f.profile, link and f.keyItems[key] or key, link,
            f.counts[key])
        known = ok and yes == true
        f.verdicts[key] = known
    end
    return known
end

-- Does the rule in force mark the carried stack in (bag, slot)?
function marks.foreignMarked(bag, slot)
    local f = marks.foreignWalk()
    if not f.profile or type(bag) ~= "number" or type(slot) ~= "number" then return false end
    local key = f.slotKeys[slotIndex(bag, slot)]
    return key ~= nil and not f.hidden[slotIndex(bag, slot)] and marks.foreignVerdict(key)
end

function marks.foreignWants(bag, slot)
    local ok, yes = pcall(marks.foreignMarked, bag, slot)
    return ok and yes == true
end

-- The gap the bag addon lays beside `anchor`, in its units: the nearest of its siblings in a row
-- or a column, else the room it leaves inside its parent (marks.roomIn), else the same of its
-- parent's, for a button that hangs in one of its own; read once a walk for each parent; the
-- game's own where nothing says.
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

-- With no sibling beside it, the room `anchor` leaves inside `parent` on its nearest side, as
-- the gap whose half it may take (a List row's icon in its row); nil where it fills the parent.
function marks.roomIn(anchor, parent)
    local al, ab, aw, ah = rectOf(anchor)
    local pl, pb, pw, ph = rectOf(parent)
    if al == nil or pl == nil then return nil end
    local room = math.min(al - pl, ab - pb, pl + pw - al - aw, pb + ph - ab - ah)
    if room > 0 and room < math.min(aw, ah) then return 2 * room end
    return nil
end

-- The band's and the keyline's pixels in a foreign button, and whether the ring goes inside the
-- edge: there where the gap leaves no whole pixel a side.
function marks.foreignPixels(ratio, gap)
    if gap * ratio / 2 < 1 - 1e-6 then
        return math.max(1, math.floor(2 * ratio + 1e-6)), 0, true
    end
    local band, keyline = marks.ringPixels(ratio, gap)
    return band, keyline, false
end

function marks.layForeign(frame, bars, anchor)
    local f = marks.foreign
    local ratio, gap = marks.ratio(anchor), marks.foreignGap(anchor)
    if f.laid[frame] == ratio and f.laidGap[frame] == gap then return end
    local band, keyline, inside = marks.foreignPixels(ratio, gap)
    local edges = inside and { -band / ratio, 0 } or { 0, band / ratio, (band + keyline) / ratio }
    for i = 1, 8 do
        local ring = i <= 4 and 1 or 2
        if edges[ring + 1] ~= nil then
            laySide(bars[i], anchor, (i - 1) % 4 + 1, edges[ring], edges[ring + 1])
        end
    end
    bars.keyline = keyline > 0
    f.laid[frame], f.laidGap[frame] = ratio, gap
end

-- Our frame for one of their buttons: hung from `parent`, the ring laid round `anchor`, taking
-- no pointer. Its bars are made with it.
function marks.foreignMake(_, parent, anchor)
    local create = rawget(_G, "CreateFrame")
    if not callable(create) then return nil end
    local ok, frame = pcall(create, "Frame", nil, parent)
    if not ok or type(frame) ~= "table" then return nil end
    pcall(frame.EnableMouse, frame, false)
    pcall(frame.SetAllPoints, frame, anchor)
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

function marks.foreignHide(frame)
    marks.foreign.lit[frame] = nil
    local bars = marks.foreign.rings[frame]
    if bars then
        for _, bar in ipairs(bars) do pcall(bar.Hide, bar) end
    end
end

-- The ring for the carried slot (bag, slot) on our frame in one of their buttons; answers
-- whether it shows.
function marks.foreignPaint(frame, anchor, bag, slot)
    local ok, shown = pcall(marks.foreignPaints, frame, anchor, bag, slot)
    if ok and shown == true then return true end
    marks.foreignHide(frame)
    return false
end

function marks.foreignPaints(frame, anchor, bag, slot)
    local f = marks.foreign
    local bars = f.rings[frame]
    if not bars or type(anchor) ~= "table" or not marks.foreignMarked(bag, slot) then
        return false
    end
    -- One withdrawal pending for the marks, Blizzard's and these alike.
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

-- Bag events move the walk's serial, from the first walk on; the last of a burst asks for a
-- repaint, since a count that changed in one bag can change the mark of the same item in a bag
-- the addon did not repaint.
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
    pcall(frame.SetScript, frame, "OnEvent", function(_, event)
        f.serial = f.serial + 1
        if event == "BAG_UPDATE_DELAYED" then BBB:RequestBagMarks() end
    end)
    pcall(frame.RegisterEvent, frame, "BAG_UPDATE")
    pcall(frame.RegisterEvent, frame, "BAG_UPDATE_DELAYED")
    f.listening = frame
end

-- At each repaint of ours: every lit ring whose button names another slot now, or whose stack
-- the rule no longer marks, goes dark here; the bag addon is asked to repaint where that
-- happened or the marked stacks changed. With nothing lit, and nothing wanted or no window of a
-- bag addon that draws the ring on screen, nothing is walked, and the next walk that marks a
-- stack asks for a repaint.
function marks.foreignSync()
    local f = marks.foreign
    if next(f.lit) == nil and not (marks.wanted() and marks.foreignShown()) then
        f.marked = ""
        return
    end
    f.serial = f.serial + 1
    marks.foreignWalk()
    local reach = BBB.BagAddons
    local slotOf = type(reach) == "table" and reach.slotOf or nil
    local withdrawn = false
    for frame, index in pairs(f.lit) do
        local bag, slot
        if callable(slotOf) then bag, slot = slotOf(frame) end
        if bag == nil or slotIndex(bag, slot) ~= index or not marks.foreignMarked(bag, slot) then
            marks.foreignHide(frame)
            withdrawn = true
        end
    end
    local list = {}
    if f.profile then
        for index, key in pairs(f.slotKeys) do
            if marks.foreignVerdict(key) then list[#list + 1] = index end
        end
    end
    table.sort(list)
    local signature = table.concat(list, ",")
    if (withdrawn or signature ~= f.marked) and type(reach) == "table"
        and callable(reach.refresh) then
        pcall(reach.refresh)
    end
    f.marked = signature
    -- Rings taken down, or left unlit by a repaint inside this walk, for want of a withdrawal to
    -- arm come back at the next sync that can arm one.
    if f.armed == false or (next(f.lit) ~= nil and not marks.arm()) then
        for frame in pairs(f.lit) do marks.foreignHide(frame) end
        f.marked = ""
    end
end

function marks.foreignShown()
    local reach = BBB.BagAddons
    if type(reach) ~= "table" or not callable(reach.shown) then return false end
    local ok, yes = pcall(reach.shown, "mark")
    return ok and yes == true
end

-- A bag addon's window that does not repaint at its open showed: walked, and asked for again
-- where the marked stacks changed while it was shut.
function marks.foreignOpened() BBB:RequestBagMarks() end

do
    local reach = BBB.BagAddons
    if BBB.IN_GAME_PRICE_DELIVERY_ENABLED and type(reach) == "table"
        and callable(reach.register) then
        reach.register("mark", { make = marks.foreignMake, paint = marks.foreignPaint,
            wants = marks.foreignWants, hidden = marks.foreignHide,
            opened = marks.foreignOpened })
    end
end

-- ── The item tooltip's word on a carried stack ──────────────────────────────
--
-- Tooltip.lua says "Auction it" over a stack exactly where the rule in force marks it,
-- and "Vendor it" where a vendor pays more for it than every auction figure of the
-- player's own brings after the house's exact share, as the merchant's list to sell weighs
-- it (BBB:StackSaleFigures' third answer); else nothing. Both
-- only on figures that are the stack's own, never on a stack that cannot be listed, and
-- "Vendor it" never on a worn one, which a vendor pays less for, nor on a kept item. Retail
-- re-dispatches the tooltip several times a second, so what the carried bags hold is walked
-- once per bag change, and the last answer is kept for its slot until the bags, a price
-- source, a setting or the kept list moves, and a second at most: a source can also close
-- by the clock.
local advice = {
    -- What the carried bags hold in stacks that can be listed (carriedCounts), and whether
    -- that stands for the bags as they are and for what the leveling routes keep (`serial`).
    counts = {}, slotKeys = {}, keyItems = {}, listable = {}, kept = {}, walked = false,
    serial = nil,
    -- true once a bag change empties `walked`, false where nothing can say so.
    listening = nil,
    -- The last answer: its slot, key, count and when, by the frame clock.
    bag = nil, slot = nil, key = nil, count = nil, at = nil, word = nil,
    MEMO_SECONDS = 1,
}

function advice.forget() advice.at = nil end

function advice.bagsMoved()
    advice.walked = false
    advice.at = nil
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
            and pcall(frame.SetScript, frame, "OnEvent", advice.bagsMoved) then
            advice.frame, advice.listening = frame, true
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
    -- A Keep or Offer again moves Vendor it. BagSpace.lua loads after this file, so it is
    -- asked here, at the first tooltip.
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

-- An item the shipped suffix table says comes in no versions (WoW Forever), whatever its
-- link carries.
function advice.plain(id)
    local rolls = BBB.ItemRollsSuffixes
    if not callable(rolls) then return false end
    local ok, listed = pcall(rolls, BBB, id)
    return ok and listed == false
end

function advice.measure(self, id, bag, slot, key, count)
    local link = type(key) == "string" and key or nil
    local vendor, figures, vendorPaysMore = self:StackSaleFigures(id, link, count)
    if type(figures) ~= "table" then return nil end
    if figures.exact ~= true and link ~= nil and not advice.plain(id) then return nil end
    if self:BagHighlightVerdict(id, nil, bag, slot, advice.listable, link, count) then
        return "auction"
    end
    if type(vendor) ~= "number" or vendor <= 0 or vendorPaysMore ~= true then
        return nil
    end
    if not callable(self.VendorStackDamaged) or self:VendorStackDamaged(bag, slot) ~= false then
        return nil
    end
    -- An item the player keeps is one the list to sell never offers.
    if callable(self.VendorSellKept) and self:VendorSellKept(id) ~= false then return nil end
    return "vendor"
end

-- What the held leveling routes keep moves with no bag event: a paint or the switch.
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
            emptied(advice.slotKeys), emptied(advice.keyItems), emptied(advice.kept))
        advice.walked, advice.serial, advice.at = advice.listening == true, serial, nil
    end
    if advice.kept[slotIndex(bag, slot)] == id then return "keep" end
    local key = advice.slotKeys[slotIndex(bag, slot)]
    if key == nil or (key ~= id and advice.keyItems[key] ~= id) then return nil end
    local count = advice.counts[key]
    local now, at = advice.clock(), advice.at
    if at ~= nil and now ~= nil and now >= at and now - at < advice.MEMO_SECONDS
        and advice.bag == bag and advice.slot == slot and advice.key == key
        and advice.count == count then
        return advice.word
    end
    local word = advice.measure(self, id, bag, slot, key, count)
    advice.bag, advice.slot, advice.key, advice.count = bag, slot, key, count
    advice.word, advice.at = word, now
    return word
end

--- What the item tooltip says of the stack in (bag, slot) of the carried bags while it
--- shows `itemId`: "auction", "vendor", "keep" where a held leveling route keeps the stack
--- (BBB:LevelingKeepCount says how many), or nil (above). A word and nothing else: the
--- figures are BBB:StackSaleFigures' and BBB:AuctionOverVendor's to give.
function BBB:StackSellAdvice(itemId, bag, slot)
    local id = whole(tonumber(itemId), 1, 2 ^ 31 - 1)
    if not id or type(bag) ~= "number" or type(slot) ~= "number"
        or not callable(self.StackSaleFigures) then
        return nil
    end
    local ok, word = pcall(advice.judge, self, id, bag, slot)
    if ok then return word end
    return nil
end
