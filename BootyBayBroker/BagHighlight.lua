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
-- The rules are kept in the `bags` settings table: `highlight` (the tickbox),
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

-- The shipped rule's amounts: silver decides on WoW Forever, gold on Retail.
local function shippedAmounts()
    local ok, version = pcall(BBB.GetGameVersion, BBB)
    if ok and version == "retail" then return 100000, 30000 end
    return 1000, 300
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

--- Is the tickbox on? False for every unreadable answer.
function BBB:BagHighlightEnabled()
    local ok, section = pcall(settings)
    if not ok or section == nil then return false end
    return section.highlight == true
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

-- What the carried bags hold in stacks that can be listed: how many of each, by countKey,
-- into `counts`, with each such slot's key into `slotKeys` and a link's item id into
-- `keyItems` where those are given. `memo` is BBB:SlotNeverListable's.
local function carriedCounts(counts, memo, slotKeys, keyItems)
    local containers = BBB.Containers
    if type(containers) ~= "table" or not callable(containers.carriedBags)
        or not callable(containers.numSlots) or not callable(containers.slotItem)
        or not callable(BBB.SlotNeverListable) then
        return counts
    end
    for _, bag in ipairs(containers.carriedBags()) do
        local okSlots, slots = pcall(containers.numSlots, bag)
        slots = okSlots and tonumber(slots) or 0
        if slots ~= slots or slots < 0 then slots = 0 end
        if slots > MAX_CONTAINER_SLOTS then slots = MAX_CONTAINER_SLOTS end
        for slot = 1, math.floor(slots) do
            local ok, itemId, stack, isBound, _, link = pcall(containers.slotItem, bag, slot)
            itemId = ok and whole(tonumber(itemId), 1, 2 ^ 31 - 1) or nil
            stack = itemId and tonumber(stack) or nil
            stack = stack and stack == stack and whole(math.floor(stack), 1, MAX_STACK) or nil
            if itemId and stack and not BBB:SlotNeverListable(bag, slot, itemId, isBound, memo) then
                local key = countKey(itemId, link)
                counts[key] = (counts[key] or 0) + stack
                if slotKeys then slotKeys[slotIndex(bag, slot)] = key end
                if keyItems and key ~= itemId then keyItems[key] = itemId end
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
--- can be listed (BBB:SlotNeverListable; `memo` is the caller's per-walk table), a source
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
        local id = tonumber(itemId)
        local key = id and countKey(id, link)
        if count == nil then
            -- The slot's own key where it holds this item, so a caller with no link asks
            -- about the stack it named.
            local slotKeys, keyItems = {}, {}
            local counts = carriedCounts({}, memo, slotKeys, keyItems)
            local held = type(bag) == "number" and type(slot) == "number"
                and slotKeys[slotIndex(bag, slot)] or nil
            if held ~= nil and (held == id or keyItems[held] == id) then key = held end
            count = counts[key]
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
        "Marks an item when all you carry of it is priced at %s or more and brings at least"
            .. " %s more than a vendor pays, after the auction house's cut.",
        price, gain)
end

-- ── The marks ───────────────────────────────────────────────────────────────
--
-- On Blizzard's own bag windows (the merged ContainerFrameCombinedBags and the pooled
-- ContainerFrameN), each item button whose stack the rule marks carries a tag in its top
-- right corner: a plate in the palette's accent with the auction house's own favourite
-- star on it in the accent's text ink. A shape, in the one corner Blizzard's button
-- leaves empty (its junk coin, upgrade arrow and quality pip stand top left, the stack
-- count bottom right), so it reads on any icon without its colour and is neither the
-- quality border nor the new-item glow.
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
    ATLAS = "auctionhouse-icon-favorite",
    -- The plate, one unit inside the button's corner and narrow enough to clear the
    -- glyphs Blizzard's button draws from its top left; the star on it keeps the atlas's
    -- own 40 by 36.
    PLATE_WIDTH = 15, PLATE_HEIGHT = 14, INSET = 1,
    STAR_WIDTH = 13, STAR_HEIGHT = 11.7,
    -- Ceilings on what the client may claim, as Bags.lua bounds its own walk.
    FRAMES_DEFAULT = 13, MAX_FRAMES = 32, MAX_BUTTONS = 400,
    textures = setmetatable({}, { __mode = "k" }),  -- button -> { plate, star }, or false
    lit = setmetatable({}, { __mode = "k" }),       -- button -> true while its mark shows
    stamp = setmetatable({}, { __mode = "k" }),     -- button -> the walk that last lit it
    walk = 0,
    pending = false,   -- a repaint is queued for the next frame
    retraction = nil,  -- the one withdrawal pending, `{ deadline }`
    -- Per walk, emptied at its start: the windows; what the carried bags hold in stacks
    -- that can be listed (carriedCounts: the count by link else id, each such slot's key,
    -- a link's item id); the rule's answer by that key; and BBB:SlotNeverListable's own
    -- memo. `ink` is the plate's colour, then the star's; `profile` the rule in force,
    -- read once.
    windows = {}, counts = {}, slotKeys = {}, keyItems = {}, verdicts = {}, listable = {},
    ink = {}, profile = nil,
}

