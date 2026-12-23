-- Containers.lua — the ONE container map, the ONE item-link parser and the two slot
-- reads (raw and contained), so no consumer re-derives which of the player's containers
-- the addon touches or how a slot reads.
--
-- 1. The container map (`containerIndex`, `bagSlotCount`, `hasReagentBag`,
--    `reagentBagIndex`, `carriedBags`, `bankContainersToScan`). The bank MODEL is read
--    off the layout the client PUBLISHES, never the flavor alone: shared binaries
--    export Enum.BagIndex members a flavor lacks, so the tab branch needs the tab enum
--    AND no legacy main bank (no BANK_CONTAINER, no Enum.BagIndex.Bank). WoW Forever
--    (BBB.IS_RETAIL false) has a tab bank by that test; Retail keeps its own arm.
-- 2. The item-link parser. `ParseItemLink` answers which item, in which variant, is in
--    a slot. Stack counters stay variant-blind; anything that moves, sells or destroys a
--    specific stack needs the variant, so an unrepresentable one answers
--    `representable = false` rather than a base key posing as exact.
-- 3. The raw slot read (`numSlots`, `slotItem`), uncontained: Bags.lua's total, the
--    tooltip's stack count, Inventory.lua's capture and Dashboard.lua's item walk each
--    own their containment.
-- 4. The contained read (`readApi`, `slotCountOf`, `readSlot`) every other bag walk
--    goes through: the logistics adapters, the craft, mail and post lanes, the vendor
--    history and the location capture.
--
-- Load order: immediately before Inventory.lua in every TOC (pinned in test_toc.lua
-- and test_containers.lua); Inventory.lua also resolves these at call time.
--
-- Apart from the slot reads, no client API is called: client GLOBALS are read and
-- strings parsed. The ceilings below, a `type(ns) == "table"` test before every
-- namespace's first index, and the containment around the bank walk make a poisoned
-- global a refused read rather than a frozen client.

local _, BBB = ...

local Containers = {}
BBB.Containers = Containers

-- Ceilings on what the CLIENT may claim about its container layout. Every layout
-- global is assignable by any addon, `for i = 1, 1e9` freezes the client, and a
-- non-index raises in C_Container from handlers that swallow it (Inventory's bag timer
-- and bank safecall), taking the inventory lane down for the session. Each bound sits
-- well clear of any shipping client's real limit, so a patch widens into headroom.
local MAX_BAG_SLOTS = 20
-- The widest id any supported client publishes is Retail's account-bank tab 16; the
-- floor is -1: the Classic main bank, and on Retail and WoW Forever the keyring
-- (Enum.BagIndex.Keyring), which the callers' own lists keep out of every walk. Below it
-- stand the Classic keyring (-2) and reagent bank (-3), and the modern clients' bank-tab
-- indexes (-2, -3).
local MIN_CONTAINER_INDEX = -1
local MAX_CONTAINER_INDEX = 32

-- A container id this file will put in a walk list, or nil; callers state their own
-- fallback ("unknown layout" and "unknown container" differ).
local function containerIndex(v)
    local n = tonumber(v)
    if not n or n ~= n or n ~= math.floor(n) then return nil end
    if n < MIN_CONTAINER_INDEX or n > MAX_CONTAINER_INDEX then return nil end
    return n
end

-- A slot COUNT this file will iterate to, or nil (`n ~= n` rejects NaN, the ceiling the
-- infinities).
local function bagSlotCount(v)
    local n = tonumber(v)
    if not n or n ~= n or n < 0 or n > MAX_BAG_SLOTS then return nil end
    return math.floor(n)
end

