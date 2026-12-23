-- BoundGear.lua — which carried soulbound gear the list to sell may offer at vendor price: a
-- common or uncommon weapon or armor piece under the item level worn in every slot it could
-- go in. Never offered: a trinket; a piece with a use, an Equip: line or an item set; one
-- carrying an enchant or a gem; one in one of the game's equipment sets; cosmetic armor, the
-- clothes of the game's events (item level 1), a profession tool or fishing pole, a quest item, or
-- a piece the player keeps off the bag space list. Retail and WoW Forever only: `_Mainline.toc`
-- alone lists this file.
--
-- It reads no price and moves nothing. Every doubt leaves the piece off: a read that raises
-- or answers a secret, a read the client should have and does not, and an item the client
-- has not loaded. Two reads have a fallback: the item info's level stands in for the
-- detailed level read the client lacks, and a client with no quest read has no quest items.

local _, BBB = ...

local G = {}
BBB.BoundGear = G

local WEAPON, ARMOR = 2, 4
local FISHING_POLE, COSMETIC = 20, 5
local BIND_QUEST = 4
local TRINKET, TWO_HAND = "INVTYPE_TRINKET", "INVTYPE_2HWEAPON"
local TITANS_GRIP, RANGED_SLOT = 46917, 18
-- The item level of the dresses, suits, crowns and masks of the game's events, which nothing else in
-- the data tells from outgrown gear; no leveling piece that binds to its owner has it.
local EVENT_LEVEL = 1

-- The worn slots each equip location goes in. A location not here, and no ranged one, has
-- none: a shirt, a tabard, a bag, a quiver, ammunition, the profession slots. A two-hander
-- is measured against the off hand too wherever that hand holds something or could hold a
-- second two-hander (slotsOf).
G.SLOTS = {
    INVTYPE_HEAD = { 1 }, INVTYPE_NECK = { 2 }, INVTYPE_SHOULDER = { 3 },
    INVTYPE_CHEST = { 5 }, INVTYPE_ROBE = { 5 }, INVTYPE_WAIST = { 6 }, INVTYPE_LEGS = { 7 },
    INVTYPE_FEET = { 8 }, INVTYPE_WRIST = { 9 }, INVTYPE_HAND = { 10 },
    INVTYPE_FINGER = { 11, 12 }, INVTYPE_TRINKET = { 13, 14 }, INVTYPE_CLOAK = { 15 },
    INVTYPE_WEAPON = { 16, 17 }, INVTYPE_2HWEAPON = { 16, 17 }, INVTYPE_WEAPONMAINHAND = { 16 },
    INVTYPE_WEAPONOFFHAND = { 17 }, INVTYPE_SHIELD = { 17 }, INVTYPE_HOLDABLE = { 17 },
}
-- Where the paper doll has no ranged slot a ranged weapon goes in the main hand and a relic
-- nowhere.
G.RANGED = { INVTYPE_RANGED = true, INVTYPE_THROWN = true, INVTYPE_RANGEDRIGHT = true,
    INVTYPE_RELIC = true }
local MAIN_HAND = { 16 }

-- ── The rule ────────────────────────────────────────────────────────────────

-- The lines that must each read false, in the order they are asked, and the word each
-- answers when it does not. The kept list is asked last of all (G.judge), so `kept` says
-- it is the one line that holds the piece off.
local KEEPSAKE = { { "tool", "tool" }, { "trinket", "trinket" }, { "use", "use" },
    { "equip", "equip" }, { "enchanted", "enchant" }, { "inSet", "equipment_set" },
    { "quest", "quest" }, { "itemSet", "item_set" }, { "noValue", "no_value" } }

