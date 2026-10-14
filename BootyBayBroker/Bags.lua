-- Bags.lua — what the player is CARRYING, priced, at the foot of the bag window.
--
-- The SECOND sanctioned in-game price surface (owner directive 2026-08-20), beside
-- the item tooltip and under the identical gates. `BBB.IN_GAME_PRICE_DELIVERY_ENABLED`
-- (Constants.lua) is a KILL SWITCH rather than a grant, and every figure this file
-- COMPUTES is read through Bridge's PUBLIC accessors — which resolve the delivered
-- bucket through the one expiry choke point (`Bridge.currentBucket`) and the player's
-- own banked sweep through the one Scanner.lua owns. A relic AppData.lua can therefore
-- never price a bag, and that property is pinned for every surface at once by
-- test_entitlement's accessor enumeration and test_scan_prices's, which this file's
-- entry point is listed in.
--
-- TWO SOURCES SINCE 2026-09-01, ONE RULE. Which of them a given item's buyout comes
-- from is decided in Bridge's shared accessors, not here — the tooltip reads the same
-- call, so a bag total built from delivered figures under a tooltip showing scanned
-- ones is a disagreement this file is not in a position to have.
--
-- COMPUTING IS ONLY HALF OF IT, and the half that is easy to mistake for the whole.
-- Every other price surface in this addon is REDRAWN from scratch on the action that
-- shows it — a tooltip is rebuilt on every hover, `/bbb status` on every invocation —
-- so for those, "gated at read time" and "gated on screen" are the same sentence.
-- This one is a FontString that stays on screen until something takes it down, and
-- the thing that ends a window is the passage of time, which fires no event. A line
-- drawn at 2:59 of a three-hour window would otherwise sit there for as long as the
-- player left their bags open, stating a market they were no longer entitled to see.
-- So a successful draw ARMS ITS OWN RETRACTION at the next instant the drawable set
-- can change (`retract` below), read through `BBB:PriceSurfaceExpiresAt()` — the
-- EARLIEST of the open windows, each resolved through the same choke point as the
-- figure it withdraws. The callback RECOMPUTES rather than blanking, so waking early
-- costs one redraw and re-arms, while waking late leaves a closed source's figure on
-- screen.
--
-- NO COLLECTOR DEPENDENCY. The container reads are Containers.lua's (`numSlots`,
-- `slotItem`), never Inventory.lua's: every TOC ships Inventory.lua, but it is an
-- upload collector, and a build whose copy did not load would reach this code with
-- none of its symbols in memory. Containers.lua is not a collector — it is the shared
-- container map, loaded ahead of this file in every TOC and pinned there by
-- test_containers — and the item tooltip reads its stack count through the same
-- `slotItem`, so the two price surfaces read a bag slot one way. This file carried a
-- private copy of that shim until the tooltip needed it too (owner 2026-09-25).
--
-- ONE LINE, and only while the bag UI is actually on screen. NO IDLE TICKER: the
-- total is recomputed when a bag frame is shown or hidden, when the client says the
-- bags settled (BAG_UPDATE_DELAYED), when the player flips `/bbb bags`, when their own
-- sweep changes the scan-fresh snapshot (`OnScanSnapshotChanged`), and once more
-- at the surface's own deadline. That last one is a SINGLE scheduled
-- callback per draw rather than a poll — `C_Timer.After(deadline - now)` — so a
-- client with nothing drawn runs nothing at all, which is the property the "no
-- ticker" rule was protecting. The throttled OnUpdate below it is the fallback for a
-- client that publishes no C_Timer, and it is installed only while the line is shown.

local ADDON_NAME, BBB = ...

-- ── Bound and never-listable items: the COUNT, not the TOTAL ───────────────
--
-- TWO DIFFERENT QUESTIONS, and since the owner's direction of 2026-09-25 they get
-- two different answers.
--
-- THE TOTAL still prices a bound copy of a listed item, the decision this file made
-- when it first shipped and still makes: the delivered index only carries items an
-- auction house lists, so a soulbound copy of one is priced at what the player would
-- otherwise have paid for it — a substitution value, the honest reading of "what is
-- in my bags worth".
--
-- THE UNPRICED COUNT no longer counts an item that could never have a price. A
-- hearthstone, a quest item, a soulbound drop, a mage's conjured water: "(4 items
-- unpriced)" was naming those as gaps in the market data when no auction house lists
-- them at all. So an item that NO source priced is left out of the count, and out of
-- the carried figure the "no prices for N items" line states, when every stack of it
-- is POSITIVELY known never to be listable:
--
--   * the slot says `isBound == true` — the ContainerItemInfo struct carries it,
--     non-nilable, on every supported client (Containers.slotItem); or
--   * the item's own bind type binds every copy on arrival: OnAcquire (1), Quest (4),
--     ToWoWAccount (7) or ToBnetAccount (8) — Enum.ItemBind on every client's
--     generated docs. Read off GetItemInfo's fourteenth return, which answers nothing
--     for an item the client has not cached; or
--   * the item is CONJURED, which the client refuses to list on every flavor
--     (ERR_AUCTION_CONJURED_ITEM) and states on the item's own tooltip as the
--     localized ITEM_CONJURED line ("Conjured Item"). No client publishes a getter
--     for it (ItemDocumentation has IsBound and nothing like IsConjured), so the
--     line is read: through C_TooltipInfo.GetBagItem where the client publishes it
--     (Retail, WoW Forever), and through a private, never-shown GameTooltip filled
--     with SetBagItem where it does not (Classic Era's C_TooltipInfo has no
--     functions at all). Once per item per session (`conjuredMemo`), and only for an
--     item nothing priced that the two cheaper signals did not already exclude.
--
-- EVERY UNKNOWN FAILS TOWARD COUNTING, the opposite of Inventory.lua's upload rule,
-- and deliberately: here the harmful direction is hiding. A slot that cannot say
-- (`isBound` nil, from a client old enough to lack the eleventh positional return),
-- an uncached item, a bind type outside the four, a tooltip that cannot be read, and
-- any value that is not the exact boolean or number all count exactly as they did
-- before. What is NOT used: the Questitem item CLASS (12), because the auction houses
-- list it — Retail's, Forever's and Classic's own category data carry a "Quest Items"
-- category (TBC onward) — so a BoE quest-class item is listable; Warbound-until-
-- equipped (9), whose listing rule is not documented; and a limited-duration item
-- (ERR_AUCTION_LIMITED_DURATION_ITEM), whose tooltip line is a countdown with no
-- fixed text to match — it still counts.
local NEVER_LISTED_BINDS = { [1] = true, [4] = true, [7] = true, [8] = true }

-- Does this item's own bind type rule out every listing? False for every way the
-- answer cannot be read. `C_Item` first, the bare global second: WoW Forever ships
-- none of Retail's deprecation shims, so the global is nil there (Names.lua's ladder).
local function bindNeverListed(itemId)
    local ns = _G.C_Item
    local getItemInfo = (type(ns) == "table" and ns.GetItemInfo) or _G.GetItemInfo
    if type(getItemInfo) ~= "function" then return false end
    -- name, link, quality, level, minLevel, type, subType, stackCount, equipLoc,
    -- texture, sellPrice, classID, subclassID, bindType
    local ok, name, _, _, _, _, _, _, _, _, _, _, _, _, bindType = pcall(getItemInfo, itemId)
    if not ok or type(name) ~= "string" or type(bindType) ~= "number" then return false end
    return NEVER_LISTED_BINDS[bindType] == true
end

-- ── Conjured: the item's own tooltip line ───────────────────────────────────