-- Retail and WoW Forever also publish the bag counts as Constants.InventoryConstants,
-- which Blizzard's own ContainerFrame.lua reads. Asked only where the global is absent, and
-- never on a Classic client, whose shared binary may publish members it lacks.
local function inventoryCount(name)
    local constants = _G.Constants
    local inventory = type(constants) == "table" and constants.InventoryConstants or nil
    local n = type(inventory) == "table" and tonumber(inventory[name]) or nil
    if n == nil or BBB.IS_RETAIL == true then return n end
    if type(BBB.GetGameVersion) ~= "function" then return nil end
    local ok, version = pcall(BBB.GetGameVersion, BBB)
    return (ok and version == "forever") and n or nil
end

-- Does this client have a reagent bag? Read as a yes/no, never iterated. Kept beside
-- the bank walk because the legacy bank-bag start depends on it: a second copy could
-- make the carried-bag and bank ranges overlap.
local function hasReagentBag()
    local n = tonumber(_G.NUM_REAGENTBAG_SLOTS)
    if _G.NUM_REAGENTBAG_SLOTS == nil then n = inventoryCount("NumReagentBagSlots") end
    return (n and n == n and n > 0) and true or false
end

-- The reagent bag's container on a client that has one, else nil: the id the enum
-- publishes, or the slot after the last equipped bag where it publishes none this file
-- can use. The enum is type-tested at both depths, as in bankWalk.
local function reagentBagIndex()
    if not hasReagentBag() then return nil end
    local enum = _G.Enum
    local bagIndex = type(enum) == "table" and enum.BagIndex or nil
    local published = type(bagIndex) == "table" and containerIndex(bagIndex.ReagentBag) or nil
    return published or ((bagSlotCount(_G.NUM_BAG_SLOTS) or 4) + 1)
end

