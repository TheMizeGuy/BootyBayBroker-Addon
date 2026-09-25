-- Containers.lua — the ONE container map and the ONE item-link parser.
--
-- Two jobs, one file, and both of them exist because the alternative is a second
-- divergent copy of a read that decides which of the player's containers this addon
-- touches.
--
-- 1. THE CONTAINER MAP. `containerIndex`, `bagSlotCount`, `hasReagentBag` and
--    `bankContainersToScan` shipped as `local function` upvalues inside
--    Inventory.lua, out of reach of every other file. Every consumer this program
--    adds — per-location capture, container moves — needs the same map, so leaving
--    it there meant each of them re-deriving the bank layout. Moved here VERBATIM,
--    and Inventory.lua now calls these instead of holding its own.
--
--    WHICH BANK MODEL a client has is read off the layout it PUBLISHES, never off
--    the flavor alone. A tab member by itself is not enough: shared client binaries
--    export Enum.BagIndex members a flavor does not have (Enum.BagIndex.ReagentBag
--    = 5 exists on Classic, where no reagent bag does), and taking the tab branch on
--    a Classic client would scan containers 6..11, where there are real bank BAGS,
--    while silently missing the 28-slot main bank (-1). So the tab branch needs the
--    tab enum AND the absence of the legacy main bank (no BANK_CONTAINER, no
--    Enum.BagIndex.Bank) — which is also what WoW Forever publishes, a client that
--    is not Retail by any measure this addon keys on (BBB.IS_RETAIL is false at
--    interface 16001) and whose bank is nonetheless the tab bank. `BBB.IS_RETAIL`
--    survives as the other arm, so Retail's walk is exactly what it was.
--
-- 2. THE ITEM-LINK PARSER. `ParseItemLink` is the addon's single answer to "which
--    item, in which variant, is in this slot". The two shipped readers are
--    variant-BLIND (`tonumber(link:match("item:(%d+)"))` in Inventory.lua and
--    Bags.lua) and stay that way: they count stacks, and a base id is the right key
--    for counting. What needs a variant is anything that MOVES, SELLS or DESTROYS a
--    specific stack, and there a guessed variant is not a smaller answer but a
--    wrong one. So this returns `representable = false` rather than a base key
--    dressed up as an exact one, and the caller reports the key as ambiguous
--    instead of planning against it.
--
-- LOAD ORDER: in every TOC, immediately before Inventory.lua, pinned in
-- scripts/tests/verify-toc-manifests.test.mjs's LOAD_ORDER and asserted from the
-- TOCs themselves in addon/tests/test_containers.lua. The pin matters because the
-- natural way to consume an extracted helper is a file-scope capture, and a module
-- loading after its own consumer would hand that capture a nil — silently, with the
-- bank capture stopping while `includesBank` kept claiming coverage. Inventory.lua
-- resolves these at CALL time so neither guard stands alone.
--
-- 3. THE PRICE SURFACES' SLOT READ. `numSlots` and `slotItem` at the foot of the
--    file are the container shim Bags.lua carried as a file-local copy, hoisted
--    (owner 2026-09-25) because the item tooltip now reads a slot too, for the stack
--    it is showing, and the two in-game price surfaces reading bag slots through two
--    copies is the drift this file exists to prevent.
--
-- CLIENT SURFACE: apart from those two reads, this file calls no client API at all.
-- It reads client GLOBALS (NUM_BAG_SLOTS, NUM_BANKBAGSLOTS, NUM_REAGENTBAG_SLOTS,
-- BANK_CONTAINER, Enum.BagIndex, Constants.InventoryConstants) and parses strings, so there is
-- nothing here to feature-detect or pcall; the ceilings below, the TYPE test every
-- namespace read takes before its first index, and the containment around the bank
-- walk are what make a poisoned global a refused read rather than a frozen client.
-- Two of those three were added after this sentence claimed all three: `Enum` and
-- `Constants` were tested for truthiness and then indexed, which raises on any
-- non-indexable value a co-resident addon leaves there, and the raise escaped into
-- Inventory.lua's unprotected C_Timer callback. `type(ns) == "table"` before the
-- first index is the rule the rest of this addon already applies (Locations.lua's
-- containerNumSlots, MoveAdapter.lua's containerApi), and it applies here too.

local ADDON_NAME, BBB = ...

local Containers = {}
BBB.Containers = Containers

-- Ceilings on what the CLIENT is allowed to claim about its own container layout.
-- Bags.lua hardened this same pair of walks first and states the hazard: NUM_BAG_SLOTS,
-- NUM_REAGENTBAG_SLOTS, NUM_BANKBAGSLOTS, BANK_CONTAINER and every Enum.BagIndex
-- member are ordinary globals any addon in the chain can assign, `for i = 1, 1e9` is a
-- frozen client rather than a slow loop, and a non-index handed to C_Container RAISES.
-- The raise costs MORE than it looks: the walks below are reached only from handlers
-- that swallow it (Inventory's OnBagUpdate timer and OnBankOpened safecall), so a
-- single poisoned global takes the whole inventory lane down for the rest of the
-- session while /bbb characters keeps rendering the last stored snapshot — and the
-- bank half cannot be re-read without another physical bank visit. Each bound sits
-- several times clear of any shipping client's real limit (four equipped bags, seven
-- bank bags, six character bank tabs), so a future patch widens INTO the headroom
-- rather than through the guard.
local MAX_BAG_SLOTS = 20
-- The widest container id any supported client publishes is retail's account-bank tab
-- 16; the floor is the Classic main bank, BANK_CONTAINER = -1. The keyring (-2) and
-- the reagent bank (-3) sit below it and are excluded by the callers' own lists, so
-- -1 is a floor rather than the bottom of a range.
local MIN_CONTAINER_INDEX = -1
local MAX_CONTAINER_INDEX = 32

-- A container id this file is willing to put in a walk list, or nil. Callers state
-- their own fallback, because "unknown layout" and "unknown single container" are
-- different answers here (see bankContainersToScan).
local function containerIndex(v)
    local n = tonumber(v)
    if not n or n ~= n or n ~= math.floor(n) then return nil end
    if n < MIN_CONTAINER_INDEX or n > MAX_CONTAINER_INDEX then return nil end
    return n
end

-- A slot COUNT this file is willing to iterate to, or nil. `n ~= n` rejects NaN and
-- the ceiling rejects the infinities — neither clause covers both, and an unbounded
-- `for` limit is the freeze this whole block exists to prevent.
local function bagSlotCount(v)
    local n = tonumber(v)
    if not n or n ~= n or n < 0 or n > MAX_BAG_SLOTS then return nil end
    return math.floor(n)
end

-- Does this client have a reagent bag? A count, not an index, so it needs no ceiling:
-- it is read as a yes/no and never iterated. Moved here with the bank walk rather
-- than left behind, because the legacy branch's bank-bag START is
-- `NUM_BAG_SLOTS + reagentOffset + 1` — a second copy of this predicate is a second
-- chance for the carried-bag range and the bank range to disagree about where one
-- ends and the other begins, which is an overlap nothing downstream could detect.
local function hasReagentBag()
    local n = tonumber(_G.NUM_REAGENTBAG_SLOTS)
    return (n and n == n and n > 0) and true or false
end

-- The last container of the CharacterBankTab_1..N run the enum publishes, or nil
-- where it names the base alone: one member states where the tabs START, not how
-- many there are, and that client keeps the historical six-tab default below. The
-- walk is bounded by the container ceiling, so a poisoned enum costs one short loop.
local function contiguousTabLast(bagIndex, first)
    local n = 1
    while n <= MAX_CONTAINER_INDEX - MIN_CONTAINER_INDEX do
        if containerIndex(bagIndex["CharacterBankTab_" .. (n + 1)]) ~= first + n then break end
        n = n + 1
    end
    if n < 2 then return nil end
    return containerIndex(first + n - 1)
end

-- Bank containers. A TAB bank (Retail 11.2+, and WoW Forever) exposes character-bank
-- TABS from CharacterBankTab_1 and we scan exactly that range — never the
-- Warband/account tabs. Everywhere else the legacy model applies: main bank (-1) +
-- purchased bank bags, derived so the start index is correct whether or not a
-- reagent bag shifts the numbering.
local function bankWalk()
    local banks = {}
    -- THE TYPE, not the truthiness. `Enum` is an ordinary global any addon in the
    -- chain can assign, and `_G.Enum and Enum.BagIndex` reaches the index for every
    -- truthy value — a function, a number, a boolean — where it raises.
    local enum = _G.Enum
    local bagIndex = type(enum) == "table" and enum.BagIndex or nil
    -- The tab member is necessary and not sufficient (the file header): a client
    -- that still publishes the LEGACY main bank — BANK_CONTAINER, or a `Bank` member
    -- in the same enum — is a bag-bank client whatever tab members its enum carries,
    -- and 6..11 there are real bank BAGS. Retail is admitted on the enum alone, as it
    -- always was. `bagIndex` takes the type test one level down: a client (or an
    -- addon) that publishes Enum with a non-table BagIndex is the same hazard one
    -- rung deeper.
    local tabBank = type(bagIndex) == "table" and bagIndex.CharacterBankTab_1 ~= nil
        and (BBB.IS_RETAIL or (_G.BANK_CONTAINER == nil and bagIndex.Bank == nil))
    if tabBank then
        -- Every id below goes through containerIndex before it reaches the `for`
        -- bounds. A tab base the client did not publish as an index is an unknown
        -- bank layout, and the rule this function already applies to the legacy
        -- branch holds here too: capture NO bank rather than the wrong containers.
        local first = containerIndex(bagIndex.CharacterBankTab_1)
        if not first then return banks end
        -- Read the SPAN from what the client publishes for it. Six is only Retail's
        -- ceiling — Blizzard added CharacterBankTab_1..6 in 11.2.0, and WoW Forever
        -- publishes NINE (CharacterBankTab_1..9 at 6..14) — and the legacy branch
        -- below already derives its own span from NUM_BANKBAGSLOTS, so hardcoding the
        -- number here had one function answering the same question two opposite ways.
        -- In order: Constants.InventoryConstants.NumCharacterBankSlots, which counts
        -- TABS despite the name (warcraft.wiki.gg/wiki/BagID maps the whole 6-11 range
        -- to it on Retail; Forever's Camelot/BankFrame.lua offsets its Warband tabs by
        -- the same constant); then the contiguous CharacterBankTab_N run in the enum
        -- itself; then CharacterBankTab_6 and the historical six-tab default. Each
        -- can only ever widen correctly, and the AccountBankTab_1 clamp below still
        -- narrows it.
        -- Type-tested at BOTH depths, like the enum above: `Constants` is an
        -- ordinary global and `InventoryConstants` is an ordinary field of it, so a
        -- non-indexable value at either level raises on the read below.
        local constants = _G.Constants
        local inventoryConstants =
            type(constants) == "table" and constants.InventoryConstants or nil
        local count = type(inventoryConstants) == "table"
            and tonumber(inventoryConstants.NumCharacterBankSlots) or nil
        -- Every arm, the DEFAULT included. `first` is bounded to the ceiling and
        -- nothing else is: a base at the top of the addressable range makes
        -- `first + 5` an id past it, so the arm that exists for the client that
        -- publishes no span would be the one arm the stated guarantee did not hold
        -- for. A span that cannot be bounded is the same fact as a base that cannot:
        -- an unknown bank layout, which captures NO bank rather than the wrong
        -- containers.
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
    -- Legacy model. Both constants are real on every Classic flavor; on retail
    -- 12.0.7 BOTH have been REMOVED, so guessing defaults there is not a safe
    -- fallback but a data leak: `-1` is the KEYRING on that client rather than the
    -- bank, and NUM_BAG_SLOTS + 1 .. + 7 runs straight into
    -- Enum.BagIndex.AccountBankTab_1 = 12 — the Warband stock this addon commits
    -- never to scan. An unknown bank layout must capture NO bank rather
    -- than the wrong containers; Inventory's scanBankIntoCache reads that as
    -- "unreadable" and leaves the last-known snapshot alone.
    local bankContainer = containerIndex(_G.BANK_CONTAINER)
    local numBankBags = bagSlotCount(_G.NUM_BANKBAGSLOTS)
    if not bankContainer or not numBankBags then return banks end
    banks[#banks + 1] = bankContainer
    local numBagSlots = bagSlotCount(_G.NUM_BAG_SLOTS) or 4
    local reagentOffset = hasReagentBag() and 1 or 0
    -- BOTH ends through containerIndex before either reaches a `for` bound. Each
    -- input is inside its own ceiling and their SUM is not — twenty carried slots, a
    -- reagent bag and twenty bank bags derive the range 22..41, well past the widest
    -- container any supported client publishes. A range this file cannot bound is an
    -- unknown BAG layout rather than an unknown bank, so the main bank — validated
    -- on its own above — stands and the bag range drops, which is the same "capture
    -- no container you cannot address" rule one step finer.
    local start = containerIndex(numBagSlots + reagentOffset + 1)
    local last = start and containerIndex(start + numBankBags - 1)
    if not start or not last then return banks end
    for i = start, last do banks[#banks + 1] = i end
    return banks
end

-- CONTAINED, and the containment is what makes the header's totality claim true
-- rather than aspirational. This is the file's one walk over client globals, and its
-- four consumers on every flavor read it from paths that swallow a raise —
-- Inventory's OnBagUpdate timer and its OnBankOpened safecall, per-location capture,
-- container moves — so an unguarded read inside it costs the caller rather than the
-- read, and takes the whole inventory lane down for the session. The empty list is
-- not a new vocabulary: it is the SAME answer the walk already gives an unaddressable
-- tab base and an unbounded bank-bag count, and every consumer already reads it as
-- "unknown layout, leave the last-known snapshot alone". The type tests above are the
-- guard; this is the floor under a future read that forgets one.
local function bankContainersToScan()
    local ok, banks = pcall(bankWalk)
    if not ok or type(banks) ~= "table" then return {} end
    return banks
end

-- ── The item link parser ────────────────────────────────────────────────────
--
-- The key grammar this parser answers to is the website's own item key,
-- `^i:[1-9][0-9]{0,6}(:[1-9][0-9]{0,4})?$` — a decimal item id of at most seven
-- digits and an optional variant of at most five, neither with a leading zero. The
-- addon banks the two numbers and the helper composes the string, so the bounds
-- below are the grammar restated as integers rather than a second spelling of it.
local MAX_ITEM_ID = 9999999
local MAX_ITEM_VARIANT = 99999

-- Field positions inside an `item:` payload, counting the item id as field 1
-- (warcraft.wiki.gg/wiki/ItemLink). Both generations use the same colon-separated
-- shape; what differs is WHICH component carries the variant:
--
--   1   itemID
--   7   suffixID     — the Classic carrier. Positive is a random SUFFIX ("of the
--                      Whale"), which the grammar can hold; negative is a random
--                      PROPERTY id, which it cannot.
--   13  numBonusIDs  — the Retail carrier, a COUNT followed by that many bonus ids.
--                      The grammar has no bonus component at all, so any non-zero
--                      count means no variant of that item is representable.
--
-- Read UNCONDITIONALLY, both of them, on every client: the parser branches on the
-- LINK and never on the flavor, so a Classic link handed to a Retail client (a link
-- pasted into chat, a fixture, a future shared binary) reads the same way here as it
-- does there. Tagged [H] in the capability matrix — the grammar is documented rather
-- than observed in a live client — which is why every component this file cannot
-- read fails toward "no variant, not representable" rather than toward a guess.
local ITEM_ID_FIELD, SUFFIX_FIELD, BONUS_COUNT_FIELD = 1, 7, 13

-- The three fields above, or nil for a field the payload does not reach. Bounded by
-- BONUS_COUNT_FIELD rather than by the payload: a Retail link carries bonus ids,
-- modifiers and relic blocks past field 13 and none of them are read here, so the
-- walk stops as soon as it has what it came for and allocates a substring only for
-- the fields it keeps.
local function itemLinkFields(payload)
    local id, suffix, bonusCount
    local pos, index = 1, 0
    while index < BONUS_COUNT_FIELD do
        index = index + 1
        local sep = string.find(payload, ":", pos, true)
        if index == ITEM_ID_FIELD or index == SUFFIX_FIELD or index == BONUS_COUNT_FIELD then
            local field = sep and payload:sub(pos, sep - 1) or payload:sub(pos)
            if index == ITEM_ID_FIELD then
                id = field
            elseif index == SUFFIX_FIELD then
                suffix = field
            else
                bonusCount = field
            end
        end
        if not sep then break end
        pos = sep + 1
    end
    return id, suffix, bonusCount
end

-- Three answers, deliberately, because a link component has three states and
-- collapsing two of them is what turns an unreadable variant into a silent base
-- key: nil = the component is absent or EMPTY (the client writes an empty string
-- for a zero, so `item:2589::::::::80:::::` has seven of them), false = present and
-- unreadable, and otherwise the integer itself.
local function linkNumber(field)
    if field == nil or field == "" then return nil end
    local n = tonumber(field)
    if not n or n ~= n or n ~= math.floor(n) then return false end
    return n
end

-- ParseItemLink(link) -> id, variant, representable
--
--   id            the base item id, or nil when this is not a link the key grammar
--                 can name at all (not a string, no `item:` component, an id
--                 outside the grammar's seven digits).
--   variant       the random-suffix id when there is one the grammar can carry,
--                 else nil. NEVER a guess: a caller that gets nil here and
--                 `representable = false` reports the base key as ambiguous.
--   representable whether `i:<id>[:<variant>]` faithfully names what is in the
--                 slot. False for a negative or oversized suffix, for any bonus-id
--                 list, and for any component this file could not read.
local function ParseItemLink(link)
    if type(link) ~= "string" then return nil, nil, false end
    -- Stop at the hyperlink's own delimiters rather than at the first non-digit:
    -- a pattern that scanned `[%-%d:]` would silently TRUNCATE `…:0:0:abc:0` into a
    -- shorter, well-formed payload and report the unreadable link as a clean base
    -- key. Matches a bare payload ("item:2589:…") and a full hyperlink alike,
    -- because the first `item:` in a hyperlink sits inside its `|Hitem:` tag.
    local payload = link:match("item:([^|%[%]]*)")
    if not payload then return nil, nil, false end

    local idField, suffixField, bonusField = itemLinkFields(payload)
    local id = linkNumber(idField)
    if not id or id < 1 or id > MAX_ITEM_ID then return nil, nil, false end

    -- Bonus ids first: on a link that carries both, the bonus list is the component
    -- the grammar cannot express, so the suffix answer would be beside the point.
    -- A count this file cannot read, and a negative one, are both "not zero".
    local bonusCount = linkNumber(bonusField)
    if bonusCount == false or (bonusCount and bonusCount ~= 0) then return id, nil, false end

    local suffix = linkNumber(suffixField)
    if suffix == false then return id, nil, false end
    if not suffix or suffix == 0 then return id, nil, true end
    if suffix < 1 or suffix > MAX_ITEM_VARIANT then return id, nil, false end
    return id, suffix, true
end

-- ── The slot read (Bags.lua's total, Tooltip.lua's stack count) ─────────────
--
-- Prefer `C_Container.*`, fall back to the pre-10.0 positional globals. Every
-- supported client documents C_Container (Era 1.15, TBC Anniversary, MoP 5.5.4, WoW
-- Forever and Retail all ship `ContainerDocumentation.lua` with a non-nilable
-- `isBound` in the ContainerItemInfo struct), so the positional arm is for a client
-- older than any this addon targets, and is kept because Bags.lua kept it.
--
-- RESOLVED AT CALL TIME and TYPE-TESTED before the first index, the rule this file
-- states for every namespace it reads: a co-resident addon can leave anything under
-- `C_Container`, and a truthiness test would index it.
--
-- RAW AND UNCONTAINED, both on purpose. The values come back unscrubbed so each
-- caller applies its own shape rule (Bags.lua's `stackOf`, Tooltip.lua's count
-- bounds); and a raise from the client propagates, because each caller already owns
-- the containment it wants — the bag walk refuses the whole total inside
-- BagValueText's pcall, the tooltip pcalls its one read.
function Containers.numSlots(bag)
    local C = _G.C_Container
    if type(C) == "table" and type(C.GetContainerNumSlots) == "function" then
        return tonumber(C.GetContainerNumSlots(bag)) or 0
    end
    local gNum = _G.GetContainerNumSlots
    return (type(gNum) == "function" and tonumber(gNum(bag))) or 0
end

-- What one slot holds: itemID, stackCount and isBound, or nil for an empty slot.
--
-- `isBound` IS ANSWERED AS THE CLIENT GAVE IT, nil included, because its readers
-- need OPPOSITE failure directions and the choice is theirs. Inventory.lua's upload
-- count fails an unknown toward BOUND (so it can only under-report what is
-- auctionable) and keeps its own read for that reason; the bag line's unpriced count
-- fails it toward COUNTING (a slot that cannot say it is bound is counted, as it
-- always was). A legacy client old enough to need the positional arm may predate the
-- eleventh return, which is where the nil comes from.
function Containers.slotItem(bag, slot)
    local C = _G.C_Container
    if type(C) == "table" and type(C.GetContainerItemInfo) == "function" then
        local info = C.GetContainerItemInfo(bag, slot)
        if type(info) ~= "table" then return nil end
        return info.itemID, info.stackCount, info.isBound
    end
    local gInfo = _G.GetContainerItemInfo
    if type(gInfo) ~= "function" then return nil end
    -- icon,count,locked,quality,readable,lootable,link,isFiltered,noValue,itemID,isBound
    local _, count, _, _, _, _, link, _, _, itemID, isBound = gInfo(bag, slot)
    if not itemID and type(link) == "string" then
        itemID = tonumber(link:match("item:(%d+)"))
    end
    return itemID, count, isBound
end

Containers.containerIndex = containerIndex
Containers.bagSlotCount = bagSlotCount
Containers.hasReagentBag = hasReagentBag
Containers.bankContainersToScan = bankContainersToScan
Containers.ParseItemLink = ParseItemLink
-- Published for the consumers that state their own fallback against the same
-- bounds, so a second module cannot pick a different ceiling for the same walk.
Containers.MIN_CONTAINER_INDEX = MIN_CONTAINER_INDEX
Containers.MAX_CONTAINER_INDEX = MAX_CONTAINER_INDEX
Containers.MAX_BAG_SLOTS = MAX_BAG_SLOTS
Containers.MAX_ITEM_ID = MAX_ITEM_ID
Containers.MAX_ITEM_VARIANT = MAX_ITEM_VARIANT
