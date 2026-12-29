-- The one place that says which containers belong to the player, parses an item link and reads a
-- bag slot. Any addon can overwrite the globals read here, so everything is checked by type and
-- bounded before use.

local _, BBB = ...

local Containers = {}
BBB.Containers = Containers

-- Bounds what the client may claim: another addon can set these globals, and a loop to 1e9 would
-- freeze the game. Every bound is well above any real client's.
local MAX_BAG_SLOTS = 20
-- No bag of any client holds as many.
local MAX_CONTAINER_SLOTS = 4000
-- The highest id in use is 23, the ninth account bank tab of Retail and WoW Forever. -1 is the main
-- bank on Classic but the keyring on those two, which the callers' own lists leave out.
local MIN_CONTAINER_INDEX = -1
local MAX_CONTAINER_INDEX = 32

-- A usable container id, or nil.
local function containerIndex(v)
    local n = tonumber(v)
    if not n or n ~= n or n ~= math.floor(n) then return nil end
    if n < MIN_CONTAINER_INDEX or n > MAX_CONTAINER_INDEX then return nil end
    return n
end

-- A slot count safe to loop to, or nil.
local function bagSlotCount(v)
    local n = tonumber(v)
    if not n or n ~= n or n < 0 or n > MAX_BAG_SLOTS then return nil end
    return math.floor(n)
end

-- Retail and WoW Forever also publish the bag counts here. Never asked on Classic, whose client may
-- publish members it does not have.
local function inventoryCount(name)
    local constants = _G.Constants
    local inventory = type(constants) == "table" and constants.InventoryConstants or nil
    local n = type(inventory) == "table" and tonumber(inventory[name]) or nil
    if n == nil or BBB.IS_RETAIL == true then return n end
    if type(BBB.GetGameVersion) ~= "function" then return nil end
    local ok, version = pcall(BBB.GetGameVersion, BBB)
    return (ok and version == "forever") and n or nil
end

-- The bank walk needs this too: with a reagent bag the bank bags start one later.
local function hasReagentBag()
    local n = tonumber(_G.NUM_REAGENTBAG_SLOTS)
    if _G.NUM_REAGENTBAG_SLOTS == nil then n = inventoryCount("NumReagentBagSlots") end
    return (n and n == n and n > 0) and true or false
end

-- The published id, else the slot after the last equipped bag; nil without a reagent bag.
local function reagentBagIndex()
    if not hasReagentBag() then return nil end
    local enum = _G.Enum
    local bagIndex = type(enum) == "table" and enum.BagIndex or nil
    local published = type(bagIndex) == "table" and containerIndex(bagIndex.ReagentBag) or nil
    return published or ((bagSlotCount(_G.NUM_BAG_SLOTS) or 4) + 1)
end