-- The carried containers: backpack (0), the equipped bag slots and the reagent bag
-- where the client has one. Never the keyring, a bank container or a Warband tab, and
-- never a fixed 0-to-5 range: container 5 is the reagent bag on Retail and Forever but
-- the first bank bag on the legacy layout.
local function carriedBags()
    local bags = { 0 }
    local count = bagSlotCount(_G.NUM_BAG_SLOTS)
        or (_G.NUM_BAG_SLOTS == nil and bagSlotCount(inventoryCount("NumBagSlots"))) or 4
    for i = 1, count do bags[#bags + 1] = i end
    local reagent = reagentBagIndex()
    -- An id the equipped bags already walk is no second container.
    if reagent ~= nil and reagent > count then bags[#bags + 1] = reagent end
    return bags
end

-- The last container of the CharacterBankTab_1..N run the enum publishes, or nil where
-- it names the base alone. Bounded by the container ceiling.
local function contiguousTabLast(bagIndex, first)
    local n = 1
    while n <= MAX_CONTAINER_INDEX - MIN_CONTAINER_INDEX do
        if containerIndex(bagIndex["CharacterBankTab_" .. (n + 1)]) ~= first + n then break end
        n = n + 1
    end
    if n < 2 then return nil end
    return containerIndex(first + n - 1)
end

-- Bank containers. A TAB bank (Retail 11.2+, WoW Forever) scans exactly the character
-- tabs from CharacterBankTab_1, never the Warband tabs. Otherwise the legacy model: main
-- bank (-1) plus purchased bank bags, starting after any reagent bag.
local function bankWalk()
    local banks = {}
    -- The TYPE, not truthiness: indexing a truthy non-table raises.
    local enum = _G.Enum
    local bagIndex = type(enum) == "table" and enum.BagIndex or nil
    -- The tab member is necessary, not sufficient (see the header); Retail is admitted
    -- on the enum alone. `bagIndex` is type-tested one level down for the same reason.
    local tabBank = type(bagIndex) == "table" and bagIndex.CharacterBankTab_1 ~= nil
        and (BBB.IS_RETAIL or (_G.BANK_CONTAINER == nil and bagIndex.Bank == nil))
    if tabBank then
        -- An unaddressable tab base is an unknown layout: capture NO bank rather than
        -- the wrong containers.
        local first = containerIndex(bagIndex.CharacterBankTab_1)
        if not first then return banks end
        -- The SPAN comes from what the client publishes (Retail has six tabs, Forever
        -- nine), in order: Constants.InventoryConstants.NumCharacterBankSlots (counts
        -- TABS despite the name), the contiguous CharacterBankTab_N run, then
        -- CharacterBankTab_6 and the six-tab default. The AccountBankTab_1 clamp
        -- narrows any of them. Type-tested at both depths.
        local constants = _G.Constants
        local inventoryConstants =
            type(constants) == "table" and constants.InventoryConstants or nil
        local count = type(inventoryConstants) == "table"
            and tonumber(inventoryConstants.NumCharacterBankSlots) or nil
        -- Every arm bounded, the default included (a base near the ceiling would push
        -- `first + 5` past it); an unbounded span captures NO bank.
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
    -- Legacy model. On Retail 12.0.7 both constants are gone, and guessing would read
    -- the keyring (-1 there) and run into the Warband tabs. An unknown layout captures
    -- NO bank; Inventory reads that as unreadable and keeps the last snapshot.
    local bankContainer = containerIndex(_G.BANK_CONTAINER)
    local numBankBags = bagSlotCount(_G.NUM_BANKBAGSLOTS)
    if not bankContainer or not numBankBags then return banks end
    banks[#banks + 1] = bankContainer
    local numBagSlots = bagSlotCount(_G.NUM_BAG_SLOTS) or 4
    local reagentOffset = hasReagentBag() and 1 or 0
    -- Both ends bounded: each input is within its ceiling, their SUM need not be. An
    -- unboundable bag range drops the bags; the separately validated main bank stands.
    local start = containerIndex(numBagSlots + reagentOffset + 1)
    local last = start and containerIndex(start + numBankBags - 1)
    if not start or not last then return banks end
    for i = start, last do banks[#banks + 1] = i end
    return banks
end

-- CONTAINED: every consumer reads this from a path that swallows a raise, which would
-- cost the inventory lane for the session. The empty list is the walk's existing
-- "unknown layout" answer. The type tests above are the guard; this is the floor.
local function bankContainersToScan()
    local ok, banks = pcall(bankWalk)
    if not ok or type(banks) ~= "table" then return {} end
    -- A layout that names a carried container as the bank is an unknown one.
    for _, carried in ipairs(carriedBags()) do
        for _, bank in ipairs(banks) do
            if bank == carried then return {} end
        end
    end
    return banks
end

-- ── The item link parser ────────────────────────────────────────────────────
-- The bounds restate the website's item key grammar, `^i:[1-9][0-9]{0,6}(:[1-9][0-9]{0,4})?$`,
-- as integers: a seven-digit id and an optional five-digit variant. The helper
-- composes the string.
local MAX_ITEM_ID = 9999999
local MAX_ITEM_VARIANT = 99999

-- Field positions in an `item:` payload, the id as field 1 (warcraft.wiki.gg ItemLink):
--   1   itemID
--   7   suffixID     — the Classic carrier: positive a random PROPERTY id, negative a
--                      random SUFFIX id; the key grammar carries only the positive form.
--   13  numBonusIDs  — the Retail carrier: any non-zero count is unrepresentable.
--   14  bonusID1     — read only by PriceVariantOf, LinkVersionOf and LinkVersionText.
-- Both carriers are read on every client: the parser branches on the LINK, never the
-- flavor. The grammar is documented, not observed live, so every unreadable component
-- fails toward "not representable".
local ITEM_ID_FIELD, SUFFIX_FIELD, BONUS_COUNT_FIELD, FIRST_BONUS_FIELD = 1, 7, 13, 14

-- The fields above, or nil for a field the payload does not reach. Stops at field
-- `last` (13 for ParseItemLink) and allocates only the fields it keeps.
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

-- Three answers, because collapsing two turns an unreadable variant into a silent base
-- key: nil = absent or EMPTY (the client writes "" for a zero), false = present and
-- unreadable, else the integer.
local function linkNumber(field)
    if field == nil or field == "" then return nil end
    -- Digits alone, which tonumber reads whole: it also reads "1e3" or "0x10", spellings no
    -- client writes.
    if not field:match("^%-?%d+$") then return false end
    return tonumber(field)
end

-- ParseItemLink(link) -> id, variant, representable
--
--   id            the base item id, or nil when this is not a link the key grammar
--                 can name at all (not a string, no `item:` component, an id
--                 outside the grammar's seven digits).
--   variant       the positive field-7 id when there is one the grammar can carry,
--                 else nil. NEVER a guess: a caller that gets nil here and
--                 `representable = false` reports the base key as ambiguous.
--   representable whether `i:<id>[:<variant>]` faithfully names what is in the
--                 slot. False for a negative or oversized suffix, for any bonus-id
--                 list, and for any component this file could not read.
local function ParseItemLink(link)
    if type(link) ~= "string" then return nil, nil, false end
    -- Stop at the hyperlink's delimiters, not the first non-digit: `[%-%d:]` would
    -- truncate `…:0:0:abc:0` into a clean-looking payload. Matches a bare payload and a
    -- full hyperlink alike.
    local payload = link:match("item:([^|%[%]]*)")
    if not payload then return nil, nil, false end

    local idField, suffixField, bonusField = itemLinkFields(payload, BONUS_COUNT_FIELD)
    local id = linkNumber(idField)
    if not id or id < 1 or id > MAX_ITEM_ID then return nil, nil, false end

    -- Bonus ids first: the grammar cannot express them, whatever the suffix says. An
    -- unreadable or negative count is "not zero".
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

-- PriceVariantOf(link) -> variant, id
--
-- The id a WoW Forever price variant is delivered under, and the link's own item id, or
-- nil on any other client and for any link that does not name exactly one. Forever has
-- no random-property tables: a suffix ("of the Bear") is a bonus list, and its auction
-- feed carries it as that list's one id. So the variant is the bonus id when the link
-- carries exactly one, else a positive field 7 on a link with no bonus ids. Separate
-- from ParseItemLink because a bonus id is not a key the stack lanes may move by.
-- Only an item the shipped suffix table lists comes in variants: the auction house hands
-- the tooltip a bonus id on a plain trade good's link too. Where the table is not loaded
-- (BBB:ItemRollsSuffixes, from a file that loads after this one) every item may.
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

-- LinkVersionOf(link) -> id, bonus, why
--
-- Which one bonus list a link names, read as PriceVariantOf reads it but on every client
-- and for every item (its callers are gated, and BBB:ItemVersionOfLink asks the suffix
-- table): `id, 0` for a link with no bonus id and no field-7 suffix,
-- `id, bonus` for exactly one bonus id, else nil, nil and why: "many" for two or more
-- bonus ids, "suffix" for a non-zero field 7 (no WoW Forever link carries one), and
-- "unreadable" for anything else.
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

-- LinkVersionText(link) -> id, version, readable
--
-- All a link says of which version of its item it is, as one text: its field 7 and every bonus id, on
-- every client. For a caller that only compares links one client gave (the mails made in the game, which
-- attach the very stacks they showed); no key of the website's, which are ParseItemLink's. `version` is
-- nil for an item with neither, and `readable` false where any of it cannot be read.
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

-- ── The raw slot read (Bags.lua, Tooltip.lua, Inventory.lua) ────────────────
-- C_Container first, the pre-10.0 positional globals as the fallback, resolved at call
-- time and type-tested. RAW AND UNCONTAINED on purpose: each caller applies its own
-- shape rule and owns its containment (BagValueText's pcall, the tooltip's pcall,
-- Inventory's handlers).
function Containers.numSlots(bag)
    local C = _G.C_Container
    if type(C) == "table" and type(C.GetContainerNumSlots) == "function" then
        return tonumber(C.GetContainerNumSlots(bag)) or 0
    end
    local gNum = _G.GetContainerNumSlots
    return (type(gNum) == "function" and tonumber(gNum(bag))) or 0
end

-- A link a caller may parse and keep, or nil: a value the client marks secret is one
-- tainted code cannot compare, and an empty string names nothing.
local function plainLink(value)
    local isSecret = rawget(_G, "issecretvalue")
    if type(isSecret) == "function" then
        local ok, flagged = pcall(isSecret, value)
        if not ok or flagged then return nil end
    end
    if type(value) ~= "string" or value == "" then return nil end
    return value
end

-- What one slot holds: itemID, stackCount, isBound, hasNoValue (no vendor buys the
-- stack) and the slot's own link (plainLink's, nil where it cannot be read), or nil for an
-- empty slot. `isBound` and `hasNoValue` are returned as the client gave them, nil
-- included, because readers fail them in opposite directions (Inventory.lua's upload
-- count toward bound, the bag line's unpriced count toward counting).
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
-- The client's read pair, chosen by callability and never by the flavor: C_Container's
-- struct form first, the pre-10.0 positional globals second, nil where the client
-- publishes neither pair whole. Resolved per call, because a client (or a test) can
-- replace the namespace. Reads only: the call that moves, sells or consumes a stack is
-- resolved by the caller that makes it, from `modern`.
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

-- How many slots `bag` has: 0 for a read that raised and for any answer that is not a
-- count in [0, ceiling] (NaN and the infinities included, which a `for` limit would turn
-- into a skipped bag or a frozen client). `ceiling` is the caller's own scan bound; nil
-- bounds the count by finiteness alone. A count the client hands back as a secret raises,
-- or with `quiet` (the item lock's walks) answers 0.
function Containers.slotCountOf(api, bag, ceiling, quiet)
    local ok, n = pcall(api.slots, bag)
    if not ok then return 0 end
    if quiet then n = BBB.PlainValue(n) end
    n = tonumber(n)
    if not n or n ~= n or n < 0 or n >= math.huge then return 0 end
    if ceiling ~= nil and n > ceiling then return 0 end
    return math.floor(n)
end

-- One slot, both generations normalized into one record; nil for an empty slot (the
-- only way a free one is recognised), and nil and true for a read that raised or an answer
-- that is no struct (a caller that reads one value takes both for an empty slot, as it
-- always has). An answer, a count, an in-use state, an id or a quality the client hands back
-- as a secret raises, and a secret bound or no-value flag is handed on as given. With `quiet`
-- (the item lock's reads) nothing raises: a secret answer or count also answers nil and true,
-- every field passes the secret predicate before any operator, and an in-use state the client
-- will not show reads in use.
--   count     the stack, a whole number >= 0
--   locked    whether the client holds the slot mid-move
--   link      the client's link, or nil
--   key       `i:<id>[:<variant>]` from ParseItemLink, nil unless the variant is
--             representable: what moves, sells or destroys a stack needs the variant
--   readable  whether `key` was derived
--   linkId    the link's own base id, nil where the link names none
--   variant   the representable variant, nil for none
--   itemId    the link's id, else the client's own itemID (an uncached link, a pet cage)
--   quality   the client's quality, as a number or nil
--   bound, noValue  as the client gave them, nil included: what an unknown means is
--             the caller's to say (the post lane excludes only a positive `true`)
-- With `into`, that table is filled and answered instead of a new one, so a walk that
-- keeps no record passes one table for every slot: each read overwrites the last.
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
        -- texture, itemCount, locked, quality, readable, lootable, itemLink, isFiltered,
        -- noValue, itemID, isBound: read positionally or not at all.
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

-- ── The cursor (BagSpaceAdapter.lua, ItemLockSort.lua) ──────────────────────
-- What the two writers that pick a stack up read before and after their pickup. Each read
-- is made inside a pcall, and a value the client marks secret raises there, read as no
-- answer at all.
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

    -- The player's cursor: nil when empty and readable, else `cursor_busy` or
    -- `cursor_unreadable`. Nothing is cleared here: it is the player's.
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

    -- The reads that prove what a pickup put on the cursor.
    function Containers.cursorReadable()
        local cursor, item = _G.C_Cursor, _G.C_Item
        return type(cursor) == "table" and callable(cursor.GetCursorItem)
            and type(item) == "table" and callable(item.GetItemGUID)
            and callable(item.GetStackCount)
    end

    -- Whether the cursor holds exactly `source` ({ bag, slot, guid, count, itemId }), the
    -- stack a pickup named. Raises on an unreadable cursor; callers pcall it.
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

    -- Whether the cursor holds anything, an unreadable cursor counting as held.
    function Containers.cursorHeld()
        local okInfo, info = pcall(present, _G.GetCursorInfo)
        local okHas, has = pcall(set, _G.CursorHasItem)
        if not okInfo or not okHas then return true end
        return info or has
    end
end

-- ── The item lock's predicate (ItemLock.lua, Retail and WoW Forever) ─────────
-- Every lane that offers or commits a carried stack asks one of these. False where the
-- lock did not load; a lock that raised answers held.
function Containers.playerHeld(bag, slot)
    local lock = rawget(BBB, "ItemLock")
    if type(lock) ~= "table" or type(lock.held) ~= "function" then return false end
    local ok, held = pcall(lock.held, bag, slot)
    return not ok or held == true
end

-- The lock's answer to another addon (API.lua): playerHeld's, with nothing written.
function Containers.playerHeldAsked(bag, slot)
    local lock = rawget(BBB, "ItemLock")
    if type(lock) ~= "table" or type(lock.heldAsked) ~= "function" then return false end
    local ok, held = pcall(lock.heldAsked, bag, slot)
    return not ok or held == true
end

-- playerHeldAsked's answer, with no table built where the lock can tell at once that the slot
-- holds nothing it holds: what API.lua answers another addon.
function Containers.playerHeldAskedLean(bag, slot)
    local lock = rawget(BBB, "ItemLock")
    if type(lock) == "table" and type(lock.surelyFree) == "function" then
        local ok, free = pcall(lock.surelyFree, bag, slot)
        if ok and free == true then return false end
    end
    return Containers.playerHeldAsked(bag, slot)
end

-- Call `fn()` after any change to the locks or the lock's switch, for a surface that draws
-- what they decide; false where the lock has not loaded.
function Containers.onLockChange(fn)
    local lock = rawget(BBB, "ItemLock")
    if type(lock) ~= "table" or type(lock.onChange) ~= "function" or type(fn) ~= "function" then
        return false
    end
    return pcall(lock.onChange, fn) == true
end

-- Whether any carried stack of `itemKey` is held.
function Containers.playerHeldKey(itemKey)
    local lock = rawget(BBB, "ItemLock")
    if type(lock) ~= "table" or type(lock.heldKey) ~= "function" then return false end
    local ok, held = pcall(lock.heldKey, itemKey)
    return not ok or held == true
end

-- Whether the player locked any stack, carried or away; false while the lock is switched off.
function Containers.playerHoldsAny()
    local lock = rawget(BBB, "ItemLock")
    if type(lock) ~= "table" or type(lock.count) ~= "function"
        or type(lock.enabled) ~= "function" then
        return false
    end
    local ok, any = pcall(function() return lock.enabled() and lock.count() > 0 end)
    return ok and any == true
end

-- The base item ids with a lock away from the carried bags (in a bank, the mail or
-- anywhere else), as a set; the second answer is true where the lock's read raised, which
-- names every item. An empty set where the lock did not load or is switched off.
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
-- MoveAdapter.lua and Locations.lua bound their own container walks by this ceiling;
-- Tooltip.lua reads both bounds for its stack-row bag index.
Containers.MIN_CONTAINER_INDEX = MIN_CONTAINER_INDEX
Containers.MAX_CONTAINER_INDEX = MAX_CONTAINER_INDEX