-- Item id -> true (conjured) or false (read, and not), for the whole session: the
-- flag belongs to the item, so one read answers every stack and every later walk. An
-- unreadable tooltip is never stored, so it is asked again next walk. Bounded, because
-- a table keyed by what the client hands back must be; past the cap an item is simply
-- read once per walk (the walk's own memo still holds).
local conjuredMemo = {}
local conjuredMemoSize = 0
local MAX_CONJURED_MEMO = 4096
-- No item tooltip is this long; a hooked NumLines claiming more is not walked further.
local MAX_TOOLTIP_LINES = 64
-- The private tooltip. Named, because GameTooltipTemplate names its line font strings
-- after the frame (`<name>TextLeft<n>`), and `^BootyBayBroker` like every other
-- global this addon creates. nil until first needed; false once building it failed.
local SCAN_TOOLTIP_NAME = "BootyBayBrokerBagScanTooltip"
local scanTooltip = nil

-- A string that may be read, or nil. Patch 12 can hand a secret value to tainted code,
-- and comparing one raises — the rule Tooltip.lua's readableString states.
local function readableText(value)
    local isSecret = rawget(_G, "issecretvalue")
    if type(isSecret) == "function" then
        local ok, secret = pcall(isSecret, value)
        if not ok or secret then return nil end
    end
    if type(value) ~= "string" then return nil end
    return value
end

-- Is `marker` among `texts(i)` for i in 1..count? True, false, or nil when line 1 (the
-- item's name) is not there to prove the tooltip was actually filled.
local function linesCarry(count, marker, textAt, source)
    count = tonumber(count)
    if not count or count ~= count or count < 1 then return nil end
    if count > MAX_TOOLTIP_LINES then count = MAX_TOOLTIP_LINES end
    local first = readableText(textAt(source, 1))
    if not first or first == "" then return nil end
    for i = 1, math.floor(count) do
        if readableText(textAt(source, i)) == marker then return true end
    end
    return false
end

-- Line i's left text in a C_TooltipInfo data table.
local function dataLineText(lines, i)
    local line = rawget(lines, i)
    if type(line) ~= "table" then return nil end
    return rawget(line, "leftText")
end

-- Line i's left text on the private tooltip.
local function scanLineText(_, i)
    local fontString = rawget(_G, SCAN_TOOLTIP_NAME .. "TextLeft" .. i)
    if type(fontString) ~= "table" or type(fontString.GetText) ~= "function" then return nil end
    local ok, text = pcall(fontString.GetText, fontString)
    if not ok then return nil end
    return text
end

-- The private tooltip, built on first use. THE CLIENT'S OWN GameTooltip IS THE PROBE:
-- a client whose shared tooltip cannot fill from a bag slot gets no frame built for a
-- read that could not work.
local function privateTooltip()
    if scanTooltip ~= nil then return scanTooltip or nil end
    scanTooltip = false
    local shared = rawget(_G, "GameTooltip")
    if type(shared) ~= "table" or type(shared.SetBagItem) ~= "function" then return nil end
    local create = rawget(_G, "CreateFrame")
    if type(create) ~= "function" then return nil end
    local ok, tip = pcall(create, "GameTooltip", SCAN_TOOLTIP_NAME, nil, "GameTooltipTemplate")
    if not ok or type(tip) ~= "table" then return nil end
    scanTooltip = tip
    return tip
end

-- True, false, or nil (unreadable) for the item in (bag, slot).
local function readConjured(bag, slot)
    local marker = readableText(rawget(_G, "ITEM_CONJURED"))
    if not marker or marker == "" then return nil end
    local ns = rawget(_G, "C_TooltipInfo")
    local getBagItem = type(ns) == "table" and ns.GetBagItem or nil
    if type(getBagItem) == "function" then
        local ok, data = pcall(getBagItem, bag, slot)
        if not ok or type(data) ~= "table" then return nil end
        local lines = rawget(data, "lines")
        if type(lines) ~= "table" then return nil end
        return linesCarry(#lines, marker, dataLineText, lines)
    end
    local tip = privateTooltip()
    if not tip then return nil end
    if type(tip.SetOwner) ~= "function" or type(tip.SetBagItem) ~= "function"
        or type(tip.NumLines) ~= "function" then
        return nil
    end
    local anchor = rawget(_G, "WorldFrame") or rawget(_G, "UIParent")
    if not pcall(tip.SetOwner, tip, anchor, "ANCHOR_NONE") then return nil end
    if type(tip.ClearLines) == "function" then pcall(tip.ClearLines, tip) end
    local answer = nil
    if pcall(tip.SetBagItem, tip, bag, slot) then
        local okCount, count = pcall(tip.NumLines, tip)
        if okCount then answer = linesCarry(count, marker, scanLineText, nil) end
    end
    if type(tip.Hide) == "function" then pcall(tip.Hide, tip) end
    return answer
end

local function isConjured(itemId, bag, slot)
    local known = conjuredMemo[itemId]
    if known ~= nil then return known end
    -- A row with no slot (an item counted off a snapshot rather than read off a bag)
    -- has no tooltip to read, which is the unreadable answer: unknown, so it counts.
    if type(bag) ~= "number" or type(slot) ~= "number" then return false end
    local answer = readConjured(bag, slot)
    if answer ~= nil and conjuredMemoSize < MAX_CONJURED_MEMO then
        conjuredMemo[itemId] = answer
        conjuredMemoSize = conjuredMemoSize + 1
    end
    return answer == true
end

-- Is this stack positively never listable? `memo` holds the item-level answer for
-- the walk in progress, so an item with twenty bound stacks asks the client once.
-- The item-level half is the bind type first, then the conjured line, read off this
-- stack's own slot.
local function neverListable(isBound, itemId, memo, bag, slot)
    if isBound == true then return true end
    local known = memo[itemId]
    if known == nil then
        known = bindNeverListed(itemId) or isConjured(itemId, bag, slot)
        memo[itemId] = known
    end
    return known
end

--- Is the stack in (bag, slot) POSITIVELY never listable on any auction house? The
--- rule above, published for the in-game menus (owner 2026-09-25): the post list
--- leaves out what the house would refuse, and a value total counts only what the
--- market could hold. `memo` is the caller's per-walk table (item id -> the
--- item-level answer), so twenty bound stacks of one item ask the client once; a
--- caller with no walk passes nothing and pays one read. `bag` and `slot` may be nil
--- for a counted row with no slot behind it, which reads the bind type alone.
---
--- TRUE ONLY ON A POSITIVE READING — every unknown answers false, the direction this
--- file's header argues for: hiding a listable item is the harmful error.
function BBB:SlotNeverListable(bag, slot, itemId, isBound, memo)
    local id = tonumber(itemId)
    if not id then return false end
    if type(memo) ~= "table" then memo = {} end
    local ok, answer = pcall(neverListable, isBound, id, memo, bag, slot)
    return ok and answer == true
end

-- Ceilings on what the CLIENT is allowed to claim, so a corrupt or hooked global
-- cannot turn a bag walk into a hang or a nonsense figure. None of the three is
-- reachable on a shipping client: no flavor equips more than four bag slots, no
-- container has more than 36 slots, and no stack exceeds 1000 — each bound sits
-- several times clear of the real limit, so a future patch widens INTO the headroom
-- rather than through the guard.
--
-- NUM_BAG_SLOTS and NUM_REAGENTBAG_SLOTS are ordinary globals any addon in the
-- client can assign, and `for i = 1, 1e9` is not a slow loop, it is a frozen client
-- — on a code path the player reaches by pressing B.
local MAX_BAG_SLOTS = 20
local MAX_CONTAINER_SLOTS = 400
local MAX_STACK = 10000
-- The widest container id any supported client publishes is retail's account-bank
-- tab 16; -1 is the Classic main bank (retail's keyring). Nothing this file reads is
-- outside 0..16, and the bound exists only so a poisoned `Enum.BagIndex` cannot put a
-- non-index into the walk list.
local MAX_CONTAINER_INDEX = 32
-- Retail's published reagent-bag id, and the fallback when the client's own enum
-- cannot be trusted. Hardcoding it here is the LESSER duplication: the alternative is
-- dropping the container entirely, which on a crafter's retail client silently omits
-- most of what their bags are worth.
local REAGENT_BAG_INDEX = 5

-- Carried containers: backpack (0), the equipped bag slots, and the reagent bag when
-- this client has one. Derived arithmetically so a reagent bag shifts nothing.
--
-- CARRIED ONLY. The bank, the reagent bank, the warband/account tabs and the keyring
-- are all excluded, and the exclusion is the point of the line rather than an
-- oversight: this figure answers "what am I carrying", it is drawn on the bag
-- window, and the bank is not readable outside a bank session anyway — a total that
-- silently grew by the bank's contents while the player stood at a banker, then
-- shrank when they walked away, would read as a bug in the addon.
local function bagsToScan()
    local bags = { 0 }
    local numBagSlots = tonumber(_G.NUM_BAG_SLOTS) or 4
    if numBagSlots ~= numBagSlots or numBagSlots < 0 or numBagSlots > MAX_BAG_SLOTS then
        numBagSlots = 4
    end
    for i = 1, math.floor(numBagSlots) do bags[#bags + 1] = i end
    local numReagent = tonumber(_G.NUM_REAGENTBAG_SLOTS)
    if numReagent and numReagent == numReagent and numReagent > 0 then
        -- THE ENUM IS VALIDATED LIKE EVERY OTHER CLIENT CLAIM, and it was the one
        -- read here that was not. `Enum.BagIndex.ReagentBag` is an ordinary global
        -- reachable by any addon in the chain, and a non-numeric value appended here
        -- reaches `Containers.numSlots` as a container id — where `C_Container` raises
        -- and the whole total is lost, rather than one container. Every other hostile
        -- value in this file costs exactly its own slot; this one cost the line.
        -- (Inventory.lua validates the same read through Containers.containerIndex;
        -- this walk states its ceiling inline, as it did before it read slots through
        -- Containers.lua.)
        -- The NAMESPACE's type as well as the value's. `tonumber` scrubs what the
        -- enum published; it cannot scrub the namespace it was read from, and
        -- `_G.Enum and _G.Enum.BagIndex` reaches the index for every truthy value.
        -- Inventory.lua's twin walk states the same rule.
        local enum = _G.Enum
        local bagIndex = type(enum) == "table" and enum.BagIndex or nil
        local published = type(bagIndex) == "table" and tonumber(bagIndex.ReagentBag) or nil
        local reagentBag = REAGENT_BAG_INDEX
        if published and published == published and published == math.floor(published)
            and published >= 0 and published <= MAX_CONTAINER_INDEX then
            reagentBag = published
        end
        bags[#bags + 1] = reagentBag
    end
    return bags
end

-- How many of this item the slot holds, or nil when the client's answer is not a
-- count. The NaN test runs BEFORE math.floor on purpose: `math.floor(0/0)` is NaN on
-- the 5.1-family VMs this project runs, and every comparison against a NaN is false,
-- so both bounds below would pass it straight through into the multiplication.
local function stackOf(count)
    local n = tonumber(count)
    if not n or n ~= n then return nil end
    n = math.floor(n)
    if n < 1 or n > MAX_STACK then return nil end
    return n
end

-- WHAT ONE OF AN ITEM IS WORTH is no longer decided here. It is the owner's value
-- rule (2026-09-25: "value should go off current cheapest min buyout") — the
-- arbitrated min buyout above zero, else the delivered market value above zero, else
-- nothing — and since the in-game menus value held items too, it lives in Bridge.lua
-- as `BBB:ItemUnitValue`, where every surface reads it. This file carried it as
-- `unitPrice` until then; the rule and its arguments moved with it:
--
--   * BUYOUT FIRST, the tooltip's own emphasis, so the bag line and the tooltip lead
--     with the same figure and fall back to the same one — a value means what the
--     stack would fetch now, which is the cheapest live listing, and the market value
--     stays as the fallback so an item with no current listing is still valued rather
--     than counted unpriced;
--   * ABOVE ZERO, both figures: a zero passes the money validator and 0 is truthy in
--     Lua, but a zero is no more a price than an absent cell is (PR #491 review);
--   * THE BUYOUT ARRIVES ARBITRATED between the delivered chunk and the player's own
--     banked sweep, already validated to copper, from the one `GetPriceRow` the value
--     read makes per stack (Bridge.arbitrateBuyout) — which is what makes this
--     surface and the item tooltip structurally incapable of disagreeing about one
--     item. The MARKET half stays delivered-only: a single sweep observes one instant
--     and cannot honestly produce an aggregate.

-- The largest count one VALUED ROW may carry. A bag slot is held to MAX_STACK by the
-- walk below; a row handed to `ValueItemCounts` may be a TOTAL (a bank's worth of one
-- item, an alt's snapshot), so its bound is wider — and still a bound, because a
-- count arrives off a client read or a SavedVariables cell and multiplies a price.
local MAX_VALUED_COUNT = 10000000

-- An item id a valued row may carry: a positive whole number inside the client's
-- 32-bit id space. `tonumber` hands back `0/0` and `1/0` as truthy numbers, and a NaN
-- key raises "table index is NaN" on the tally's first write — inside the walk's
-- pcall, where it would blank the WHOLE total rather than skip one cell. Rows reach
-- `ValueItemCounts` from SavedVariables snapshots as well as live reads, so one bad
-- cell is skipped like a slot holding nothing.
local MAX_VALUED_ITEM_ID = 2 ^ 31 - 1

local function valuedItemId(value)
    local id = tonumber(value)
    if not id or id ~= id or id < 1 or id > MAX_VALUED_ITEM_ID or id ~= math.floor(id) then
        return nil
    end
    return id
end

-- ── The valuation walk, published (F5 of the local-first overhaul) ──────────
--
-- The bag line's total and the in-game menus' held-item values are ONE computation,
-- and it is kept as one: a running tally a caller feeds one counted row at a time,
-- which this file's own bag walk feeds slot by slot (so the order of client reads is
-- the order it always was) and `BBB:ValueItemCounts` feeds from a list.

local function newTally()
    return {
        total = 0,
        -- Item id -> true, for every carried item and for every one that priced.
        -- Bounded by the rows the caller hands in, like everything the walk touches.
        carried = {}, priced = {},
        carriedItems = 0, pricedItems = 0,
        -- Item id -> the item-level half of neverListable, asked once per item.
        bindMemo = {},
        -- Which sources were open at the FIRST valued row, so a source closing part
        -- way through can be told from one that was never in this total. Nil until
        -- that row.
        openSources = nil,
    }
end

-- Add one counted row to the tally, or answer false when the WHOLE total must be
-- refused.
--
-- THE WINDOW IS RE-ASKED ON EVERY ROW, and the bucket is deliberately never held
-- across the walk. The value read answers its open-source flags whenever a source is
-- OPEN, whether or not the item is in it, which is what separates "no window" from
-- "this item is not priced" — so a window that closes mid-walk is caught at the very
-- next row and REFUSES THE WHOLE TOTAL rather than rendering a figure that is short by
-- however many rows were left. Holding the bucket would have been cheaper and would
-- have made this file the one price surface that decides expiry for itself.
--
-- EACH SOURCE THAT WAS OPEN MUST STILL BE OPEN. Refusing only when BOTH have closed is
-- not the same rule and is not enough: with a scan window open, a delivered window
-- lapsing between two rows leaves the earlier rows priced from the delivery (its
-- buyout where that was the newer reading, its market value where nothing listed the
-- item) and the later ones from the scan buyout — a figure that is wrong about no
-- single item and wrong about the bag, which is exactly what refusing the whole total
-- exists to prevent. Measured before this rule was restored, under the market-first
-- value of the day: 13500 + 11800 rendered where the contract says nil. Under the
-- buyout-first value (owner 2026-09-25) the same lapse mixes a delivered 7777 with the
-- sweep's 11800 (test_scan_prices). The comparison is against what the FIRST row
-- found, not against a constant: a source that was already closed when the walk began
-- is simply not part of this total, and requiring it would refuse every ordinary
-- scan-only or delivery-only bag.
--
-- THE UNIT IS THE DISTINCT ITEM, not the row and never the unit count. A price
-- belongs to an item id: every stack of one item is one lookup with one answer, so a
-- row count would name one missing price once per stack, and six stacks of one
-- unlisted item would read as six. An item is priced when any of its rows priced,
-- and within one walk all of them answer alike — the arbitration reads only the item
-- id and the open sources, and a source closing part-way refuses the total.
--
-- AN ITEM NOTHING COULD EVER PRICE IS NOT CARRIED, for the counts (owner 2026-09-25;
-- `neverListable` above). A priced item always counts as carried, bound or not,
-- because its figure is in the total. An unpriced one counts unless EVERY stack of it
-- is positively never listable — one tradeable copy beside a bound one is a listing
-- the market data could have held.
local function tallyRow(addon, tally, itemId, count, isBound, bag, slot)
    local unit, _, quote = addon:ItemUnitValue(itemId)
    if not quote then return false end
    local open = tally.openSources
    if open == nil then
        tally.openSources = { delivered = quote.deliveredOpen, scanned = quote.scanOpen,
            peer = quote.peerOpen }
    elseif (open.delivered and not quote.deliveredOpen)
        or (open.scanned and not quote.scanOpen)
        or (open.peer and not quote.peerOpen)
    then
        return false
    end
    -- A ZERO unit is no price either (the value read already refuses one; restated
    -- here because this is the line that adds to the total), and counting it would
    -- add nothing to the figure while taking the item out of the unpriced count.
    local counts
    if type(unit) == "number" and unit > 0 then
        tally.total = tally.total + unit * count
        if not tally.priced[itemId] then
            tally.priced[itemId] = true
            tally.pricedItems = tally.pricedItems + 1
        end
        counts = true
    else
        counts = not neverListable(isBound, itemId, tally.bindMemo, bag, slot)
    end
    if counts and not tally.carried[itemId] then
        tally.carried[itemId] = true
        tally.carriedItems = tally.carriedItems + 1
    end
    return true
end

-- The three answers every valuation gives: the total in copper, how many of the
-- counted ITEMS no open source could price, and how many were counted.
local function tallyResult(tally)
    return tally.total, tally.carriedItems - tally.pricedItems, tally.carriedItems
end

-- Is this client able to value anything at all? The same callability posture the
-- walk always took over the accessors it reads: a namespace field that is missing or
-- clobbered costs the figure, never a raise out of a frame script.
local function canValue(addon)
    return type(addon.ItemUnitValue) == "function"
        and type(addon.GetPriceRow) == "function"
        and type(addon.FormatMoney) == "function"
end

--- Value a list of counted rows, each `{ itemId = n, count = n, isBound = bool?,
--- bag = n?, slot = n? }`: answers `total, unpriced, counted` — the total in copper,
--- how many of the distinct counted items no open source priced, and how many
--- distinct items were counted — or nil when there is nothing to state: no source is
--- open, or a source that was open at the first row had closed by a later one (the
--- whole total is refused rather than mixed).
---
--- Rows need not be one slot each. A row may be a total (a bank's worth, a character
--- snapshot) up to MAX_VALUED_COUNT; `bag` and `slot` are read only to recognise a
--- conjured item by its tooltip line, and a row without them is judged on its bind
--- type alone. A row whose id or count is not readable is skipped, as a bag slot
--- holding nothing is: the id must be a positive whole number (`valuedItemId`) and
--- the count a whole one from 1 to MAX_VALUED_COUNT.
---
--- TOTAL BY CONSTRUCTION: it reads client APIs and SavedVariables cells, and a raise
--- anywhere answers nil. This is the bag line's own computation (`BagValueText`), so
--- a menu showing the same items cannot disagree with the bag line about them.
function BBB:ValueItemCounts(counts)
    if type(counts) ~= "table" or not canValue(self) then return nil end
    local ok, total, unpriced, counted = pcall(function()
        local tally = newTally()
        for _, row in ipairs(counts) do
            if type(row) == "table" then
                local itemId = valuedItemId(row.itemId)
                local count = tonumber(row.count)
                if itemId and count and count == count then
                    count = math.floor(count)
                    if count >= 1 and count <= MAX_VALUED_COUNT then
                        if not tallyRow(self, tally, itemId, count, row.isBound,
                            row.bag, row.slot) then
                            return nil
                        end
                    end
                end
            end
        end
        return tallyResult(tally)
    end)
    if not ok or type(total) ~= "number" then return nil end
    return total, unpriced, counted
end

-- The whole carried total, in copper, then how many of the carried ITEMS no open
-- source could price and how many were carried — or nil when there is nothing to
-- state because no source is open at all. The bag walk feeds the published tally one
-- slot at a time, reading each slot and valuing it before the next, exactly as it did
-- before the tally was published.
--
-- That same separation is what the two counts are made of (owner decision
-- 2026-09-23, issue #360 item 2). A slot whose read found no open source ends the
-- walk in nil — the silence `/bbb status` explains — so every item that reaches the
-- counts was asked while a source was live for this realm, and an item counted as
-- unpriced is one that source does not price. An empty bag answers 0 of 0, and a bag
-- of nothing else but what no auction house lists (a hearthstone alone) carries 0
-- items and draws no line.
local function carriedValue(addon)
    if not canValue(addon) then return nil end
    -- The slot reads (Containers.lua), resolved at CALL time and type-tested like the
    -- accessors above: a namespace that is missing or clobbered costs the line.
    local containers = addon.Containers
    if type(containers) ~= "table" then return nil end
    local numSlots, slotItem = containers.numSlots, containers.slotItem
    if type(numSlots) ~= "function" or type(slotItem) ~= "function" then return nil end
    local tally = newTally()
    for _, bag in ipairs(bagsToScan()) do
        local slots = tonumber(numSlots(bag)) or 0
        if slots ~= slots or slots < 0 then slots = 0 end
        if slots > MAX_CONTAINER_SLOTS then slots = MAX_CONTAINER_SLOTS end
        for slot = 1, math.floor(slots) do
            local rawId, rawCount, isBound = slotItem(bag, slot)
            local itemId = tonumber(rawId)
            local stack = itemId and stackOf(rawCount)
            if itemId and stack then
                if not tallyRow(addon, tally, itemId, stack, isBound, bag, slot) then
                    return nil
                end
            end
        end
    end
    return tallyResult(tally)
end

-- Money rendering lives in Bridge.lua as `BBB:FormatMoneyIcons` — validated by
-- FormatMoney, icons this addon builds itself (never `GetCoinTextureString`, whose
-- zero-dropping is the D2b missing-copper bug), copper always rendered. This file
-- carried a deliberate second copy of that rule during parallel development, because
-- Tooltip.lua's was a file-local in a file this lane did not own; the hoist its
-- comment promised happened at integration, and the rule's full statement moved to
-- Bridge with it.

-- Is the player's bag line switched on? A plain boolean, and `false` for every way
-- the preference cannot be read.
--
-- The read goes through Bridge:ProfileTable for the reason Tooltip.lua's
-- `tooltipLineEnabled` states at length: `BBB.db.profile` is a read that can RAISE,
-- because AceDB layers the defaults over whatever the saved file holds and a
-- hand-edited or partially recovered `profile` scalar throws while the section is
-- being evaluated — one call before any value exists to type-check. ProfileTable
-- contains the section read and the `[name]` index; `.enabled` is one dereference
-- further in than any shared helper can reach, which is why the CALL is contained
-- rather than this function's first step.
--
-- Returns a BOOLEAN rather than the table, so a pcall that fails cannot hand the
-- caller a truthy error object (a chunk is free to `error({enabled = true})`).
local function bagLineEnabled(addon)
    local preference = addon.ProfileTable and addon:ProfileTable("bags")
    if not preference then return false end
    return preference.enabled and true or false
end

-- The line's two registers, inside the string: the label keeps the font's gold, the
-- money figure is white, as a tooltip's figures are, and a count or a no-price
-- sentence is the palette's secondary grey, so the figure is the one thing that reads
-- as a value. The words carry every state; the colours only rank them.
local bagInk = {}

function bagInk.figure(text)
    return "|cffffffff" .. text .. "|r"
end

function bagInk.note(text)
    if type(BBB.PaletteText) == "function" then
        return BBB.PaletteText("token", "text.mid", "b9b4a8", text)
    end
    return "|cffb9b4a8" .. text .. "|r"
end

-- The same line for the row INSIDE the backpack: the label, the figure and the
-- unpriced count each on a line of their own (`|n`). That row wraps at 154 px on the
-- separate backpack (163 on Classic's strip), narrower than the one-line form, and a
-- word wrap broke the figure itself — "48g 20s 0" above, the copper coin below. With
-- the three parts stacked every money figure stays whole on its own line. `figure`
-- goes where BAG_TOTAL_LABEL's "%s" is, after a break; the space before the break is
-- dropped. `figure` and `count` arrive coloured and trimmed.
--
-- `count` may also ride the figure's own line (the short form, `layoutFooter` picks
-- it where both of its lines fit): pass it as `sameLine`.
local function stackedLine(figure, count, sameLine)
    local text = BBB.FormatLabel("BAG_TOTAL_LABEL", "BootyBayBroker · bag value: %s",
        "|n" .. figure)
    text = text:gsub("[ \t]+|n", "|n")
    if sameLine then
        text = text .. sameLine
    elseif count then
        text = text .. "|n" .. count
    end
    return text
end

-- The rendered line, or nil when there is nothing this client may say. A SECOND
-- return is the same line stacked for the row inside the backpack (stackedLine); the
-- one-line form is the one the line hangs beneath a bag with. A THIRD, where there is
-- an unpriced count, is the short two-line form: the label, then the figure and a
-- short count on one line ("48g 20s 0c · 3 unpriced"). Inside a window the row takes
-- the first of the one-line, short and stacked forms whose every line fits it
-- (`footerForm`), so the merged bag shows one line and the backpack two where the
-- figure fits. A row narrower than the label itself draws the short or stacked form
-- with the label broken after the brand (`brandBroken`).
--
-- TOTAL BY CONSTRUCTION. The container walk reads client APIs any addon in the chain
-- may have hooked, and this is called from frame scripts the client runs with errors
-- hidden by default — a raise there stops the bag window being decorated with no
-- error, no chat line and no way for the player to tell. The pcall is what makes the
-- public method safe to call from anywhere, tests included.
--
-- PUBLIC, and the only entry point this file publishes: the frame plumbing below is
-- file-local, so nothing outside can reach a figure except through the gates here.
function BBB:BagValueText()
    -- KILL SWITCH (Constants.lua). Read at CALL time, never captured at load, so a
    -- client that throws it stops drawing on the next refresh. It grants nothing —
    -- the walk below answers nil unless the desktop delivered this realm's prices
    -- under a window that is still open.
    --
    -- It also stands in front of every cross-file call this function makes, which is
    -- what lets the rest of them be read bare: the flag lives in Constants.lua, the
    -- first file in every TOC, so an addon whose Constants.lua did not load reads
    -- nil here and returns before anything else is asked for.
    if not BBB.IN_GAME_PRICE_DELIVERY_ENABLED then return nil end
    -- The player's own switch, resolved whole inside one containment. Every refusal
    -- it can make means one thing: the preference standing in front of this line is
    -- unreadable, so the line fails closed.
    local readable, enabled = pcall(bagLineEnabled, self)
    if not (readable and enabled) then return nil end
    -- NO OPEN SOURCE, NO LINE: the walk answers nil, and the silence is deliberate —
    -- `/bbb status` is the surface that explains a closed window, and a bag line
    -- saying so would be a second report of it drawn on every bag open.
    local ok, total, unpriced, carried = pcall(carriedValue, self)
    if not ok or type(total) ~= "number" or total ~= total then return nil end
    if type(unpriced) ~= "number" or type(carried) ~= "number" then return nil end
    -- Nothing carried, nothing to say: an empty bag has no figure and no count, and
    -- neither has a bag holding only what no auction house lists (carriedValue).
    if carried < 1 then return nil end
    -- A SOURCE IS OPEN AND IT PRICES NONE OF THIS (owner decision 2026-09-23, issue
    -- #360 item 2). The line used to vanish here exactly as it does with no window at
    -- all, so a player inside an open window saw no line and no reason. It names the
    -- count instead of a figure, under the line's usual label; a zero figure would be
    -- a claim about the market rather than about the bag.
    --
    -- COUNTED IN BOTH FORMS, the singular included. `carried` counts only what an
    -- auction house could list (carriedValue), so it can be 1 in a bag of many items:
    -- "no price for this item" pointed at nothing there, and "these N items" named a
    -- subset of the bag as if it were the bag.
    if unpriced >= carried then
        local none
        if carried == 1 then
            none = BBB.FormatLabel("BAG_NONE_PRICED_ONE", "no price for %d item", carried)
        else
            none = BBB.FormatLabel("BAG_NONE_PRICED_MANY", "no prices for %d items", carried)
        end
        -- Grey, not the figure's white: it stands where a value would and is not one.
        none = bagInk.note(none)
        return BBB.FormatLabel("BAG_TOTAL_LABEL", "BootyBayBroker · bag value: %s", none),
            stackedLine(none)
    end
    -- The same callability posture carriedValue takes with GetPriceRow and
    -- FormatMoney: `FormatMoneyIcons` is a namespace field, this runs from frame
    -- scripts with errors hidden, and a clobbered field must cost the line, not
    -- raise silently mid-decorate.
    if type(self.FormatMoneyIcons) ~= "function" then return nil end
    local text = self:FormatMoneyIcons(total)
    if not text then return nil end
    text = bagInk.figure(text)
    local line = BBB.FormatLabel("BAG_TOTAL_LABEL", "BootyBayBroker · bag value: %s", text)
    -- A complete subtotal needs no qualification. An incomplete one does: without
    -- this suffix, one priced item beside twenty absent ones reads as the value of
    -- the whole bag. The count discloses only aggregate local coverage — never names,
    -- item ids or market rows — and stays behind the same open-window walk above.
    local count
    if unpriced == 1 then
        count = BBB.FormatLabel("BAG_UNPRICED_ONE", " (%d item unpriced)", unpriced)
    elseif unpriced > 1 then
        count = BBB.FormatLabel("BAG_UNPRICED_MANY", " (%d items unpriced)", unpriced)
    end
    if not count then return line, stackedLine(text) end
    -- The joining space stays outside the colour, so a translation's own spacing is
    -- kept and the escape wraps the words alone.
    local gap, words = count:match("^(%s*)(.-)$")
    line = line .. gap .. bagInk.note(words)
    local short = bagInk.note(BBB.FormatLabel("BAG_UNPRICED_SHORT", " · %d unpriced", unpriced))
    return line, stackedLine(text, bagInk.note(words)), stackedLine(text, nil, short)
end

-- ── The line itself ─────────────────────────────────────────────────────────

-- CreateFrame publishes a named frame as a global, which is the whole reason this
-- name matters: run.lua's cross-suite frame sweep tolerates exactly `^BootyBayBroker`
-- and `^AuctionFrame[A-Z]`, so a frame named anything else leaks into every later
-- test file under the shuffled order with nothing to catch it.
local FRAME_NAME = "BootyBayBrokerBagValue"

local line = nil     -- our frame, once built; nil while it has not been
local built = false  -- one build attempt per session, whatever its outcome
local refresh        -- forward declaration: the OnEvent script closes over it
local hookLayoutGlobals  -- and so does its ADDON_LOADED arm (`onLineEvent`)

-- How many pooled container frames a client can have, and the number to assume when
-- it does not publish its own count. The Classic clients ship `NUM_CONTAINER_FRAMES =
-- 13`; Retail's is `NUM_TOTAL_BAG_FRAMES + 1` (live `Mainline/ContainerFrame.lua`), 6
-- today, so the default over-covers there and a frame that does not exist is simply
-- skipped. The ceiling exists for the same reason the bag ceilings above do — the
-- global is writable by any addon in the chain, and this one bounds a loop.
local CONTAINER_FRAMES_DEFAULT = 13
local MAX_CONTAINER_FRAMES = 32

-- How often the fallback tick re-asks, on a client that publishes no C_Timer. Coarse
-- on purpose: its only job is retracting a line whose window has closed, and thirty
-- seconds of slack on a three-hour window is the cheapest form of that promise. It is
-- installed only while the line is SHOWN (see `retract`).
local FALLBACK_TICK_SECONDS = 30

-- The ONE retraction this surface keeps pending: `{ deadline = <epoch>, live = <bool> }`
-- while a callback is queued, nil once it has run. C_Timer.After cannot be cancelled,
-- so arming one per draw left a callback pending per bag change until the deadline —
-- on Retail's 24-hour TTL, for the whole session (measured: 200 bag events, 205
-- pending closures). A redraw against the same or a later deadline keeps the pending
-- one instead; a hide STANDS IT DOWN (`live = false`) rather than orphaning it, so the
-- callback that comes due walks no bags, and the next draw stands it back up.
local retraction = nil

-- The figure this surface last walked, and the instant it walked it: the client's
-- frame clock (`GetTime`, which does not move within one frame) and the server clock.
-- OpenAllBags shows five pooled frames in one frame and each OnShow walked every slot
-- (measured: 5 walks, 400 price reads for 80 slots); a show or hide in the SAME
-- instant, while the line is up, re-anchors the figure it already has. Anything that
-- can change the figure walks again: a bag event, `/bbb bags`, a retraction, a later
-- frame, a hide.
local lastDraw = nil

local function containerFrameCount()
    local published = tonumber(_G.NUM_CONTAINER_FRAMES)
    if not published or published ~= published or published < 1 then
        return CONTAINER_FRAMES_DEFAULT
    end
    published = math.floor(published)
    if published > MAX_CONTAINER_FRAMES then return MAX_CONTAINER_FRAMES end
    return published
end

local function isShown(frame)
    if type(frame) ~= "table" or type(frame.IsShown) ~= "function" then return false end
    local ok, shown = pcall(frame.IsShown, frame)
    return ok and shown and true or false
end

-- Every frame this file will hook, in precedence order: retail's merged bag frame
-- first, then the pooled container frames by index.
local function anchorCandidates()
    local candidates = {}
    candidates[#candidates + 1] = _G.ContainerFrameCombinedBags
    for i = 1, containerFrameCount() do
        candidates[#candidates + 1] = _G["ContainerFrame" .. i]
    end
    return candidates
end

-- The bag id the client gives the backpack (Enum.BagIndex.Backpack, BACKPACK_CONTAINER).
-- A pooled frame holding it answers GetID() == 0 on every flavor, because both
-- families' ContainerFrame_GenerateFrame stamp the bag id onto the frame they fill:
-- Classic's `frame:SetID(id)`, Mainline's `frame:SetBagID(id)` → `self:SetID(id)`.
local BACKPACK_BAG_ID = 0

local function frameID(frame)
    if type(frame.GetID) ~= "function" then return nil end
    local ok, id = pcall(frame.GetID, frame)
    return ok and id or nil
end

-- Where the line belongs: the frame, and whether the line sits INSIDE it (true) or
-- hangs beneath it (false); nil when no bag window is on screen.
--
-- INSIDE THE WINDOW THAT SHOWS THE PLAYER'S MONEY (owner 2026-09-25: "moved up onto
-- the bottom of the actual bag"). That is the merged bag while it is shown — retail's
-- own bag window, which supersedes the pool — else the shown pooled frame holding the
-- BACKPACK, whichever index the pool gave it. Both keep the money row at their foot on
-- every flavor, and both are windows whose foot the client itself grows to fit a row
-- (`footerStyle` below). The other bags' windows have no such row: their item slots
-- are anchored to their own bottom edge.
--
-- THE FALLBACK: bag windows on screen but not the backpack's (a player who right-clicked
-- one bag icon). The line then hangs beneath the lowest-indexed of them, exactly as it
-- did before it moved inside, for the reason the rest of this comment gives.
--
-- POOLED, NOT BAG-BOUND, and this is the correction that matters most in this file.
-- `ContainerFrame1` is NOT "the backpack" on the five Classic flavors: Classic
-- FrameXML allocates container frames from a pool — `ToggleBag(id)` →
-- `ContainerFrame_OpenBag(id)` → `ContainerFrame_GenerateFrame(ContainerFrame_GetOpenFrame(), …)`,
-- where `GetOpenFrame` answers the first frame that is not currently shown. The
-- frame→bag binding is ALLOCATION ORDER, not bag id. So a player who right-clicks
-- bag 4 alone puts that bag in frame 1, and a player who then closes their backpack
-- leaves frames 2..5 on screen with frame 1 hidden. Anchoring to frame 1 alone got
-- both cases wrong: the second one hid the line while four bag windows were still
-- open.
--
-- THE RULE: the merged frame when it exists AND is shown (retail's own bag window,
-- which supersedes the pool), else the LOWEST-INDEXED SHOWN container frame. Lowest
-- index is not arbitrary — Classic's `ContainerFrame_SetPosition` lays the cluster out
-- from index 1 at the bottom-right, so the lowest shown frame is the bottom of the
-- stack, which is where a line that hangs beneath the bags belongs.
--
-- Re-asked on every draw, because the answer changes while the player is logged in:
-- retail's merged bag is a setting they can flip without reloading, and the pool
-- reshuffles every time a bag is opened or closed. No shown frame — the ordinary
-- state of a player who simply has their bags closed — anchors nothing and draws
-- nothing.
local function bagAnchor()
    local combined = _G.ContainerFrameCombinedBags
    if isShown(combined) then return combined, true end
    local lowest
    for i = 1, containerFrameCount() do
        local frame = _G["ContainerFrame" .. i]
        if isShown(frame) then
            if frameID(frame) == BACKPACK_BAG_ID then return frame, true end
            lowest = lowest or frame
        end
    end
    return lowest, false
end

-- ── Room at the foot of the bag window ──────────────────────────────────────
--
-- The line sits INSIDE the bag window's border, in a row of its own under the money
-- row, and the window is made taller by that row. Nothing of Blizzard's is drawn over
-- and nothing of Blizzard's is covered; the rest of the window keeps its layout.
--
-- IT DOES WHAT THE CLIENT ALREADY DOES FOR THE CURRENCY ROW, on each family. Both
-- anchor a bag window by its BOTTOMRIGHT (UpdateContainerFrameAnchors), so a taller
-- window grows UPWARD, and what is anchored to its TOP rises with it:
--
--   * Mainline and Forever (Blizzard_UIPanels_Game/Mainline/ContainerFrame.lua). The
--     frame is a nine-slice panel (PortraitFrameFlatTemplate), so its border grows
--     with it. Its foot is a stack anchored to the BOTTOM edge:
--     ContainerFrameTokenWatcherMixin:UpdateCurrencyFrames puts the tracked-currency
--     row at (8, 8)/(-8, 8) and the money row 3 above it, or the money row at (8, 8)
--     when no currency is tracked; the item slots hang from the money row
--     (GetInitialItemAnchor); and CalculateExtraHeight adds the currency row's height
--     to the frame's. The line takes the (8, 8) slot, and the bottom of that stack
--     moves up by the line's row: the client's own arithmetic, one row deeper.
--   * Classic, TBC and MoP Classic (Blizzard_UIPanels_Game/Classic). The backpack is
--     fixed art anchored to the frame's TOP, with the money row, the slots and the art
--     all hung from it (ContainerFrame_GenerateFrame). ManageBackpackTokenFrame
--     extends it by making the frame 22 taller and hanging BackpackTokenFrame's 183 x
--     32 strip — its art, Interface\ContainerFrame\UI-Backpack-TokenFrame, a black bar
--     with the bag's own trim — at (9, 0), its top 10 over the backpack's bottom trim.
--     The line takes that shape exactly, with its bar as tall as the text, and a
--     currency strip Blizzard shows moves up above it.
--
-- EVERY CHANGE IS PUT BACK when the line goes off or moves to another window: the
-- height, and each anchor this file moved. A change is undone only where it is still
-- ours, so a layout Blizzard redid meanwhile is left alone.
--
-- AND REDONE AFTER BLIZZARD REDOES ITS OWN: the client resizes and re-anchors these
-- windows while they are open (a currency tracked, a bag swapped, the backpack
-- regenerated), and each of those passes would silently take the row back. The
-- functions that do it are post-hooked (hookLayout), never replaced, and the hook
-- re-applies the row after them. hooksecurefunc leaves Blizzard's own call untainted.
--
-- THE ROOM OUTLIVES A CLOSE, and only a close. Blizzard's column-wrapping pass
-- (UpdateContainerFrameAnchors, which also scales a bag too tall for the screen) runs
-- inside the window's own show, before any hook of ours: the merged bag's OnShow and
-- Classic's ContainerFrame_OnShow call it first thing. A row given back on every close
-- would be missing from that pass on every open. Kept, it is re-added by the resize
-- hook the show runs first, so the pass counts it; the draw that follows gives it back
-- if the line has nothing to say. The line going off in an open window, or moving to
-- another window, gives the room back at once.
--
-- WHAT STAYS UNVERIFIED without a client: an open whose room was not kept is measured
-- without the row, so a bag cluster that already filled the screen's height can
-- overrun it by one row until the client's next pass (another bag opened, a currency
-- tracked, the next open). That is the FIRST open of a session everywhere, and on
-- Classic most opens after closing several bags at once: ToggleBackpack and
-- CloseAllBags hide the backpack first, so the line moves beneath the next bag and
-- gives the room back. OpenAllBags opens the backpack first and every later bag's
-- pass counts the row, so only a backpack opened last into a nearly full column is
-- exposed. Calling that pass from here would run Blizzard code tainted.

-- Mainline's foot (ContainerFrameTokenWatcherMixin:UpdateCurrencyFrames).
local PANEL_INSET_X = 8       -- the bottom row's left and right inset
local PANEL_INSET_BOTTOM = 8  -- and its distance from the bottom edge
local PANEL_ROW_GAP = 3       -- between two rows of that stack
local PANEL_TEXT_INSET = 4    -- the text's room inside the row, per side
local PANEL_TEXT_PAD = 2      -- and above and below it

-- Classic's strip (BackpackTokenFrame, ManageBackpackTokenFrame, and its art's rows:
-- 0-7 the transparent overlap and the top trim, 8-21 the black bar, 22-31 the bottom
-- trim and its shadow).
local STRIP_ART = "Interface\\ContainerFrame\\UI-Backpack-TokenFrame"
local STRIP_ART_WIDTH, STRIP_ART_HEIGHT = 256, 32
local STRIP_X = 9             -- BackpackTokenFrame's BOTTOMLEFT offset
local STRIP_WIDTH = 183       -- and its width
local STRIP_TOP = 8           -- art rows above the bar
local STRIP_BAR = 14          -- the bar's own height, the least it is drawn at
local STRIP_BOTTOM = 10       -- art rows below the bar
local STRIP_OVERLAP = 10      -- 32 - BACKPACK_TOKENFRAME_HEIGHT (22)
local STRIP_TEXT_INSET = 10   -- the text's room inside the bar, per side
-- And above and below it: two, so the text stops where a currency strip above ends —
-- the bar's top two rows lie over that strip's bottom shadow.
local STRIP_TEXT_PAD = 2

-- A figure that does not fit on one line wraps rather than truncating: the separate
-- backpack is 178 wide on Mainline and 192 on Classic, narrower than the line. Four,
-- for the tallest form the row picks: the brand, the label's own words, the figure and
-- the unpriced count, one line each (`footerForm`).
local FOOTER_MAX_LINES = 4
-- How many forms the row picks from (`place` fills them, `footerForm` takes the first
-- that fits): one line, short, stacked, then short and stacked with the label broken
-- after the brand.
local FOOTER_FORMS = 5
-- A form's line must clear the row by this much to be drawn unwrapped (footerForm):
-- the client's wrap and its measured width can disagree by a rounding step, and a line
-- that wraps after all would split a figure, where one line more costs nothing.
local FOOTER_FIT_SLACK = 2
-- One line of GameFontNormalSmall, for a client that cannot measure the text.
local FALLBACK_TEXT_HEIGHT = 12

-- The frames Blizzard stacks up from a bag window's bottom edge: Mainline's money row,
-- and the tracked-currency row on both families (Mainline's token tracker and
-- Classic's strip are both published as BackpackTokenFrame). Only the anchors they
-- hold on the window's BOTTOM edge move; Classic's money frame hangs from the top.
local BOTTOM_EDGE = { BOTTOM = true, BOTTOMLEFT = true, BOTTOMRIGHT = true }
local MAX_POINTS = 8

-- One measurement off a frame or a string, or nil for anything that is not a usable
-- size: a missing method, a raise, NaN, an infinity or a non-positive answer.
local function measure(region, method)
    if type(region) ~= "table" or type(region[method]) ~= "function" then return nil end
    local ok, value = pcall(region[method], region)
    value = ok and tonumber(value) or nil
    if not value or value ~= value or value <= 0 or value == math.huge then return nil end
    return value
end

-- A string's WHOLE width, however the string is bounded now, or nil where `measure`
-- would answer nil. A modern client answers GetStringWidth with the CUT width of a
-- string that has been given a width (or is pinned on both edges), so a frame sized
-- from that read is sized to what the string was cut to, not to its text. The kit's
-- UI.TextWidth asks GetUnboundedStringWidth first and is the one reader where the kit
-- loaded; a file set without it asks the same two methods in the same order.
--
-- Both strings measured through this have no width today (`buildLine`'s hanging
-- string, which is also `footerForm`'s probe), so the two reads agree on them. This
-- keeps the answer the whole text on the day one of them is bounded.
local function stringWidth(region)
    local kit = BBB.UI
    if type(kit) == "table" and type(kit.TextWidth) == "function" then
        local ok, width = pcall(kit.TextWidth, region)
        if ok and type(width) == "number" and width == width and width > 0
            and width < math.huge then
            return width
        end
    end
    return measure(region, "GetUnboundedStringWidth") or measure(region, "GetStringWidth")
end

local function near(a, b)
    return type(a) == "number" and type(b) == "number" and math.abs(a - b) < 0.01
end

-- The window this file has grown, and what it changed there: `{ host, base, set,
-- moved }` — the height before and after, and per frame per anchor point the offset
-- before and after (`moved[frame][point] = { base, set }`). nil while no window is.
local grown = nil

-- Every anchor `region` holds, as the client answers them, or nil when it cannot say.
local function readPoints(region)
    if type(region) ~= "table" or type(region.GetNumPoints) ~= "function"
        or type(region.GetPoint) ~= "function" then
        return nil
    end
    local okCount, count = pcall(region.GetNumPoints, region)
    count = okCount and tonumber(count) or 0
    if count < 1 or count > MAX_POINTS then return nil end
    local points = {}
    for i = 1, count do
        local ok, point, relativeTo, relativePoint, x, y = pcall(region.GetPoint, region, i)
        if not ok or type(point) ~= "string" then return nil end
        points[i] = { point = point, relativeTo = relativeTo,
            relativePoint = relativePoint or point, x = tonumber(x) or 0, y = tonumber(y) or 0 }
    end
    return points
end

-- Move every anchor `region` holds on `host`'s bottom edge to `by` above where
-- Blizzard put it, and record it in `moved`. An anchor still where this file put it
-- keeps the base it was moved from; one Blizzard re-anchored since is a new base. The
-- whole set is rewritten after ClearAllPoints, because a second SetPoint for a point a
-- frame already holds is not a replacement on every client double.
local function shiftRegion(host, region, by, moved)
    local points = readPoints(region)
    if not points then return end
    local prior = moved[region]
    local record, touched = {}, false
    for _, p in ipairs(points) do
        if p.relativeTo == host and BOTTOM_EDGE[p.relativePoint] then
            local was = prior and prior[p.point]
            local base = (was and near(p.y, was.set)) and was.base or p.y
            p.y = base + by
            record[p.point] = { base = base, set = p.y }
            touched = true
        end
    end
    if not touched or type(region.ClearAllPoints) ~= "function"
        or type(region.SetPoint) ~= "function" then
        moved[region] = nil
        return
    end
    if not pcall(region.ClearAllPoints, region) then
        moved[region] = nil
        return
    end
    for _, p in ipairs(points) do
        pcall(region.SetPoint, region, p.point, p.relativeTo, p.relativePoint, p.x, p.y)
    end
    moved[region] = record
end

-- A list with no holes: Classic's backpack publishes no `MoneyFrame` key, and a nil
-- first entry would end an ipairs walk before the currency strip.
local function bottomRegions(host)
    local regions = {}
    local money, tokens = host.MoneyFrame, _G.BackpackTokenFrame
    if type(money) == "table" then regions[#regions + 1] = money end
    if type(tokens) == "table" and tokens ~= money then regions[#regions + 1] = tokens end
    return regions
end

-- Put back what `grown` changed, where it is still what this file set.
local function shrinkHost()
    local was = grown
    if not was then return end
    grown = nil
    if near(measure(was.host, "GetHeight"), was.set) then
        pcall(was.host.SetHeight, was.host, was.base)
    end
    for region in pairs(was.moved) do shiftRegion(was.host, region, 0, was.moved) end
end

-- Make `host` `pad` taller at its foot. `fresh` says Blizzard has just set the
-- height (the hooks after its own resize), so the height read now is its base;
-- otherwise a height still equal to what this file set keeps the base it came from.
local function growHost(host, pad, fresh)
    if grown and grown.host ~= host then shrinkHost() end
    local current = measure(host, "GetHeight")
    if not current or type(host.SetHeight) ~= "function" then return false end
    local base = current
    if grown and not fresh and near(current, grown.set) then base = grown.base end
    local want = base + pad
    if not near(current, want) and not pcall(host.SetHeight, host, want) then return false end
    grown = grown or { host = host, moved = {} }
    grown.base, grown.set = base, want
    for _, region in ipairs(bottomRegions(host)) do
        shiftRegion(host, region, pad, grown.moved)
    end
    return true
end

-- Which of the two shapes the window's foot takes: `"panel"` for a frame whose border
-- grows with it (Mainline's nine-slice panels carry a NineSlice), `"strip"` for
-- Classic's fixed art.
local function footerStyle(host)
    if type(host.NineSlice) == "table" then return "panel" end
    return "strip"
end

local function showRegion(region, shown)
    if type(region) ~= "table" then return end
    local method
    if shown then method = region.Show else method = region.Hide end
    if type(method) == "function" then pcall(method, region) end
end

-- The strip's art: the currency strip's own texture in three slices, the black bar
-- stretched to the text's height and the trims kept at theirs. Built once, on the
-- first draw that needs it.
local function stripArt(frame)
    if frame.stripArt then return frame.stripArt end
    if type(frame.CreateTexture) ~= "function" then return nil end
    local art = {}
    local slices = {
        { key = "top", from = 0, to = STRIP_TOP },
        { key = "bar", from = STRIP_TOP, to = STRIP_ART_HEIGHT - STRIP_BOTTOM },
        { key = "bottom", from = STRIP_ART_HEIGHT - STRIP_BOTTOM, to = STRIP_ART_HEIGHT },
    }
    for _, slice in ipairs(slices) do
        local ok, texture = pcall(frame.CreateTexture, frame, nil, "BACKGROUND")
        if not ok or type(texture) ~= "table" then return nil end
        if type(texture.SetTexture) == "function" then pcall(texture.SetTexture, texture, STRIP_ART) end
        if type(texture.SetTexCoord) == "function" then
            pcall(texture.SetTexCoord, texture, 0, STRIP_WIDTH / STRIP_ART_WIDTH,
                slice.from / STRIP_ART_HEIGHT, slice.to / STRIP_ART_HEIGHT)
        end
        art[slice.key] = texture
    end
    local function pin(texture, ...)
        if type(texture.SetPoint) == "function" then pcall(texture.SetPoint, texture, ...) end
    end
    pin(art.top, "TOPLEFT", frame, "TOPLEFT", 0, 0)
    pin(art.top, "TOPRIGHT", frame, "TOPRIGHT", 0, 0)
    if type(art.top.SetHeight) == "function" then pcall(art.top.SetHeight, art.top, STRIP_TOP) end
    pin(art.bottom, "BOTTOMLEFT", frame, "BOTTOMLEFT", 0, 0)
    pin(art.bottom, "BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, 0)
    if type(art.bottom.SetHeight) == "function" then
        pcall(art.bottom.SetHeight, art.bottom, STRIP_BOTTOM)
    end
    pin(art.bar, "TOPLEFT", art.top, "BOTTOMLEFT", 0, 0)
    pin(art.bar, "BOTTOMRIGHT", art.bottom, "TOPRIGHT", 0, 0)
    frame.stripArt = art
    return art
end

local function showStripArt(frame, shown)
    local art = frame.stripArt
    if not art then return end
    showRegion(art.top, shown)
    showRegion(art.bar, shown)
    showRegion(art.bottom, shown)
end

-- The string the line wraps in when it sits inside, built beside the one it hangs
-- with (`buildLine`) rather than switching one string between the two: a string with
-- a width wraps at it, one without is as wide as its text, and no client call puts a
-- width back to "none" the same way everywhere.
local function footText(frame)
    if frame.footText then return frame.footText end
    if type(frame.CreateFontString) ~= "function" then return nil end
    local ok, fs = pcall(frame.CreateFontString, frame, nil, "ARTWORK", "GameFontNormalSmall")
    if not ok or type(fs) ~= "table" then return nil end
    if type(fs.SetJustifyH) == "function" then pcall(fs.SetJustifyH, fs, "CENTER") end
    if type(fs.SetWordWrap) == "function" then pcall(fs.SetWordWrap, fs, true) end
    if type(fs.SetMaxLines) == "function" then pcall(fs.SetMaxLines, fs, FOOTER_MAX_LINES) end
    frame.footText = fs
    return fs
end

-- Lay the line out inside `host`'s foot and grow the window by its row. Answers false
-- when this window cannot be measured or grown — before touching anything when it
-- cannot be measured — and the caller then hangs the line beneath it instead, which
-- re-anchors the line and gives back anything grown.
local function setText(fs, text)
    if type(fs) == "table" and type(fs.SetText) == "function" then pcall(fs.SetText, fs, text) end
end

-- A stacked or short form with its LABEL broken after the brand: "BootyBayBroker" on
-- the first line and "bag value:" on the second, above the lines the form already
-- had. The label is the widest thing the row draws that is not a figure, and in
-- several translations (and under a wider client font) it is wider than the separate
-- backpack's row. Left whole there, the row's own word wrap broke it wherever it
-- liked and the extra line pushed the unpriced count past the row's cap.
--
-- Broken at the label's first " · ", the separator every locale's BAG_TOTAL_LABEL
-- carries after the brand (Locales/enUS.lua says to keep it). nil for a one-line form
-- and for a label with no separator, which keeps the form it had.
local function brandBroken(form)
    if type(form) ~= "string" then return nil end
    local label, rest = form:match("^(.-)|n(.+)$")
    if not label then return nil end
    local brand, name = label:match("^(.-) · (.+)$")
    if not brand or brand == "" then return nil end
    return brand .. "|n" .. name .. "|n" .. rest
end

-- Which of the line's forms the row inside `host` draws: the first of the one-line,
-- short and stacked forms (BagValueText's returns, kept on the frame as `footForms`),
-- then the short and stacked forms with the label broken after the brand
-- (`brandBroken`), whose EVERY line fits `textWidth` unwrapped, so a form that is
-- drawn never wraps and no figure is split across lines. Each line is measured on its
-- own with the string the line hangs beneath a bag with: it has no width, so it is
-- exactly as wide as its text, and it is hidden whenever the row is inside a window.
-- Asked again on every layout, because the client shows a backpack before it sizes
-- it. A client that cannot measure gets the stacked form, the one that never splits a
-- figure.
local function footerForm(frame, textWidth)
    local forms = frame.footForms
    if type(forms) ~= "table" then return nil end
    local stacked = forms[3] or forms[1]
    local probe = frame.hangText
    if type(probe) ~= "table" or type(probe.SetText) ~= "function" then return stacked end
    local chosen
    for i = 1, FOOTER_FORMS do
        local form = forms[i]
        if type(form) == "string" then
            local fits = true
            for part in (form .. "|n"):gmatch("(.-)|n") do
                setText(probe, part)
                local width = stringWidth(probe)
                if not width or width > textWidth - FOOTER_FIT_SLACK then
                    fits = false
                    break
                end
            end
            if fits then
                chosen = form
                break
            end
        end
    end
    setText(probe, "")
    return chosen or stacked
end

-- The width the text gets inside `host`'s foot, or nil where it cannot be measured.
local function footerTextWidth(host)
    local hostWidth = measure(host, "GetWidth")
    if not hostWidth then return nil end
    if footerStyle(host) == "panel" then
        return hostWidth - 2 * PANEL_INSET_X - 2 * PANEL_TEXT_INSET
    end
    return STRIP_WIDTH - 2 * STRIP_TEXT_INSET
end

local function layoutFooter(frame, host, fresh)
    local fs = frame.footText
    local textWidth = footerTextWidth(host)
    if type(fs) ~= "table" or not textWidth or not measure(host, "GetHeight")
        or type(host.SetHeight) ~= "function" or type(frame.SetPoint) ~= "function"
        or type(frame.SetHeight) ~= "function" or type(fs.SetPoint) ~= "function" then
        return false
    end
    local style = footerStyle(host)
    if textWidth <= 0 then return false end
    if type(fs.SetWidth) == "function" then pcall(fs.SetWidth, fs, textWidth) end
    local form = footerForm(frame, textWidth)
    if form then setText(fs, form) end
    local textHeight = measure(fs, "GetStringHeight") or FALLBACK_TEXT_HEIGHT

    if type(frame.SetParent) == "function" then pcall(frame.SetParent, frame, host) end
    -- Above the window's own children, so the strip's top trim draws over the
    -- currency strip's bottom one, as that strip's draws over the backpack's.
    if type(host.GetFrameLevel) == "function" and type(frame.SetFrameLevel) == "function" then
        local ok, level = pcall(host.GetFrameLevel, host)
        level = ok and tonumber(level) or nil
        if level and level >= 0 and level < math.huge then
            pcall(frame.SetFrameLevel, frame, level + 2)
        end
    end
    -- The window is kept on the screen by the client's own layout, and a clamp could
    -- only pull the row out of a window the player has half off it.
    if type(frame.SetClampedToScreen) == "function" then
        pcall(frame.SetClampedToScreen, frame, false)
    end
    if type(frame.ClearAllPoints) == "function" then pcall(frame.ClearAllPoints, frame) end
    if type(fs.ClearAllPoints) == "function" then pcall(fs.ClearAllPoints, fs) end
    local pad
    if style == "panel" then
        local row = textHeight + 2 * PANEL_TEXT_PAD
        pcall(frame.SetPoint, frame, "BOTTOMLEFT", host, "BOTTOMLEFT",
            PANEL_INSET_X, PANEL_INSET_BOTTOM)
        pcall(frame.SetPoint, frame, "BOTTOMRIGHT", host, "BOTTOMRIGHT",
            -PANEL_INSET_X, PANEL_INSET_BOTTOM)
        pcall(frame.SetHeight, frame, row)
        pcall(fs.SetPoint, fs, "CENTER", frame, "CENTER", 0, 0)
        showStripArt(frame, false)
        pad = row + PANEL_ROW_GAP
    else
        local bar = math.max(STRIP_BAR, textHeight + 2 * STRIP_TEXT_PAD)
        local height = STRIP_TOP + bar + STRIP_BOTTOM
        pcall(frame.SetPoint, frame, "BOTTOMLEFT", host, "BOTTOMLEFT", STRIP_X, 0)
        if type(frame.SetWidth) == "function" then pcall(frame.SetWidth, frame, STRIP_WIDTH) end
        pcall(frame.SetHeight, frame, height)
        pcall(fs.SetPoint, fs, "CENTER", frame, "BOTTOM", 0, STRIP_BOTTOM + bar / 2)
        if stripArt(frame) then showStripArt(frame, true) end
        pad = height - STRIP_OVERLAP
    end
    return growHost(host, pad, fresh)
end

-- Can `host` carry the row now? The pool re-deals frames, so the frame that held the
-- backpack when it was grown may hold another bag the next time it is laid out.
local function footerHost(host)
    return host == _G.ContainerFrameCombinedBags or frameID(host) == BACKPACK_BAG_ID
end

-- Blizzard redid a window's layout: redo the row if it is the window the line is in.
local function relayout(host, fresh)
    if not (grown and grown.host == host and line) or not footerHost(host) then return end
    pcall(layoutFooter, line, host, fresh)
end

-- Stop the fallback tick. Separate from `hideLine` because a draw that switches from
-- the tick to a real timer has to take it down too.
local function stopTick(frame)
    if type(frame) == "table" and type(frame.SetScript) == "function" then
        pcall(frame.SetScript, frame, "OnUpdate", nil)
    end
end

local function standDownRetraction()
    if retraction then retraction.live = false end
end

-- `bagsClosed` says the hide is only the bag window going away, which keeps the room
-- at its foot for the next open ("THE ROOM OUTLIVES A CLOSE"); every other hide — the
-- figure refused, the line switched off — gives that room back to Blizzard's layout.
local function hideLine(bagsClosed)
    -- Stand down the retraction still in flight. CORRECTNESS does not rest on this —
    -- a callback that ran anyway re-enters `refresh`, whose gates refuse and hide
    -- again — but with the bags still open past a lapsed window it would walk the
    -- slots just to refuse. Standing it down is what makes a queued callback free
    -- after ANY hide; `a_retraction_due_after_an_event_driven_hide_walks_no_bags` is
    -- red without it. The remembered figure goes with the line: a hide is the one
    -- state after which nothing may be re-anchored without a walk.
    standDownRetraction()
    lastDraw = nil
    if not bagsClosed then shrinkHost() end
    if not line then return end
    stopTick(line)
    if type(line.Hide) == "function" then pcall(line.Hide, line) end
end

-- The line's own events. A bag event means the figure may have changed, so it always
-- walks.
--
-- ADDON_LOADED walks nothing: it re-runs the idempotent sweep that post-hooks
-- Blizzard's layout globals. On Classic, TBC and MoP Classic, ManageBackpackTokenFrame
-- (and BackpackTokenFrame with it) lives in Blizzard_TokenUI, which loads ON DEMAND:
-- TokenFrame_LoadUI, from MainMenuBar_OnEvent once the character has a currency or the
-- showTokenFrame CVar is set, and Blizzard's own container code checks the global
-- exists before calling it. A sweep at a bag window's show cannot hook a global that
-- does not exist yet, so a Blizzard_TokenUI that loaded with the backpack already open
-- left the next call unhooked — the player's "Show on Backpack" click
-- (TokenButton_OnClick) put the currency strip at (9, 0) under the line's strip and
-- set the backpack's height without the line's row. The load's own event hooks the
-- global before the player can reach that click. Every addon load re-sweeps; once
-- both globals are hooked the sweep is two table reads.
local function onLineEvent(_, event)
    if event == "ADDON_LOADED" then
        if hookLayoutGlobals then hookLayoutGlobals() end
        return
    end
    if refresh then refresh(true) end
end

-- Build the line, once. Answers nil — permanently — on every client shape that
-- cannot carry it.
--
-- COOPERATE OR STAND DOWN, the same discipline AuctionTab.lua applies to its panel
-- and its indicator. The name is checked BEFORE the frame is created, so an addon
-- that already owns it keeps it; and again AFTER, because `CreateFrame` publishing
-- the global is the property being relied on rather than one this file gets to
-- assume. A frame we created but could not claim is hidden and dropped: a visible
-- orphan no handle can reach would be worse than no line.
local function buildLine()
    if type(_G.CreateFrame) ~= "function" then return nil end
    if _G[FRAME_NAME] ~= nil then return nil end
    local ok, frame = pcall(_G.CreateFrame, "Frame", FRAME_NAME, _G.UIParent)
    if not ok or type(frame) ~= "table" then return nil end
    if _G[FRAME_NAME] ~= frame then
        if type(frame.Hide) == "function" then pcall(frame.Hide, frame) end
        return nil
    end
    if type(frame.SetSize) == "function" then pcall(frame.SetSize, frame, 1, 1) end
    if type(frame.Hide) == "function" then pcall(frame.Hide, frame) end
    if type(frame.CreateFontString) == "function" then
        local okFs, fs = pcall(frame.CreateFontString, frame, nil, "ARTWORK", "GameFontNormalSmall")
        if okFs and type(fs) == "table" then
            if type(fs.SetPoint) == "function" then pcall(fs.SetPoint, fs, "CENTER", frame, "CENTER", 0, 0) end
            if type(fs.SetJustifyH) == "function" then pcall(fs.SetJustifyH, fs, "CENTER") end
            -- WRAPPING IS DECLARED OFF, and the honest reading is that it changes
            -- nothing today: this FontString has one CENTER anchor and no width, so
            -- the client sizes it to its content — it neither wraps nor truncates, it
            -- extends. The call is the standing DECLARATION that this row is one line,
            -- so the day somebody gives it a width (to bound a long translation, say)
            -- the string truncates rather than silently growing a second line into
            -- whatever sits under the player's bags. Feature-detected and pcall'd like
            -- every other client call here. It is the string the line HANGS beneath a
            -- bag with; the one it sits inside the backpack with wraps (`footText`).
            if type(fs.SetWordWrap) == "function" then pcall(fs.SetWordWrap, fs, false) end
            frame.hangText = fs
            frame.text = fs
        end
    end
    -- BAG_UPDATE_DELAYED ON THE FRAME, never through AceEvent, and that is a
    -- correctness requirement rather than a style choice: AceEvent stores exactly one
    -- callback per (addon, event), and Inventory.lua already holds this one with a
    -- bare RegisterEvent. A second addon-level registration would REPLACE it — the
    -- inventory capture would silently stop on every flavor,
    -- or this line would, depending only on which Init ran last. A frame carries its
    -- own event registry, so the two subscriptions cannot collide.
    --
    -- The client delivers events to HIDDEN frames (unlike OnUpdate), which is what
    -- makes the cheap early-out in `refresh` the whole cost of a bag change made
    -- while the bag window is shut.
    --
    -- ADDON_LOADED on the frame too, for the same reason and one of its own
    -- (`onLineEvent`): before this frame exists nothing is laid out at a bag window's
    -- foot, and the show that builds it runs the sweep itself.
    if type(frame.RegisterEvent) == "function" then
        pcall(frame.RegisterEvent, frame, "BAG_UPDATE_DELAYED")
        pcall(frame.RegisterEvent, frame, "ADDON_LOADED")
    end
    if type(frame.SetScript) == "function" then
        pcall(frame.SetScript, frame, "OnEvent", onLineEvent)
    end
    return frame
end

local function ensureLine()
    if built then return line end
    built = true
    line = buildLine()
    return line
end

-- Room left around the text inside its frame, per side. Glyph ink can run a fraction
-- of a unit past the string's measured box, and the clamp stops the FRAME at the
-- screen's edge, so without it a clamped line could still lose that fraction.
local TEXT_PAD = 1

-- The line's frame, sized to its text, so the screen clamp (`hangBeneath`) moves the
-- whole line and not a 1x1 point in the middle of it. The text is centred on the frame,
-- so it sits inside the frame's box with TEXT_PAD to spare — which also hangs it just
-- BELOW the bag's bottom edge, where the 1x1 frame's centre put it straddling that
-- edge. A client that cannot measure keeps the 1x1 frame and the placement this line
-- always had.
local function fitToText(frame)
    if type(frame.SetSize) ~= "function" then return end
    local width = stringWidth(frame.text)
    if not width then return end
    local height = measure(frame.text, "GetStringHeight") or 1
    pcall(frame.SetSize, frame, width + 2 * TEXT_PAD, height + 2 * TEXT_PAD)
end

-- Switch the frame to one of its two strings, and give that one the figure.
local function useText(frame, active, text)
    local other = active == frame.footText and frame.hangText or frame.footText
    if other then
        showRegion(other, false)
        setText(other, "")
    end
    frame.text = active
    showRegion(active, true)
    setText(active, text)
end

-- BENEATH a bag window, the fallback for one that is not the backpack's (bagAnchor).
--
-- KEPT ON THE SCREEN BY THE CLIENT. The line is wider than the bag it hangs under
-- (a money figure, and since #360 a count beside it), and every flavor's default
-- bag cluster sits against the screen's right edge, so a line centred under the
-- bag ran off that edge. The client's own clamp is the robust fix rather than an
-- offset worked out here: the client applies it whenever it lays the frame out,
-- which is AFTER Blizzard has placed and scaled the bags — Retail shows a bag
-- before UpdateContainerFrameAnchors moves it, so a position read in the OnShow
-- hook can be stale. A line that fits stays centred; one that does not is moved
-- the least distance that puts it back on screen. The clamp moves the FRAME, which
-- is why `fitToText` sizes the frame to its text on every draw.
--
-- The band two pixels below a bag window is, on a default layout, the band that holds
-- the action bars, which is why this is the fallback and not the rule.
local function hangBeneath(frame, anchor, text)
    shrinkHost()
    showStripArt(frame, false)
    useText(frame, frame.hangText, text)
    if type(frame.SetParent) == "function" then pcall(frame.SetParent, frame, anchor) end
    if type(frame.SetClampedToScreen) == "function" then
        pcall(frame.SetClampedToScreen, frame, true)
    end
    if type(frame.ClearAllPoints) == "function" then pcall(frame.ClearAllPoints, frame) end
    if type(frame.SetPoint) == "function" then
        pcall(frame.SetPoint, frame, "TOP", anchor, "BOTTOM", 0, -2)
    end
    fitToText(frame)
end

-- Put the line where `bagAnchor` says: inside the window's foot, or beneath it where
-- the window cannot take a row (it cannot be measured or grown, or this client cannot
-- build the wrapping string).
--
-- Re-parented on every draw because the anchor can change between draws (see
-- bagAnchor). Parenting is what makes the line vanish with the window it belongs to
-- even on a path that never dispatched OnHide.
local function place(frame, anchor, inside, text, stacked, short)
    if inside then
        local fs = footText(frame)
        if fs then
            -- The forms the row picks from on every layout (footerForm): BagValueText's
            -- three, then the short and the stacked one with the label broken after
            -- the brand, for a row narrower than the label.
            local forms = frame.footForms or {}
            forms[1], forms[2], forms[3] = text, short, stacked or text
            forms[4], forms[5] = brandBroken(short), brandBroken(stacked)
            frame.footForms = forms
            useText(frame, fs, stacked or text)
            if layoutFooter(frame, anchor, false) then return end
        end
    end
    hangBeneath(frame, anchor, text)
end

-- The fallback retraction, for a client that publishes no C_Timer: re-ask on a coarse
-- tick, and only while the line is up. An OnUpdate on a SHOWN frame is the one shape
-- that cannot become an idle ticker — the client stops dispatching it the moment the
-- frame is hidden, and `hideLine` takes the script off as well.
local function installTick(frame)
    if type(frame.SetScript) ~= "function" then return end
    local elapsed = 0
    pcall(frame.SetScript, frame, "OnUpdate", function(_, delta)
        elapsed = elapsed + (tonumber(delta) or 0)
        if elapsed < FALLBACK_TICK_SECONDS then return end
        elapsed = 0
        refresh(true)
    end)
end

-- Arm the withdrawal of the figure that was just drawn, at the deadline of the window
-- that authorized it.
--
-- THIS IS THE HALF A PER-DRAW GATE DOES NOT GIVE YOU. `BagValueText` refuses outside
-- the window, and every accessor under it refuses too — but refusing is only visible
-- when something asks, and the four things that ask here are all player actions. The
-- one event that ends a window is the clock reaching a number, and the client sends
-- nothing when it does.
--
-- The deadline comes from `BBB:PriceSurfaceExpiresAt()`, whose two halves route
-- through their own choke exactly as the figure does — so the schedule cannot outlive
-- either window by reading a stamp a choke point would have refused, and a surface that
-- somehow drew without an open window schedules nothing and falls to the tick. An
-- explicitly open-ended source is different: it has no retraction event, so this
-- surface must not replace the absent deadline with an idle fallback poll.
--
-- THE EARLIEST OPEN DEADLINE, and the reason is that this callback RECOMPUTES rather
-- than blanks. `refresh` below re-runs `BagValueText` and re-arms, so waking at the
-- first instant the drawable set can change (Bridge.PriceSurfaceExpiresAt) either
-- re-draws the same figure against the source that is still open — and schedules the
-- next wake-up — or hides. Waking LATE cannot be repaired the same way: a total whose
-- only open source has closed simply stays on screen until something else asks, which
-- is the "pixels outlive the read that authorized them" failure this machinery exists
-- to prevent. Measured before the correction: a scan-sourced total held for 12,800 s
-- past its source under a longer delivered window.
--
-- ONE pending callback, never a repeating ticker: nothing runs while nothing is drawn.
-- C_Timer.After cannot be cancelled, so the pending one (`retraction` above) is REUSED
-- by every redraw whose deadline is the same or later — it wakes first, and the redraw
-- it performs re-arms for whatever deadline then holds. Only an EARLIER deadline arms
-- a new callback, and the one it supersedes is stood down so it walks no bags.
local function armRetraction(frame)
    local deadline, openEnded
    if BBB.PriceSurfaceExpiresAt then
        deadline, openEnded = BBB:PriceSurfaceExpiresAt()
    end
    if openEnded then
        standDownRetraction()
        stopTick(frame)
        return
    end
    local now = BBB.ServerNow and BBB:ServerNow()
    -- Through the shared arm (Constants.lua's BBB.ClientAfter), which is this shape
    -- hoisted: it resolves C_Timer at call time, tests the namespace and the member,
    -- bounds the delay and pcalls the arm, and answers whether the client took it.
    -- The two tests that stay here are this surface's own and not the arm's — a
    -- deadline or a clock the accessors could not answer is not a delay at all, and
    -- a non-positive one means the window closed between the compute and this line,
    -- which the TICK picks up rather than a timer that would fire in the past.
    if type(deadline) == "number" and type(now) == "number" then
        local delay = deadline - now
        -- `delay ~= delay` is NaN, which passes both comparisons below on its own.
        if delay == delay and delay > 0 then
            stopTick(frame)
            if retraction and retraction.deadline <= deadline then
                retraction.live = true
                return
            end
            local mine = { deadline = deadline, live = true }
            if BBB.ClientAfter(delay, function()
                if retraction == mine then retraction = nil end
                if mine.live then refresh(true) end
            end) then
                standDownRetraction()
                retraction = mine
                return
            end
        end
    end
    standDownRetraction()
    installTick(frame)
end

-- The two clocks a remembered figure is stamped with, or nil when either cannot answer
-- (no reuse is then possible and every trigger walks, as it always did).
local function drawInstant()
    local frameTime = BBB.ClientCall(rawget(_G, "GetTime"))
    local serverNow = BBB.ServerNow and BBB:ServerNow() or nil
    if type(frameTime) ~= "number" or frameTime ~= frameTime
        or type(serverNow) ~= "number" then
        return nil
    end
    return frameTime, serverNow
end

-- The figure walked in THIS instant while the line is up, or nil — in every one of
-- its forms (BagValueText's returns).
local function reusableText(frame)
    if not lastDraw or not isShown(frame) then return nil end
    local frameTime, serverNow = drawInstant()
    if frameTime == nil or frameTime ~= lastDraw.frameTime
        or serverNow ~= lastDraw.serverNow then
        return nil
    end
    return lastDraw.text, lastDraw.stacked, lastDraw.short
end

-- Recompute and draw, or hide. The ONE render path: every trigger funnels through
-- here, so "the line is only ever what the accessors answered a moment ago" is a
-- property of one function rather than of every caller. `force` is every trigger
-- that can change the figure (a bag event, `/bbb bags`, a retraction, the fallback
-- tick); a bag window shown or hidden cannot, so within one instant it re-anchors
-- the figure already walked (see `lastDraw`).
--
-- `ensureLine` runs BEFORE the walk, not after it. On a client where the name is
-- squatted or CreateFontString is unavailable there is permanently nowhere to draw,
-- and computing a total for that client meant walking up to a few hundred slots and
-- throwing the answer away on every bag open and every bag change.
refresh = function(force)
    local anchor, inside = bagAnchor()
    if not anchor then return hideLine(true) end
    local frame = ensureLine()
    if not (frame and frame.text) then return end
    local text, stacked, short
    if not force then text, stacked, short = reusableText(frame) end
    local walked = text == nil
    if walked then
        text, stacked, short = BBB:BagValueText()
        if not text then return hideLine() end
        local frameTime, serverNow = drawInstant()
        lastDraw = frameTime and { text = text, stacked = stacked, short = short,
            frameTime = frameTime, serverNow = serverNow } or nil
    end
    place(frame, anchor, inside, text, stacked, short)
    if type(frame.Show) == "function" then pcall(frame.Show, frame) end
    if walked then armRetraction(frame) end
end

-- Redraw on demand, for a caller that just changed something this line depends on and
-- that the client will not tell us about — today that is `/bbb bags` (Core.lua), which
-- otherwise printed "bag value line off" over a line still on the screen.
--
-- IT MINTS NOTHING. Every path out of here runs `BagValueText`, so this is a trigger
-- rather than an accessor: it cannot produce a figure the gates would have refused,
-- which is why it is not a new route in the choke-point enumeration.
function BBB:RefreshBagValue()
    if refresh then refresh(true) end
end

-- THE PLAYER'S OWN SWEEP CHANGED UNDER THE SURFACES THAT STAY UP. Scanner.lua calls
-- this where the scan-fresh snapshot is adopted, withdrawn, or re-keyed — the one
-- change to what the accessors answer that is neither a bag event nor a deadline, so
-- nothing else asked this line to redraw: with the bags open at the auction house it
-- kept the previous sweep's total beside tooltips pricing the new one, and on WoW
-- Forever, whose sources have no deadline at all, until a bag happened to change.
--
-- A TRIGGER, like RefreshBagValue: it carries no figure, and the redraw goes through
-- `refresh`, so nothing drawn here escapes the gates. DEFERRED to the next frame and
-- coalesced, because the caller is inside the sweep's store turn and one visit can
-- announce more than once; and queued only while a bag window is on screen, since a
-- closed one is drawn from the accessors by its own next show. A client with no
-- C_Timer queues nothing, and keeps the fallback tick a shown line already has.
local snapshotRedrawPending = false

function BBB:OnScanSnapshotChanged()
    if not snapshotRedrawPending and line and bagAnchor() then
        snapshotRedrawPending = BBB.ClientAfter(0, function()
            snapshotRedrawPending = false
            refresh(true)
        end)
    end
    -- The pinned item window is the other surface a change of source leaves standing
    -- (Tooltip.lua).
    if type(BBB.RefreshPinnedItemWindow) == "function" then
        pcall(BBB.RefreshPinnedItemWindow, BBB)
    end
end

-- Which hooks this session has landed, per frame and per script. HookScript CHAINS
-- rather than replaces, so a second pass over the same frame would run the refresh
-- twice per show; keyed by the frame itself so the guard survives the pool
-- reallocating ids. A script is recorded only once its hook is in place, so a
-- HookScript that raised is retried by the next sweep instead of being skipped for
-- the rest of the session (#360 item 4).
local hooked = {}

-- Forward-declared as LOCALS. `function onBagFrameShown()` would publish a global —
-- an addon namespace leak, and one run.lua's cross-suite sweep does not pattern-match.
local onBagFrameShown, onBagFrameHidden

-- Blizzard's own passes over a bag window's layout, each of which would take back the
-- row at its foot ("Room at the foot of the bag window"). POST-hooked through
-- hooksecurefunc, the one way to run after Blizzard's code without tainting it, and
-- keyed like the scripts above so a sweep lands each once and retries one that raised.
--
-- `true` marks the passes that have just SET the window's height, so the height read
-- after them is Blizzard's own and the row is added to it afresh.
local LAYOUT_METHODS = {
    -- Mainline's SetSize from CalculateHeight: the currency row counted, ours not.
    UpdateFrameSize = true,
    -- Mainline's currency and money rows re-anchored at (8, 8).
    UpdateCurrencyFrames = false,
}
local LAYOUT_GLOBALS = {
    -- Classic's backpack height set for the currency strip, or without it. Called with
    -- the backpack, or with nothing for "the backpack" (GetBackpackFrame).
    ManageBackpackTokenFrame = true,
    -- Both families: a window filled; Classic sets the backpack's height in it.
    ContainerFrame_GenerateFrame = false,
}
local hookedGlobals = {}

local function afterLayout(host, fresh)
    if host == nil and grown and frameID(grown.host) == BACKPACK_BAG_ID then host = grown.host end
    relayout(host, fresh)
end

local function hookLayout(frame, landed)
    for method, fresh in pairs(LAYOUT_METHODS) do
        if not landed[method] and type(frame[method]) == "function" then
            landed[method] = pcall(_G.hooksecurefunc, frame, method, function(self)
                afterLayout(self, fresh)
            end) or nil
        end
    end
end

-- Run at every bag window's show (hookBagFrames) and at every addon load
-- (`onLineEvent`), because Classic's ManageBackpackTokenFrame arrives on demand.
hookLayoutGlobals = function()
    if type(_G.hooksecurefunc) ~= "function" then return end
    for name, fresh in pairs(LAYOUT_GLOBALS) do
        if not hookedGlobals[name] and type(_G[name]) == "function" then
            hookedGlobals[name] = pcall(_G.hooksecurefunc, name, function(host)
                afterLayout(host, fresh)
            end) or nil
        end
    end
end

local function hookAnchor(frame)
    if type(frame) ~= "table" then return end
    local landed = hooked[frame]
    if not landed then
        landed = {}
        hooked[frame] = landed
    end
    if type(frame.HookScript) == "function" then
        if not landed.OnShow then
            landed.OnShow = pcall(frame.HookScript, frame, "OnShow", onBagFrameShown) or nil
        end
        if not landed.OnHide then
            landed.OnHide = pcall(frame.HookScript, frame, "OnHide", onBagFrameHidden) or nil
        end
    end
    if type(_G.hooksecurefunc) == "function" then hookLayout(frame, landed) end
end

local function hookBagFrames()
    for _, frame in ipairs(anchorCandidates()) do hookAnchor(frame) end
    hookLayoutGlobals()
end

-- The bag window opened. This is where the frame is BUILT rather than at InitBags,
-- and the reason is the global CreateFrame publishes: a client that never opens its
-- bags — and every test file that never installs a bag window — should not carry a
-- named frame of ours at all.
onBagFrameShown = function()
    -- A SECOND CHANCE at the wiring, and it costs one idempotent sweep. Everything
    -- reachable from here exists because a hook fired, so a container frame that was
    -- not present at InitBags would otherwise stay unhooked for the session with no
    -- path back: the frame that carries BAG_UPDATE_DELAYED is itself built by these
    -- hooks, so the event cannot bootstrap the wiring either. FrameXML declares all of
    -- them before any addon loads, so this is a belt rather than a fix — but a
    -- structure with no second chance by construction is worth one line to remove.
    hookBagFrames()
    ensureLine()
    refresh()
end

onBagFrameHidden = function()
    -- Deliberately NOT ensureLine: a hide has nothing to draw, and building the frame
    -- here would publish the global on the one transition that cannot need it. It DOES
    -- still refresh, because a hidden frame 1 may leave a lower-indexed sibling on
    -- screen for the line to move to.
    if line then refresh() end
end

function BBB:InitBags()
    -- AceAddon calls OnInitialize once, but a disable/enable cycle can run the wiring
    -- again. The per-frame `hooked` guard above is what actually makes a second pass
    -- free; this flag keeps the whole function idempotent as well.
    if self._bagsInited then return end
    self._bagsInited = true
    -- Every candidate is hooked, not just the one this client will use: retail's
    -- player switches between the merged bag and the pool from the bag settings
    -- without reloading, and on the Classic flavors the pool means ANY of the frames
    -- can be the one a bag lands in. A frame that does not exist is skipped, which is
    -- what keeps this total on every flavor and silent where there is no bag window.
    hookBagFrames()
    -- Enabled mid-session with the bags already open: no OnShow is coming, and the
    -- player would see nothing until they closed and reopened them.
    if bagAnchor() then onBagFrameShown() end
end