-- Never a fixed range from 0 to 5: container 5 is the reagent bag on Retail and WoW Forever but the
-- first bank bag on Classic.
local function carriedBags()
    local bags = { 0 }
    local count = bagSlotCount(_G.NUM_BAG_SLOTS)
        or (_G.NUM_BAG_SLOTS == nil and bagSlotCount(inventoryCount("NumBagSlots"))) or 4
    for i = 1, count do bags[#bags + 1] = i end
    local reagent = reagentBagIndex()
    -- An id already in the equipped range is no second container.
    if reagent ~= nil and reagent > count then bags[#bags + 1] = reagent end
    return bags
end

-- The last of the consecutive CharacterBankTab_N the client publishes, or nil where there is only
-- the first.
local function contiguousTabLast(bagIndex, first)
    local n = 1
    while n <= MAX_CONTAINER_INDEX - MIN_CONTAINER_INDEX do
        if containerIndex(bagIndex["CharacterBankTab_" .. (n + 1)]) ~= first + n then break end
        n = n + 1
    end
    if n < 2 then return nil end
    return containerIndex(first + n - 1)
end

-- A bank of tabs (Retail, WoW Forever) means the character's own tabs, never the Warband ones.
-- Otherwise the main bank and the purchased bank bags.
local function bankWalk()
    local banks = {}
    -- Check the type: indexing any other truthy value raises.
    local enum = _G.Enum
    local bagIndex = type(enum) == "table" and enum.BagIndex or nil
    -- Clients of other editions can export tab ids they do not use, so off Retail a tab bank also
    -- needs the old main bank to be absent.
    local tabBank = type(bagIndex) == "table" and bagIndex.CharacterBankTab_1 ~= nil
        and (BBB.IS_RETAIL or (_G.BANK_CONTAINER == nil and bagIndex.Bank == nil))
    if tabBank then
        -- An unknown layout reads no bank rather than the wrong containers.
        local first = containerIndex(bagIndex.CharacterBankTab_1)
        if not first then return banks end
        -- How many tabs there are is the client's to say. Despite its name, `NumCharacterBankSlots`
        -- counts tabs.
        local constants = _G.Constants
        local inventoryConstants =
            type(constants) == "table" and constants.InventoryConstants or nil
        local count = type(inventoryConstants) == "table"
            and tonumber(inventoryConstants.NumCharacterBankSlots) or nil
        -- Every way to find the last tab is bounded, the default included.
        local last = (count and count > 0 and containerIndex(first + count - 1))
            or contiguousTabLast(bagIndex, first)
            or containerIndex(bagIndex.CharacterBankTab_6)
            or containerIndex(first + 5)
        if not last then return banks end
        local warband = containerIndex(bagIndex.AccountBankTab_1)
        if warband and warband > first and last >= warband then last = warband - 1 end
        for i = first, last do banks[#banks + 1] = i end
        return banks
    end
    -- Without both constants the layout is unknown. Guessing would read the keyring and the Warband
    -- tabs; with no bank read, the last snapshot is kept.
    local bankContainer = containerIndex(_G.BANK_CONTAINER)
    local numBankBags = bagSlotCount(_G.NUM_BANKBAGSLOTS)
    if not bankContainer or not numBankBags then return banks end
    banks[#banks + 1] = bankContainer
    local numBagSlots = bagSlotCount(_G.NUM_BAG_SLOTS) or 4
    local reagentOffset = hasReagentBag() and 1 or 0
    -- Each number is within its bound, but their sum may not be.
    local start = containerIndex(numBagSlots + reagentOffset + 1)
    local last = start and containerIndex(start + numBankBags - 1)
    if not start or not last then return banks end
    for i = start, last do banks[#banks + 1] = i end
    return banks
end

-- Contained, because a raise would stop inventory capture for the session. An empty list means an
-- unknown layout.
local function bankContainersToScan()
    local ok, banks = pcall(bankWalk)
    if not ok or type(banks) ~= "table" then return {} end
    -- A bank that names a carried container is an unknown layout as well.
    for _, carried in ipairs(carriedBags()) do
        for _, bank in ipairs(banks) do
            if bank == carried then return {} end
        end
    end
    return banks
end

-- ── The item link parser ────────────────────────────────────────────────────
--
-- The limits of the website's item key, `^i:[1-9][0-9]{0,6}(:[1-9][0-9]{0,4})?$`.
local MAX_ITEM_ID = 9999999
local MAX_ITEM_VARIANT = 99999

-- Fields of an `item:` link. 7 is the Classic suffix: a positive random property, or a negative
-- random suffix, which the item key cannot carry. 13 counts the bonus ids that follow it. The
-- parser goes by the link, never by the client.
local ITEM_ID_FIELD, SUFFIX_FIELD, BONUS_COUNT_FIELD, FIRST_BONUS_FIELD = 1, 7, 13, 14

-- The fields up to `last`; nil for one the link does not reach.
local function itemLinkFields(payload, last)
    local id, suffix, bonusCount, firstBonus
    local pos, index = 1, 0
    while index < last do
        index = index + 1
        local sep = string.find(payload, ":", pos, true)
        if index == ITEM_ID_FIELD or index == SUFFIX_FIELD or index >= BONUS_COUNT_FIELD then
            local field = sep and payload:sub(pos, sep - 1) or payload:sub(pos)
            if index == ITEM_ID_FIELD then
                id = field
            elseif index == SUFFIX_FIELD then
                suffix = field
            elseif index == BONUS_COUNT_FIELD then
                bonusCount = field
            else
                firstBonus = field
            end
        end
        if not sep then break end
        pos = sep + 1
    end
    return id, suffix, bonusCount, firstBonus
end

-- Nil for an absent or empty field (the client writes a zero as empty), false for an unreadable
-- one. The two must stay apart, or an unreadable variant would pass as the base item.
local function linkNumber(field)
    if field == nil or field == "" then return nil end
    -- `tonumber` also reads "1e3" and "0x10", which no client writes.
    if not field:match("^%-?%d+$") then return false end
    return tonumber(field)
end

-- Answers the item id, the variant and whether `i:<id>[:<variant>]` names the item exactly. That is
-- false for a negative or oversized suffix, for any bonus ids and for anything unreadable. Whatever
-- moves, sells or destroys a stack must refuse a false.
local function ParseItemLink(link)
    if type(link) ~= "string" then return nil, nil, false end
    -- Stops at the link's own delimiters: stopping at the first non-digit would make a broken
    -- payload look clean.
    local payload = link:match("item:([^|%[%]]*)")
    if not payload then return nil, nil, false end

    local idField, suffixField, bonusField = itemLinkFields(payload, BONUS_COUNT_FIELD)
    local id = linkNumber(idField)
    if not id or id < 1 or id > MAX_ITEM_ID then return nil, nil, false end

    -- The item key cannot express bonus ids, whatever the suffix says.
    local bonusCount = linkNumber(bonusField)
    if bonusCount == false or (bonusCount and bonusCount ~= 0) then return id, nil, false end

    local suffix = linkNumber(suffixField)
    if suffix == false then return id, nil, false end
    if not suffix or suffix == 0 then return id, nil, true end
    if suffix < 1 or suffix > MAX_ITEM_VARIANT then return id, nil, false end
    return id, suffix, true
end

local function onWowForever()
    local getVersion = BBB.GetGameVersion
    if type(getVersion) ~= "function" then return false end
    local ok, version = pcall(getVersion, BBB)
    return ok and version == "forever"
end

-- The variant and item id a WoW Forever price is kept under, or nil. A suffix such as "of the Bear"
-- is one bonus id there. The game also puts a bonus id on the links of plain trade goods, so the
-- item must be in the shipped suffix table where that is loaded. A bonus id is no key to move
-- stacks by, hence apart from `ParseItemLink`.
local function PriceVariantOf(link)
    if type(link) ~= "string" or not onWowForever() then return nil end
    local payload = link:match("item:([^|%[%]]*)")
    if not payload then return nil end
    local idField, suffixField, bonusField, bonusIdField =
        itemLinkFields(payload, FIRST_BONUS_FIELD)
    local id = linkNumber(idField)
    if not id or id < 1 or id > MAX_ITEM_ID then return nil end
    local bonusCount = linkNumber(bonusField)
    local variant
    if bonusCount == nil or bonusCount == 0 then
        variant = linkNumber(suffixField)
    elseif bonusCount == 1 then
        variant = linkNumber(bonusIdField)
    end
    if not variant or variant < 1 or variant > MAX_ITEM_VARIANT then return nil end
    local rolls = BBB.ItemRollsSuffixes
    if type(rolls) == "function" then
        local ok, listed = pcall(rolls, BBB, id)
        if ok and listed == false then return nil end
    end
    return variant, id
end

-- The item id and the one bonus id a link names, 0 for none. Otherwise nil, nil and why: "many"
-- bonus ids, a "suffix" in field 7, or "unreadable". Works on every client and for every item.
local function LinkVersionOf(link)
    if type(link) ~= "string" then return nil, nil, "unreadable" end
    local payload = link:match("item:([^|%[%]]*)")
    if not payload then return nil, nil, "unreadable" end
    local idField, suffixField, bonusField, bonusIdField =
        itemLinkFields(payload, FIRST_BONUS_FIELD)
    local id = linkNumber(idField)
    if not id or id < 1 or id > MAX_ITEM_ID then return nil, nil, "unreadable" end
    local bonusCount = linkNumber(bonusField)
    if bonusCount == false or (bonusCount and bonusCount < 0) then return nil, nil, "unreadable" end
    if bonusCount and bonusCount >= 2 then return nil, nil, "many" end
    local suffix = linkNumber(suffixField)
    if suffix == false then return nil, nil, "unreadable" end
    if suffix and suffix ~= 0 then return nil, nil, "suffix" end
    if not bonusCount or bonusCount == 0 then return id, 0 end
    local bonus = linkNumber(bonusIdField)
    if not bonus or bonus < 1 or bonus > MAX_ITEM_VARIANT then return nil, nil, "unreadable" end
    return id, bonus
end

-- Everything a link says about its version, as one text, only for comparing links from the same
-- client. It is never a key of the website's. `version` is nil for a plain item.
local MAX_BONUS_IDS = 64

local function LinkVersionText(link)
    if type(link) ~= "string" then return nil, nil, false end
    local payload = link:match("item:([^|%[%]]*)")
    if not payload then return nil, nil, false end
    local fields = {}
    for field in (payload .. ":"):gmatch("([^:]*):") do fields[#fields + 1] = field end
    local id = linkNumber(fields[ITEM_ID_FIELD])
    if not id or id < 1 or id > MAX_ITEM_ID then return nil, nil, false end
    local suffix = linkNumber(fields[SUFFIX_FIELD])
    local count = linkNumber(fields[BONUS_COUNT_FIELD])
    if suffix == nil then suffix = 0 end
    if count == nil then count = 0 end
    if not suffix or not count or count < 0 or count > MAX_BONUS_IDS then return id, nil, false end
    local bonus = {}
    for i = 1, count do
        bonus[i] = linkNumber(fields[BONUS_COUNT_FIELD + i])
        if not bonus[i] then return id, nil, false end
    end
    if suffix == 0 and count == 0 then return id, nil, true end
    table.sort(bonus)
    return id, suffix .. "." .. table.concat(bonus, "."), true
end

-- ── The raw slot read ───────────────────────────────────────────────────────
--
-- `C_Container`, or the older global functions. Not contained: each caller guards itself.
function Containers.numSlots(bag)
    local C = _G.C_Container
    if type(C) == "table" and type(C.GetContainerNumSlots) == "function" then
        return tonumber((C.GetContainerNumSlots(bag))) or 0
    end
    local gNum = _G.GetContainerNumSlots
    return (type(gNum) == "function" and tonumber((gNum(bag)))) or 0
end

-- Nil where the client does not say, which `numSlots` cannot tell from a bag without a slot.
function Containers.sizeOf(bag)
    local C = _G.C_Container
    local fn = type(C) == "table" and C.GetContainerNumSlots or _G.GetContainerNumSlots
    local n = tonumber((BBB.PlainValue(BBB.ClientCall(fn, bag))))
    if not n or n ~= n or n < 0 or n > MAX_CONTAINER_SLOTS then return nil end
    return math.floor(n)
end

-- Nil for a link the client marks secret, which addon code cannot compare.
local function plainLink(value)
    local isSecret = rawget(_G, "issecretvalue")
    if type(isSecret) == "function" then
        local ok, flagged = pcall(isSecret, value)
        if not ok or flagged then return nil end
    end
    if type(value) ~= "string" or value == "" then return nil end
    return value
end

-- Item id, stack count, bound, no vendor value and link; nil for an empty slot. Bound and no value
-- stay as the client gave them, nil included, because callers read an unknown in opposite ways.
function Containers.slotItem(bag, slot)
    local C = _G.C_Container
    if type(C) == "table" and type(C.GetContainerItemInfo) == "function" then
        local info = C.GetContainerItemInfo(bag, slot)
        if type(info) ~= "table" then return nil end
        return info.itemID, info.stackCount, info.isBound, info.hasNoValue,
            plainLink(info.hyperlink)
    end
    local gInfo = _G.GetContainerItemInfo
    if type(gInfo) ~= "function" then return nil end
    -- icon,count,locked,quality,readable,lootable,link,isFiltered,noValue,itemID,isBound
    local _, count, _, _, _, _, link, _, noValue, itemID, isBound = gInfo(bag, slot)
    link = plainLink(link)
    if not itemID and link then
        itemID = tonumber(link:match("item:(%d+)"))
    end
    return itemID, count, isBound, noValue, link
end

-- ── The contained read ──────────────────────────────────────────────────────
--
-- The client's pair of read functions, or nil. Looked up on every call, because the namespace can
-- be replaced. A caller that moves, sells or uses a stack picks its own function by `modern`.
function Containers.readApi()
    local ns = _G.C_Container
    if type(ns) == "table" and type(ns.GetContainerNumSlots) == "function"
        and type(ns.GetContainerItemInfo) == "function" then
        return { slots = ns.GetContainerNumSlots, info = ns.GetContainerItemInfo, modern = true }
    end
    local slots, info = _G.GetContainerNumSlots, _G.GetContainerItemInfo
    if type(slots) == "function" and type(info) == "function" then
        return { slots = slots, info = info, modern = false }
    end
    return nil
end

-- 0 for a read that raised or an answer that is no usable count. `ceiling` is the caller's own
-- bound. A secret count raises, or with `quiet` answers 0.
function Containers.slotCountOf(api, bag, ceiling, quiet)
    local ok, n = pcall(api.slots, bag)
    if not ok then return 0 end
    if quiet then n = BBB.PlainValue(n) end
    n = tonumber(n)
    if not n or n ~= n or n < 0 or n >= math.huge then return 0 end
    if ceiling ~= nil and n > ceiling then return 0 end
    return math.floor(n)
end

-- One slot as a record: nil when empty, nil and true when unreadable. `key` is nil unless the link
-- names the variant exactly. `itemId` falls back to the client's own id, for an uncached link or a
-- pet cage. `bound` and `noValue` stay as the client gave them, nil included. A secret value
-- raises; with `quiet` nothing raises, and a lock state that cannot be read counts as locked.
-- `into` is filled and answered in place of a new table.
local function infoFields(info)
    return info.stackCount, info.isLocked, info.hyperlink, info.itemID, info.quality,
        info.isBound, info.hasNoValue
end

function Containers.readSlot(api, bag, slot, into, quiet)
    local plain = BBB.PlainValue
    local count, locked, link, clientId, quality, bound, noValue
    if api.modern then
        local ok, info = pcall(api.info, bag, slot)
        if not ok then return nil, true end
        if type(info) == "nil" then return nil end
        if type(info) ~= "table" then return nil, true end
        if not quiet then
            count, locked, link, clientId, quality, bound, noValue = infoFields(info)
        elseif plain(info) == nil then
            return nil, true
        else
            ok, count, locked, link, clientId, quality, bound, noValue = pcall(infoFields, info)
            if not ok then return nil, true end
        end
    else
        -- texture, itemCount, locked, quality, readable, lootable, itemLink, isFiltered, noValue,
        -- itemID, isBound
        local ok, texture, itemCount, isLocked, q, _, _, hyperlink, _, nv, id, isBound =
            pcall(api.info, bag, slot)
        if not ok then return nil, true end
        if type(texture) == "nil" then return nil end
        count, locked, link, clientId = itemCount, isLocked, hyperlink, id
        quality, bound, noValue = q, isBound, nv
    end
    if quiet then
        local shown = plain(count)
        if shown == nil and type(count) ~= "nil" then return nil, true end
        count = shown
        shown = plain(locked)
        if shown == nil and type(locked) ~= "nil" then shown = true end
        locked = shown
        clientId, quality, bound, noValue = plain(clientId), plain(quality), plain(bound), plain(noValue)
    end
    link = plainLink(link)
    local linkId, variant, representable = ParseItemLink(link)
    local key = nil
    if linkId ~= nil and representable then
        key = variant and ("i:" .. linkId .. ":" .. variant) or ("i:" .. linkId)
    end
    local record = into or {}
    record.bag = bag
    record.slot = slot
    record.count = math.max(0, math.floor(tonumber(count) or 0))
    record.locked = locked and true or false
    record.link = link
    record.key = key
    record.readable = key ~= nil
    record.linkId = linkId
    record.variant = variant
    record.itemId = linkId or tonumber(clientId)
    record.quality = tonumber(quality)
    record.bound = bound
    record.noValue = noValue
    return record
end

-- A slot of `bags` that holds something, as { bag, slot }, or nil. `last`, an earlier answer, is
-- asked first, so that a burst of changes does not walk a whole bank each time.
function Containers.occupiedSlot(bags, last)
    local api = Containers.readApi()
    if api == nil then return nil end
    if last ~= nil and Containers.readSlot(api, last.bag, last.slot, nil, true) ~= nil then
        return last
    end
    for _, bag in ipairs(bags) do
        for slot = 1, Containers.slotCountOf(api, bag, nil, true) do
            if Containers.readSlot(api, bag, slot, nil, true) ~= nil then
                return { bag = bag, slot = slot }
            end
        end
    end
    return nil
end

-- ── The cursor ──────────────────────────────────────────────────────────────
--
-- Read before and after a pickup, always inside a pcall. A secret value raises there and counts as
-- no answer.
do
    local function callable(value) return type(value) == "function" end
    local function plain(value)
        if type(value) == "nil" then return nil end
        local read = BBB.PlainValue(value)
        if read == nil then error("secret", 0) end
        return read
    end
    local function set(fn) if plain(fn()) then return true end return false end
    local function present(fn) return plain(fn()) ~= nil end

    -- Nil when the cursor is empty, else `cursor_busy` or `cursor_unreadable`. It clears nothing:
    -- the cursor is the player's.
    function Containers.cursorVerdict()
        local reads = {
            { _G.GetCursorInfo, present }, { _G.CursorHasItem, set },
            { _G.SpellIsTargeting, set },
        }
        for _, read in ipairs(reads) do
            if not callable(read[1]) then return "cursor_unreadable" end
        end
        for _, name in ipairs({ "SpellCanTargetItem", "SpellCanTargetItemID", "InRepairMode" }) do
            local fn = rawget(_G, name)
            if fn ~= nil then
                if not callable(fn) then return "cursor_unreadable" end
                reads[#reads + 1] = { fn, set }
            end
        end
        for _, read in ipairs(reads) do
            local ok, held = pcall(read[2], read[1])
            if not ok then return "cursor_unreadable" end
            if held then return "cursor_busy" end
        end
        return nil
    end

    -- Whether this client can prove what a pickup put on the cursor.
    function Containers.cursorReadable()
        local cursor, item = _G.C_Cursor, _G.C_Item
        return type(cursor) == "table" and callable(cursor.GetCursorItem)
            and type(item) == "table" and callable(item.GetItemGUID)
            and callable(item.GetStackCount)
    end

    -- Whether the cursor holds exactly the stack in `source`, `{ bag, slot, guid, count, itemId }`.
    -- Raises on an unreadable cursor, so call it in a pcall.
    function Containers.holdsExactly(source)
        local location = _G.C_Cursor.GetCursorItem()
        if type(location) ~= "table" then return false end
        local bag, slot = location:GetBagAndSlot()
        if plain(bag) ~= source.bag or plain(slot) ~= source.slot then return false end
        if plain(_G.C_Item.GetItemGUID(location)) ~= source.guid then return false end
        if plain(_G.C_Item.GetStackCount(location)) ~= source.count then return false end
        local kind, itemId = _G.GetCursorInfo()
        return plain(kind) == "item" and plain(itemId) == source.itemId
    end

    -- An unreadable cursor counts as held.
    function Containers.cursorHeld()
        local okInfo, info = pcall(present, _G.GetCursorInfo)
        local okHas, has = pcall(set, _G.CursorHasItem)
        if not okInfo or not okHas then return true end
        return info or has
    end
end

-- ── The item lock ───────────────────────────────────────────────────────────
--
-- Ask before offering or acting on a carried stack. Nothing is held where the lock is not loaded; a
-- lock that raises answers held.
function Containers.playerHeld(bag, slot)
    local lock = rawget(BBB, "ItemLock")
    if type(lock) ~= "table" or type(lock.held) ~= "function" then return false end
    local ok, held = pcall(lock.held, bag, slot)
    return not ok or held == true
end

-- For another addon's question (API.lua): the lock writes nothing while it answers. The lock ships with
-- that table, so where it is missing its file failed, nothing can be told, and the answer is held.
function Containers.playerHeldAsked(bag, slot)
    local lock = rawget(BBB, "ItemLock")
    if type(lock) ~= "table" or type(lock.heldAsked) ~= "function" then return true end
    local ok, held = pcall(lock.heldAsked, bag, slot)
    return not ok or held == true
end

-- The same answer, without building a table where the slot is surely free.
function Containers.playerHeldAskedLean(bag, slot)
    local lock = rawget(BBB, "ItemLock")
    if type(lock) == "table" and type(lock.surelyFree) == "function" then
        local ok, free = pcall(lock.surelyFree, bag, slot)
        if ok and free == true then return false end
    end
    return Containers.playerHeldAsked(bag, slot)
end

-- Calls `fn()` after any change to the locks. False where the lock is not loaded.
function Containers.onLockChange(fn)
    local lock = rawget(BBB, "ItemLock")
    if type(lock) ~= "table" or type(lock.onChange) ~= "function" or type(fn) ~= "function" then
        return false
    end
    return pcall(lock.onChange, fn) == true
end

function Containers.playerHeldKey(itemKey)
    local lock = rawget(BBB, "ItemLock")
    if type(lock) ~= "table" or type(lock.heldKey) ~= "function" then return false end
    local ok, held = pcall(lock.heldKey, itemKey)
    return not ok or held == true
end

-- Locks away from the bags count too; false while the lock is switched off.
function Containers.playerHoldsAny()
    local lock = rawget(BBB, "ItemLock")
    if type(lock) ~= "table" or type(lock.count) ~= "function"
        or type(lock.enabled) ~= "function" then
        return false
    end
    local ok, any = pcall(function() return lock.enabled() and lock.count() > 0 end)
    return ok and any == true
end

-- The item ids locked in a bank, in the mail or anywhere else away from the bags. The second answer
-- is true where the read raised: then treat every item as locked.
function Containers.playerHeldAwayIds()
    local lock = rawget(BBB, "ItemLock")
    if type(lock) ~= "table" or type(lock.entries) ~= "function" then return {}, false end
    local ok, ids = pcall(function()
        local out = {}
        if type(lock.enabled) == "function" and not lock.enabled() then return out end
        for _, entry in ipairs(lock.entries()) do
            local id = entry.away and tonumber(tostring(entry.key):match("^i:(%d+)")) or nil
            if id ~= nil then out[id] = true end
        end
        return out
    end)
    if not ok or type(ids) ~= "table" then return {}, true end
    return ids, false
end

Containers.containerIndex = containerIndex
Containers.bagSlotCount = bagSlotCount
Containers.hasReagentBag = hasReagentBag
Containers.reagentBagIndex = reagentBagIndex
Containers.carriedBags = carriedBags
Containers.bankContainersToScan = bankContainersToScan
Containers.ParseItemLink = ParseItemLink
Containers.PriceVariantOf = PriceVariantOf
Containers.LinkVersionOf = LinkVersionOf
Containers.LinkVersionText = LinkVersionText
-- Other files bound their own container walks by these.
Containers.MIN_CONTAINER_INDEX = MIN_CONTAINER_INDEX
Containers.MAX_CONTAINER_INDEX = MAX_CONTAINER_INDEX