local function emptied(list)
    for key in pairs(list) do list[key] = nil end
    return list
end

-- On screen: IsVisible where the frame has it, since a window a bag addon holds under a
-- hidden parent answers IsShown and is on nobody's screen.
local function shown(frame)
    if type(frame) ~= "table" then return false end
    local read = frame.IsVisible
    if not callable(read) then read = frame.IsShown end
    if not callable(read) then return false end
    local ok, answer = pcall(read, frame)
    return ok and answer and true or false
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
        if shown(frame) and callable(frame.EnumerateValidItems)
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
        pcall(mark[1].Hide, mark[1])
        pcall(mark[2].Hide, mark[2])
    end
end

function marks.clear()
    for button in pairs(marks.lit) do hideMark(button) end
end

-- One of the mark's two textures on `button`, hidden, at `sublevel` of the overlay: over
-- the icon and its border, under the search's dimming (sublevel 4) and the item-context
-- overlay (5), so a stack a bag search filters out dims its mark with it. Nil where the
-- client cannot make it whole.
local function markTexture(button, sublevel, paint)
    local ok, made = pcall(button.CreateTexture, button, nil, "OVERLAY", nil, sublevel)
    if not ok or type(made) ~= "table" then return nil end
    for _, method in ipairs({ paint, "SetSize", "SetPoint", "Show", "Hide" }) do
        if not callable(made[method]) then return nil end
    end
    pcall(made.Hide, made)
    return made
end

-- The button's mark, `{ plate, star }`, made on first need; nil where the client cannot
-- make one.
function marks.texture(button)
    local mark = marks.textures[button]
    if mark ~= nil then return mark or nil end
    marks.textures[button] = false
    if not callable(button.CreateTexture) then return nil end
    local plate = markTexture(button, 2, "SetColorTexture")
    local star = plate and markTexture(button, 3, "SetAtlas")
    if not star or not callable(star.SetVertexColor)
        or not pcall(star.SetAtlas, star, marks.ATLAS) then
        return nil
    end
    pcall(plate.SetSize, plate, marks.PLATE_WIDTH, marks.PLATE_HEIGHT)
    pcall(plate.SetPoint, plate, "TOPRIGHT", button, "TOPRIGHT", -marks.INSET, -marks.INSET)
    pcall(star.SetSize, star, marks.STAR_WIDTH, marks.STAR_HEIGHT)
    pcall(star.SetPoint, star, "CENTER", plate, "CENTER", 0, 0)
    -- Grey first, so the tint is the palette's ink and not the star's own gold under it.
    if callable(star.SetDesaturated) then pcall(star.SetDesaturated, star, true) end
    mark = { plate, star }
    marks.textures[button] = mark
    return mark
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

function marks.paintButton(button, ink)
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
    if key == nil or not marks.verdict(key) then return end
    local mark = marks.texture(button)
    if not mark then return end
    -- Painted at every lighting: the palette can change under a mark.
    pcall(mark[1].SetColorTexture, mark[1], ink[1], ink[2], ink[3], 1)
    pcall(mark[2].SetVertexColor, mark[2], ink[4], ink[5], ink[6])
    pcall(mark[1].Show, mark[1])
    pcall(mark[2].Show, mark[2])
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
            emptied(marks.keyItems))
        -- The plate's accent, then the ink the palette pairs with it.
        local ink = marks.ink
        ink[1], ink[2], ink[3] = BBB.PaletteRGB("token", "accent", 0.91, 0.69, 0.29)
        ink[4], ink[5], ink[6] = BBB.PaletteRGB("token", "accent.text", 0.1, 0.08, 0.04)
        for _, frame in ipairs(marks.windows) do
            local ok, iterator, state, index = pcall(frame.EnumerateValidItems, frame)
            if ok and callable(iterator) then
                for _ = 1, marks.MAX_BUTTONS do
                    local read, nextIndex, button = pcall(iterator, state, index)
                    if not read or nextIndex == nil then break end
                    index = nextIndex
                    marks.paintButton(button, ink)
                end
            end
        end
        emptied(marks.windows)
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
end

--- Repaint the marks on the next frame, however many callers ask before it. A trigger,
--- like BBB:RefreshBagValue: every path runs the rule again, so it cannot light a mark the
--- gates refused. With nothing lit and nothing to light it arms nothing.
function BBB:RequestBagMarks()
    if marks.pending then return end
    if next(marks.lit) == nil and not (marks.wanted() and marks.findWindows() > 0) then
        return
    end
    marks.pending = BBB.ClientAfter(0, marks.run) and true or false
    if not marks.pending then marks.run() end
end