--- Whether `piece` may be offered, measured against `wornLevel(slot)`: the item level
--- worn there, 0 for an empty slot, false where it cannot be read. `piece` holds `bound`,
--- `quality`, `classId`, `subclassId`, `slots` (worn slot ids), `level`, and `tool`,
--- `trinket`, `use`, `equip`, `enchanted`, `itemSet`, `inSet`, `quest`, `kept`,
--- `noValue`, each of which must be false. Answers true, or false and the first line that
--- does not hold, the kept list asked last; nil anywhere is a no.
function G.judge(piece, wornLevel)
    if type(piece) ~= "table" then return false, "unread" end
    if piece.bound ~= true then return false, "bound" end
    local quality = piece.quality
    if quality ~= 1 and quality ~= 2 then return false, "quality" end
    local class, subclass = piece.classId, piece.subclassId
    if (class ~= WEAPON and class ~= ARMOR) or type(subclass) ~= "number" then
        return false, "class"
    end
    if class == ARMOR and subclass == COSMETIC then return false, "cosmetic" end
    if class == WEAPON and subclass == FISHING_POLE then return false, "tool" end
    for i = 1, #KEEPSAKE do
        if piece[KEEPSAKE[i][1]] ~= false then return false, KEEPSAKE[i][2] end
    end
    local slots, level = piece.slots, piece.level
    if type(slots) ~= "table" or #slots == 0 then return false, "slot" end
    if type(level) ~= "number" or level <= EVENT_LEVEL then return false, "level" end
    if type(wornLevel) ~= "function" then return false, "worn" end
    for i = 1, #slots do
        local worn = wornLevel(slots[i])
        if type(worn) ~= "number" or worn <= 0 then return false, "worn" end
        if level >= worn then return false, "level" end
    end
    if piece.kept ~= false then return false, "kept" end
    return true
end

-- ── The client reads ────────────────────────────────────────────────────────

local function callable(value) return type(value) == "function" end

local function plain(value) return BBB.PlainValue(value) end

-- A client answer as a number, or nil for nothing, a secret or anything else.
local function number(raw)
    local value = plain(raw)
    if type(value) ~= "number" or value ~= value then return nil end
    return value
end

-- A client answer as a boolean: `none` for nothing, nil for a secret or anything else.
local function flag(raw, none)
    if rawequal(raw, nil) then return none end
    local value = plain(raw)
    if value == true or value == false then return value end
    return nil
end

local function fn(namespace, member, global)
    local ns = namespace and rawget(_G, namespace)
    if type(ns) == "table" then
        local found = rawget(ns, member)
        if callable(found) then return found end
    end
    local found = global and rawget(_G, global)
    if callable(found) then return found end
    return nil
end

-- What one id is: class, subclass and equip location, its bind type and whether it is part
-- of an item set (nil where the client has not loaded it) and whether it has a use.
local function itemFacts(id, memo)
    local facts = memo.items[id]
    if facts ~= nil then return facts end
    facts = {}
    local instant = fn("C_Item", "GetItemInfoInstant", "GetItemInfoInstant")
    if instant then
        local ok, _, _, _, equipLoc, _, classId, subclassId = pcall(instant, id)
        if ok then
            facts.classId, facts.subclassId = number(classId), number(subclassId)
            local loc = plain(equipLoc)
            if type(loc) == "string" then facts.equipLoc = loc end
        end
    end
    local info = fn("C_Item", "GetItemInfo", "GetItemInfo")
    if info then
        local ok, name, _, _, _, _, _, _, _, _, _, _, _, _, bind, _, setId = pcall(info, id)
        if ok and type(plain(name)) == "string" then
            facts.bind = number(bind)
            if rawequal(setId, nil) then
                facts.itemSet = false
            else
                local set = number(setId)
                if set ~= nil then facts.itemSet = set > 0 end
            end
        end
    end
    local spell = fn("C_Item", "GetItemSpell", "GetItemSpell")
    if spell then
        local ok, name, spellId = pcall(spell, id)
        if ok then facts.use = not (rawequal(name, nil) and rawequal(spellId, nil)) end
    end
    memo.items[id] = facts
    return facts
end

-- The item level of a link, or nil. A detailed read that raises or answers a secret is not
-- passed over for the item info's level.
local function levelOf(link, memo)
    local held = memo.levels[link]
    if held ~= nil then return held or nil end
    local level, fallback = nil, true
    local detailed = fn("C_Item", "GetDetailedItemLevelInfo", "GetDetailedItemLevelInfo")
    if detailed then
        local ok, raw = pcall(detailed, link)
        if ok and (rawequal(raw, nil) or plain(raw) ~= nil) then
            level = number(raw)
        else
            fallback = false
        end
    end
    if level == nil and fallback then
        local info = fn("C_Item", "GetItemInfo", "GetItemInfo")
        if info then
            local ok, _, _, _, raw = pcall(info, link)
            if ok then level = number(raw) end
        end
    end
    if level ~= nil and level <= 0 then level = nil end
    memo.levels[link] = level or false
    return level
end

-- Whether the link names an enchant or a gem (its item string's fields 2 to 6, where 0 and
-- empty are none), or nil where it does not parse.
local function enchanted(link)
    if type(link) ~= "string" then return nil end
    local body = link:match("|Hitem:([^|]*)|h")
    if body == nil then return nil end
    local fields = {}
    for field in (body .. ":"):gmatch("([^:]*):") do fields[#fields + 1] = field end
    if tonumber(fields[1]) == nil then return nil end
    for i = 2, 6 do
        local field = fields[i] or ""
        if field ~= "" then
            local value = tonumber(field)
            if value == nil then return nil end
            if value ~= 0 then return true end
        end
    end
    return false
end

-- The level worn in `slot`: 0 empty, false where the client cannot say.
local function wornLevel(slot, memo)
    local held = memo.worn[slot]
    if held ~= nil then return held end
    local level = false
    local read = rawget(_G, "GetInventoryItemLink")
    if callable(read) then
        local ok, raw = pcall(read, "player", slot)
        if ok then
            if rawequal(raw, nil) then
                level = 0
            else
                local link = plain(raw)
                if type(link) == "string" then level = levelOf(link, memo) or false end
            end
        end
    end
    memo.worn[slot] = level
    return level
end

-- Whether the doll has a ranged slot: { id } where it has one, false where it has none (a
-- ranged weapon then goes in the main hand), "unknown" where nothing says. The paper doll's
-- own answer first; then the slot's name; then a piece worn in slot 18. With nothing in slot
-- 18 and nothing else to ask, Retail's main hand measures; anywhere else it stays unknown.
local function rangedRead()
    local doll = rawget(_G, "C_PaperDollInfo")
    local shown = type(doll) == "table" and rawget(doll, "IsRangedSlotShown") or nil
    local answered = nil
    if callable(shown) then
        local ok, raw = pcall(shown)
        if not ok then return "unknown" end
        answered = flag(raw, nil)
        if answered == false then return false end
        if answered == nil then return "unknown" end
    end
    local name = rawget(_G, "GetInventorySlotInfo")
    if callable(name) then
        local ok, raw = pcall(name, "RANGEDSLOT")
        local slot = ok and number(raw) or nil
        if slot ~= nil and slot > 0 then return { slot } end
    end
    if answered == true then return { RANGED_SLOT } end
    local link = rawget(_G, "GetInventoryItemLink")
    if not callable(link) then return "unknown" end
    local ok, raw = pcall(link, "player", RANGED_SLOT)
    if not ok then return "unknown" end
    if not rawequal(raw, nil) then
        return type(plain(raw)) == "string" and { RANGED_SLOT } or "unknown"
    end
    local ok2, version = false, nil
    if callable(BBB.GetGameVersion) then ok2, version = pcall(BBB.GetGameVersion, BBB) end
    if ok2 and version == "retail" then return false end
    return "unknown"
end

-- Whether the character can hold a two-hander in the off hand: nil where the read raises
-- or answers a secret.
local function titansGrip()
    local known = rawget(_G, "IsPlayerSpell")
    if not callable(known) then return false end
    local ok, raw = pcall(known, TITANS_GRIP)
    if not ok then return nil end
    return flag(raw, false)
end

local function slotsOf(equipLoc, memo)
    if equipLoc == TWO_HAND then
        if memo.twoHand == nil then
            local grip = titansGrip()
            memo.twoHand = (grip == false and wornLevel(17, memo) == 0) and MAIN_HAND
                or G.SLOTS[TWO_HAND]
        end
        return memo.twoHand
    end
    local slots = G.SLOTS[equipLoc]
    if slots ~= nil or not G.RANGED[equipLoc] then return slots end
    if memo.ranged == nil then memo.ranged = rangedRead() end
    local ranged = memo.ranged
    if type(ranged) == "table" then return ranged end
    if ranged ~= false or equipLoc == "INVTYPE_RELIC" then return nil end
    return MAIN_HAND
end

-- Whether the stack is in one of the game's equipment sets: the slot's own read where the
-- client has it, else the set manager's lists; false on a client with neither.
local function inSet(bag, slot, id)
    local read = fn("C_Container", "GetContainerItemEquipmentSetInfo",
        "GetContainerItemEquipmentSetInfo")
    if read ~= nil then
        local ok, raw = pcall(read, bag, slot)
        if not ok then return nil end
        return flag(raw, false)
    end
    local manager = rawget(_G, "C_EquipmentSet")
    if rawequal(manager, nil) then return false end
    if type(manager) ~= "table" then return nil end
    local ids, items = rawget(manager, "GetEquipmentSetIDs"), rawget(manager, "GetItemIDs")
    if not callable(ids) or not callable(items) then return nil end
    local ok, list = pcall(ids)
    list = ok and plain(list) or nil
    if type(list) ~= "table" then return nil end
    for i = 1, #list do
        local set = number(list[i])
        if set == nil then return nil end
        local answered, held = pcall(items, set)
        held = answered and plain(held) or nil
        if type(held) ~= "table" then return nil end
        for _, raw in pairs(held) do
            local item = number(raw)
            if item == nil then return nil end
            if item == id then return true end
        end
    end
    return false
end

-- Whether the slot calls the stack a quest item or a quest's start: false where the client
-- has no such read.
local function questFlag(bag, slot)
    local read = fn("C_Container", "GetContainerItemQuestInfo", "GetContainerItemQuestInfo")
    if read == nil then return false end
    local ok, first, second = pcall(read, bag, slot)
    if not ok then return nil end
    local isQuest, questId = first, second
    local struct = plain(first)
    if type(struct) == "table" then isQuest, questId = struct.isQuestItem, struct.questID end
    local quest = flag(isQuest, false)
    if quest ~= false then return quest end
    if rawequal(questId, nil) then return false end
    local id = number(questId)
    if id == nil then return nil end
    return id > 0
end

-- Shared with the list to sell and the tooltip's word (VendorHistory.lua): true, false, or nil for
-- a read that raises or answers a secret, and for a link that does not parse.
G.inSet, G.questFlag, G.enchanted = inSet, questFlag, enchanted

-- Whether the slot's own tooltip data holds a line that opens on the client's Equip: text,
-- and whether one opens on its Use: text, which a spell read that answers nothing cannot
-- rule out: nil where the read is absent, raises, answers a secret or the item has not loaded.
local function equipLine(bag, slot)
    local tips = rawget(_G, "C_TooltipInfo")
    local read = type(tips) == "table" and rawget(tips, "GetBagItem") or nil
    local trigger = plain(rawget(_G, "ITEM_SPELL_TRIGGER_ONEQUIP"))
    if not callable(read) or type(trigger) ~= "string" or trigger == "" then return nil end
    local onUse = plain(rawget(_G, "ITEM_SPELL_TRIGGER_ONUSE"))
    if type(onUse) ~= "string" or onUse == "" then onUse = nil end
    local ok, raw = pcall(read, bag, slot)
    local data = ok and plain(raw) or nil
    local lines = type(data) == "table" and plain(data.lines) or nil
    if type(lines) ~= "table" or #lines == 0 then return nil end
    local loading = plain(rawget(_G, "RETRIEVING_ITEM_INFO"))
    local found, used = false, false
    for i = 1, #lines do
        local line = plain(lines[i])
        if type(line) ~= "table" then return nil end
        local text = line.leftText
        if not rawequal(text, nil) then
            text = plain(text)
            if type(text) ~= "string" then return nil end
            if text:sub(1, #trigger) == trigger then found = true end
            if onUse and text:sub(1, #onUse) == onUse then used = true end
        end
        if i == 1 and (type(text) ~= "string" or text == "" or text == loading) then return nil end
    end
    return found, used
end

-- The kept list as a set, or nil where it cannot be read.
local function keptSet(memo)
    if memo.kept == nil then
        local set = {}
        local read = BBB.BagSpaceKept
        if callable(read) then
            local ok, list, unreadable = pcall(read, BBB)
            if ok and type(list) == "table" and unreadable ~= true then
                for i = 1, #list do
                    local id = tonumber(list[i])
                    if id then set[id] = true end
                end
            else
                set = false
            end
        end
        memo.kept = set
    end
    return memo.kept or nil
end

local MEMO_TABLES = { "worn", "items", "levels" }

local function memoOf(memo)
    if type(memo) ~= "table" then memo = {} end
    for _, key in ipairs(MEMO_TABLES) do
        if type(memo[key]) ~= "table" then memo[key] = {} end
    end
    if not callable(memo.wornLevel) then
        memo.wornLevel = function(slot) return wornLevel(slot, memo) end
    end
    return memo
end

--- One paint's memo: what each worn slot, item and link read as. A new paint takes a new one.
function G.newMemo()
    return memoOf({})
end

--- The piece the rule judges for a carried slot record (VendorHistory.lua's, or
--- Containers.readSlot's), read from the client, and the worn read to judge it with.
function G.piece(slot, memo)
    memo = memoOf(memo)
    local piece = {}
    if type(slot) ~= "table" then return piece, memo.wornLevel end
    piece.bound = flag(slot.bound, false)
    piece.quality = number(slot.quality)
    piece.noValue = flag(slot.noValue, false)
    local id = number(slot.id) or number(slot.itemId)
    if id == nil then return piece, memo.wornLevel end
    local facts = itemFacts(id, memo)
    piece.classId, piece.subclassId = facts.classId, facts.subclassId
    if facts.equipLoc ~= nil then
        piece.trinket = facts.equipLoc == TRINKET
        piece.slots = slotsOf(facts.equipLoc, memo)
    end
    piece.use, piece.itemSet = facts.use, facts.itemSet
    local tools = BBB.BAG_SPACE_TOOL_IDS
    piece.tool = type(tools) == "table" and tools[id] == true
    local kept = keptSet(memo)
    if kept then piece.kept = kept[id] == true end
    local link = plain(slot.link)
    if type(link) == "string" then
        piece.level = levelOf(link, memo)
        piece.enchanted = enchanted(link)
    end
    local bag, at = number(slot.bag), number(slot.slot)
    if bag ~= nil and at ~= nil then
        piece.inSet = inSet(bag, at, id)
        local useLine
        piece.equip, useLine = equipLine(bag, at)
        if useLine then piece.use = true end
        local quest = questFlag(bag, at)
        local bind = facts.bind
        if quest == true or bind == BIND_QUEST then
            piece.quest = true
        elseif quest == false and bind ~= nil then
            piece.quest = false
        end
    end
    return piece, memo.wornLevel
end

--- Whether the carried stack `slot` (VendorHistory.lua's slot record, or
--- Containers.readSlot's: `id` or `itemId`, `link`, `quality`, `bound`, `noValue`,
--- `bag`, `slot`) may be offered at vendor price as outgrown bound gear. `memo` is one
--- paint's (`BBB.BoundGear.newMemo()`, or any table, filled as it is read; nil reads afresh).
--- Answers true, or false and the first line that kept it off.
function BBB:BoundGearOffer(slot, memo)
    if type(slot) ~= "table" then return false, "unread" end
    if flag(slot.bound, false) ~= true then return false, "bound" end
    local quality = number(slot.quality)
    if quality ~= 1 and quality ~= 2 then return false, "quality" end
    return G.judge(G.piece(slot, memo))
end
