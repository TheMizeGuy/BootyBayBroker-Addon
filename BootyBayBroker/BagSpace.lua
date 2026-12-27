-- BagSpace.lua — which carried stacks cost the player least to give up when loot will not
-- fit: the bag walk, what is left out and why, the ranking by what is really lost, the
-- character's own supplies only where nothing else could go, the combine that loses nothing,
-- the loot still waiting and the one drop the list is for, the player's kept list and when a
-- full-bags error brings the list up. Retail and WoW Forever only: `_Mainline.toc` alone lists
-- this file.
--
-- It reads prices only through BBB:StackSaleFigures and, for the greens of an enchanter,
-- BBB:DisenchantFigures (both the player's own sources) and moves nothing. Its figure-carrying
-- reads are on BBB._bagSpaceShared, which the frame takes at load; the public names here carry
-- no figure.

local _, BBB = ...

local P = {}

-- Ceilings on what the client may claim; no real client comes near them.
P.MAX_SLOTS = 400
P.MAX_QUESTS = 200
P.MAX_OBJECTIVES = 40
P.MAX_LOOT = 100
P.MAX_ITEM_ID = 2 ^ 31 - 1
-- The most kept items, whatever cap is stored: the SavedVariables budget was measured with this.
P.KEPT_CEILING = 200
P.KEPT_POSITIONS = 400
-- Enum.LootSlotType.Item.
P.LOOT_SLOT_ITEM = 1
-- GetItemInfo's bind type for a quest item.
P.BIND_QUEST = 4
-- A consumable may need a level this far under the character's and still be a supply.
P.SUPPLY_LEVELS = 15

-- Tools and class reagents a character carries for good: every item in the game's own tool
-- categories (test_bound_gear.lua holds the list to that table), then Flint and Tinder, Salt
-- Shaker, Thieves' Tools and the four totems.
BBB.BAG_SPACE_TOOL_IDS = {
    -- Mining Pick, Rock Chipper, Vindael's Spectral Pickaxe
    [2901] = true, [6206] = true, [259229] = true,
    -- Skinning Knife, Pip's Skinner, Keen Skinning Knife, Yeti Skinner
    [7005] = true, [12709] = true, [269716] = true, [287069] = true,
    -- Blacksmith Hammer, Mithril and Arcanite Blacksmith Hammer, Twilight Forgehammer
    [5956] = true, [285280] = true, [285281] = true, [281665] = true,
    -- Arclight Spanner, Combat Tuning Wrench, Gyromatic Micro-Adjustor, Gnomish Army Knife
    [6219] = true, [282550] = true, [10498] = true, [260811] = true,
    -- The runed rods: copper, silver, golden, truesilver, arcanite
    [6218] = true, [6339] = true, [11130] = true, [11145] = true, [16207] = true,
    -- Philosopher's Stone, Alchemist's Stone
    [9149] = true, [13503] = true,
    [4471] = true, [15846] = true, [5060] = true,
    [5175] = true, [5176] = true, [5177] = true, [5178] = true,
}

local function callable(value) return type(value) == "function" end

-- ── The pure core ───────────────────────────────────────────────────────────

local BagSpace = {}

function P.vendorOf(s)
    if s.noValue then return 0 end
    return s.vendor
end

function P.auctionOf(s)
    local b, m = s.buyoutNet, s.marketNet
    if b ~= nil and m ~= nil then return math.max(b, m) end
    return b or m
end

function P.hasFigure(s)
    return s.buyoutNet ~= nil or s.marketNet ~= nil
end

function P.named(objectives, name)
    if name == "" then return false end
    for i = 1, #objectives do
        local text = objectives[i]
        if type(text) == "string" and text:find(name, 1, true) then return true end
    end
    return false
end

-- Why a stack is not offered, or nil. Deleting cannot be undone, so every doubt leaves the stack
-- out. Rare and better items are left out because the game asks for a typed word before deleting
-- one, which our press would skip. A version priced only as its base item is left out because that
-- figure can be a fraction of its worth.
function P.leftOutReason(s, kept, toolIds, objectives)
    if s.held then return "player_locked" end
    if s.locked then return "locked" end
    if s.link == nil or s.itemId == nil or (tonumber(s.count) or 0) < 1 or s.unsure or kept == false then
        return "unreadable"
    end
    if s.quality == nil or s.vendor == nil or s.name == nil or s.breakLoading then return "loading" end
    if kept[s.itemId] then return "kept" end
    if s.route then return "route" end
    if s.quest or s.classId == 12 or P.named(objectives, s.name) then return "quest" end
    if s.bound or s.neverListable then return "bound" end
    if s.hasLoot then return "opens" end
    if s.refundable then return "refundable" end
    if s.inSet then return "equipment_set" end
    if (s.classId == 2 and s.subclassId == 20) or toolIds[s.itemId] then return "tool" end
    if s.quality >= 3 then return "quality" end
    local has = P.hasFigure(s)
    if has and s.versioned then return "unpriced" end
    local most = math.max(P.auctionOf(s) or 0, P.vendorOf(s))
    if most <= 0 then return "no_value" end
    if not has and s.quality ~= 0 then return "unpriced" end
    -- Its materials with a price alone bring more than that, and one has none.
    if (s.breakFloor or 0) > most then return "unpriced" end
    return nil
end

-- A candidate's loss and its basis, or nil for a stack neither left out nor a candidate: what selling
-- it brings, or for an enchanter's green what breaking it down does, where that is the most.
function P.lossOf(s)
    local loss, basis = P.soldFor(s)
    if loss ~= nil and (s.breakNet or 0) > loss then return s.breakNet, "disenchant" end
    return loss, basis
end

function P.soldFor(s)
    local v = P.vendorOf(s)
    if P.hasFigure(s) then
        local auction = P.auctionOf(s)
        if v >= auction then return v, "vendor" end
        if s.buyoutNet ~= nil and s.buyoutNet >= (s.marketNet or 0) then
            return auction, "buyout"
        end
        return auction, "market"
    end
    if s.quality == 0 and v > 0 then return v, "vendor" end
    return nil
end

-- What the character uses up itself, by the client's item classes: consumables (0) near its level
-- or of unknown level, ammunition (6) and spell reagents (5). WoW Forever files nearly all of those
-- reagents under Miscellaneous (15), where a grey one is junk.
function P.supplyOf(s, level)
    local class = s.classId
    if class == 0 then
        local needs = s.needsLevel
        if needs == nil or needs <= 0 or level == nil or level - needs <= P.SUPPLY_LEVELS then
            return "consumable"
        end
    elseif class == 6 then
        return "ammunition"
    elseif (class == 5 or (class == 15 and s.subclassId == 1)) and s.quality ~= 0 then
        return "reagent"
    end
    return nil
end

-- Weapons (2) and armour (4): no price says what one is worth to its wearer, or for its look.
function P.isGear(s) return s.classId == 2 or s.classId == 4 end

-- By `tier`: any stack whose slot the waiting drop cannot use after everything else, and before those
-- what the character uses itself; within one, what costs least to give up first.
function P.rowBefore(a, b)
    if a.tier ~= b.tier then return a.tier < b.tier end
    if a.loss ~= b.loss then return a.loss < b.loss end
    local x, y = a.stack, b.stack
    if x.quality ~= y.quality then return x.quality < y.quality end
    if x.count ~= y.count then return x.count < y.count end
    if x.itemId ~= y.itemId then return x.itemId < y.itemId end
    if x.bag ~= y.bag then return x.bag < y.bag end
    return x.slot < y.slot
end

function P.stackBefore(a, b)
    if a.count ~= b.count then return a.count < b.count end
    if a.bag ~= b.bag then return a.bag < b.bag end
    return a.slot < b.slot
end

function P.combinable(s)
    return not s.held and not s.locked and not s.unsure and s.link ~= nil and s.itemId ~= nil
        and (tonumber(s.count) or 0) >= 1 and not s.refundable
        and type(s.maxStack) == "number" and s.maxStack > 1 and s.count < s.maxStack
end

-- A merge can bind the free stack or lose a refund, so both must be bound or neither, with no
-- refund open.
function P.mergeable(a, b)
    if a.unsure or b.unsure or a.refundable or b.refundable then return false end
    return (a.bound == true) == (b.bound == true)
end

-- `group` holds one link's part stacks, all bound or none, smallest first. A pair that frees an
-- ordinary slot comes first, because any loot can use it; one that frees a slot of the reagent bag
-- needs `reagentRoom`.
function P.pairIn(group, reagentRoom)
    local function onto(from)
        for _, to in ipairs(group) do
            if to ~= from then
                if from.count + to.count > from.maxStack then return nil end
                return { from = from, to = to }
            end
        end
        return nil
    end
    for _, s in ipairs(group) do
        if not s.reagentBag then
            local offer = onto(s)
            if offer ~= nil then return offer end
            break
        end
    end
    if reagentRoom and group[1].reagentBag then return onto(group[1]) end
    return nil
end

function P.sourceBefore(a, b)
    if (a.reagentBag == true) ~= (b.reagentBag == true) then return not a.reagentBag end
    if a.itemId ~= b.itemId then return a.itemId < b.itemId end
    if a.bag ~= b.bag then return a.bag < b.bag end
    return a.slot < b.slot
end

-- The pair to combine, one that frees an ordinary slot first, and the links of every pair on offer.
function P.combineOf(stacks, reagentRoom)
    local groups, links = {}, {}
    for _, s in ipairs(stacks) do
        if P.combinable(s) then
            local key = (s.bound and "bound " or "") .. s.link
            local group = groups[key]
            if group == nil then
                group = {}
                groups[key] = group
                links[#links + 1] = key
            end
            group[#group + 1] = s
        end
    end
    local best, offered = nil, {}
    for _, key in ipairs(links) do
        local group = groups[key]
        table.sort(group, P.stackBefore)
        local offer = P.pairIn(group, reagentRoom)
        if offer ~= nil then
            offered[offer.from.link] = true
            if best == nil or P.sourceBefore(offer.from, best.from) then best = offer end
        end
    end
    return best, offered
end

-- The least one waiting loot item is worth, on what figure ("buyout", "market", "vendor" or
-- "disenchant"), and whether that is all it is worth. A rare, gear that is no junk (what a piece is
-- worth to its looter is no price), a version priced only as its item, an item with no auction figure
-- and one that can never be listed are worth at least that: the list may call such a drop worth more,
-- never not worth a slot. nil where nothing says anything.
function P.lootWorth(item)
    local quality, worth, basis = item.quality, P.vendorOf(item) or 0, "vendor"
    local has = P.hasFigure(item)
    local own = has and not item.versioned and not item.neverListable
    if own then
        local auction = P.auctionOf(item)
        if auction > worth then
            worth = auction
            basis = item.buyoutNet ~= nil and item.buyoutNet >= (item.marketNet or 0)
                and "buyout" or "market"
        end
    end
    if (item.breakNet or 0) > worth then worth, basis = item.breakNet, "disenchant" end
    if worth <= 0 then return nil, nil, false end
    return worth, basis, item.locked ~= nil and quality ~= nil and quality < 3
        and (quality == 0 or not P.isGear(item)) and not item.neverListable
        and (own or (not has and quality == 0))
end

-- A crafting reagent can use any slot, other loot only one of an ordinary bag. The character's own
-- supplies count only when nothing else could go.
function P.slotCost(rows, reagent)
    local goods, supplies
    for _, row in ipairs(rows) do
        if reagent or not row.stack.reagentBag then
            if row.supply then
                supplies = math.min(supplies or row.loss, row.loss)
            else
                goods = math.min(goods or row.loss, row.loss)
            end
        end
    end
    return goods or supplies
end

-- Weighs the waiting loot against the rows. The press takes `drop`, so the order matters: the quest
-- item, the most valuable that beats a stack, the dearest that may be worth more than its figure,
-- one with no figure, and last one known to be worth too little. An item that fits as it is counts
-- only when no other waits. `settled`: nothing waiting is worth a slot.
function P.weigh(loot, rows)
    local ordinary, any = P.slotCost(rows, false), P.slotCost(rows, true)
    local w, needy = { waiting = 0, settled = true }, false
    for _, item in ipairs(loot or {}) do needy = needy or (item.locked ~= true and not item.fits) end
    for index, item in ipairs(loot or {}) do
        if item.locked ~= true and not (needy and item.fits) then
            w.waiting = w.waiting + 1
            local value, basis, whole = P.lootWorth(item)
            local cheapest = ordinary
            if item.reagent then cheapest = any end
            local entry = { item = item, index = index, name = item.name, value = value,
                basis = basis, atLeast = value ~= nil and not whole,
                beats = value ~= nil and cheapest ~= nil and value > cheapest }
            if not whole or cheapest == nil or item.mayFit then w.settled = false end
            local best = w.best
            if value == nil then
                w.unknown = w.unknown or entry
            elseif best == nil or (entry.beats and not best.beats)
                or (entry.beats == best.beats and value > best.value) then
                w.best = entry
            end
            if entry.atLeast and (w.floor == nil or value > w.floor.value) then w.floor = entry end
            if w.quest == nil and (item.quest or item.classId == 12) then w.quest = entry end
        end
    end
    w.drop = w.quest or (w.best and w.best.beats and w.best) or w.floor or w.unknown or w.best
    return w
end

-- `rows` less what the character uses itself, and how many that is, nil for none.
function P.withoutSupplies(rows)
    local out, n = {}, 0
    for _, row in ipairs(rows) do
        if row.supply then n = n + 1 else out[#out + 1] = row end
    end
    return out, n > 0 and n or nil
end

--- Makes no client call and reads no clock. `opts.kept` false means that the list cannot be read
--- and may name any stack. Rows are cheapest first, those that free no slot the drop can use last.
--- What the character uses itself is a row only while nothing else frees such a slot, else it is
--- left out as "supply". `overLoot` marks a row that costs at least what the drop is worth;
--- `notWorth`: nothing that waits is worth giving any row up. `pick` is the only row picked without
--- the player's click: a grey at its vendor price in an ordinary bag, when the drop is worth more
--- and is known not to fit. Grey gear needs an auction figure too.
function BagSpace.rank(stacks, opts)
    stacks = type(stacks) == "table" and stacks or {}
    opts = type(opts) == "table" and opts or {}
    local kept = opts.kept
    if type(kept) ~= "table" and kept ~= false then kept = {} end
    local toolIds = type(opts.toolIds) == "table" and opts.toolIds or {}
    local objectives = type(opts.objectives) == "table" and opts.objectives or {}
    local rows, leftOut = {}, {}
    for _, s in ipairs(stacks) do
        local reason = P.leftOutReason(s, kept, toolIds, objectives)
        if reason ~= nil then
            leftOut[reason] = (leftOut[reason] or 0) + 1
        else
            local loss, basis = P.lossOf(s)
            if loss ~= nil then
                rows[#rows + 1] = { stack = s, loss = loss, basis = basis, overLoot = false,
                    supply = P.supplyOf(s, opts.level) }
            end
        end
    end

    -- What still loads may be what could go: until it is known no supply is weighed in its place.
    local loads = leftOut.loading ~= nil
    if loads then rows, leftOut.supply = P.withoutSupplies(rows) end

    local w = P.weigh(type(opts.loot) == "table" and opts.loot or nil, rows)
    local drop = w.drop
    local reagentRoom = drop == nil or drop.item.reagent == true
    local combine, offered = P.combineOf(stacks, reagentRoom)
    -- What waits, weighed against a stack given up for it, with a pair to combine or without.
    local worthMore = w.quest == nil and w.best ~= nil and w.best.beats
    local notWorth = w.waiting > 0 and w.quest == nil and w.settled and not worthMore
        and not drop.item.fits
    local verdict
    if w.waiting == 0 then
        verdict = "none"
    elseif w.quest ~= nil then
        verdict = "quest"
    elseif combine ~= nil then
        verdict = "combine"
    elseif worthMore then
        verdict = "worth_more"
    elseif notWorth then
        verdict = "leave_it"
    else
        verdict = "unknown"
    end

    local judged = (worthMore or notWorth) and not drop.atLeast
    -- Whether giving up `s` makes the room asked for: the drop's, or with none some in an ordinary bag.
    local function frees(s) return not s.reagentBag or (drop ~= nil and reagentRoom) end
    local other = combine ~= nil and frees(combine.from)
    for _, row in ipairs(rows) do
        local usable = reagentRoom or not row.stack.reagentBag
        row.tier = (usable and 0 or 2) + (row.supply and 1 or 0)
        row.overLoot = judged and usable and row.loss >= drop.value
        other = other or (not row.supply and frees(row.stack))
    end
    if other and not loads then rows, leftOut.supply = P.withoutSupplies(rows) end
    table.sort(rows, P.rowBefore)
    local first, pick = rows[1], nil
    if verdict == "worth_more" and drop.item.locked == false and not drop.item.fits
        and not drop.item.mayFit and first.tier == 0
        and first.stack.quality == 0 and first.basis == "vendor"
        and not first.stack.reagentBag and first.loss < drop.value
        and (P.hasFigure(first.stack) or not P.isGear(first.stack)) then
        pick = first
    end
    return { rows = rows, combine = combine, pairs = offered, leftOut = leftOut,
        verdict = verdict, notWorth = notWorth, drop = drop, pick = pick,
        bestLoot = w.best, questLoot = w.quest }
end

BBB.BagSpace = BagSpace

-- ── Client reads ────────────────────────────────────────────────────────────

function P.fn(namespace, member, global)
    local ns = namespace and rawget(_G, namespace)
    if type(ns) == "table" then
        local fn = rawget(ns, member)
        if callable(fn) then return fn end
    end
    local fn = global and rawget(_G, global)
    if callable(fn) then return fn end
    return nil
end

-- nil for a secret value, which would raise when compared.
function P.plain(value)
    local isSecret = rawget(_G, "issecretvalue")
    if callable(isSecret) then
        local ok, flagged = pcall(isSecret, value)
        if not ok or flagged then return nil end
    end
    return value
end

function P.whole(value, low, high)
    value = tonumber(value)
    if value == nil or value ~= value or value < low or value > high
        or value ~= math.floor(value) then
        return nil
    end
    return value
end

function P.frameNow()
    local now = BBB.ClientCall(rawget(_G, "GetTime"))
    if type(now) == "number" and now == now then return now end
    return nil
end

function P.level()
    return P.whole(BBB.PlainValue(BBB.ClientCall(rawget(_G, "UnitLevel"), "player")), 1, 255)
end

-- Family 0 is a bag that takes any item. Herb bags and quivers have a family of their own.
function P.plainBag(bag)
    local fn = P.fn("C_Container", "GetContainerNumFreeSlots", "GetContainerNumFreeSlots")
    if fn == nil then return true end
    local ok, _, family = pcall(fn, bag)
    if not ok then return true end
    family = tonumber(family)
    return family == nil or family == 0
end

-- The bags any item can go in and, second, the special ones. The reagent bag is walked apart.
function P.walkedBags()
    local containers = BBB.Containers
    local count, reagent = 4, nil
    if type(containers) == "table" then
        if callable(containers.bagSlotCount) then
            local ok, n = pcall(containers.bagSlotCount, rawget(_G, "NUM_BAG_SLOTS"))
            if ok and n ~= nil then count = n end
        end
        if callable(containers.reagentBagIndex) then
            local ok, index = pcall(containers.reagentBagIndex)
            if ok then reagent = index end
        end
    end
    local bags, special = {}, {}
    for bag = 0, count do
        if bag ~= reagent then
            local into = P.plainBag(bag) and bags or special
            into[#into + 1] = bag
        end
    end
    return bags, special
end

-- The family bits of each special bag that has a slot free.
function P.openKinds(special)
    local fn = P.fn("C_Container", "GetContainerNumFreeSlots", "GetContainerNumFreeSlots")
    local kinds = {}
    for _, bag in ipairs(special) do
        local ok, free, family = pcall(fn, bag)
        if ok and P.whole(BBB.PlainValue(free), 1, P.MAX_SLOTS) ~= nil then
            kinds[#kinds + 1] = P.whole(BBB.PlainValue(family), 1, P.MAX_ITEM_ID)
        end
    end
    return kinds
end

-- A bag takes an item when their family bits share one; a container (1) or a quiver (11) goes in
-- none. Must agree with `bagTakes` in MoveAdapter.lua and `L.fits` in ItemLockSort.lua. nil until
-- the client has said the item's kind.
function P.kindTakes(kinds, item)
    if #kinds == 0 or item.classId == 1 or item.classId == 11 then return false end
    local ok, own = pcall(P.fn("C_Item", "GetItemFamily", "GetItemFamily"), item.itemId)
    if ok and type(own) == "nil" and not item.unread then return false end
    own = ok and P.whole(BBB.PlainValue(own), 0, P.MAX_ITEM_ID) or nil
    if own == nil then return nil end
    for _, kind in ipairs(kinds) do
        local a, b = kind, own
        while a > 0 and b > 0 do
            if a % 2 == 1 and b % 2 == 1 then return true end
            a, b = math.floor(a / 2), math.floor(b / 2)
        end
    end
    return false
end

function P.reagentBag()
    local containers = BBB.Containers
    if type(containers) ~= "table" or not callable(containers.reagentBagIndex) then return nil end
    local ok, index = pcall(containers.reagentBagIndex)
    if ok and type(index) == "number" then return index end
    return nil
end

function P.isWalked(bag)
    if bag ~= nil and bag == P.reagentBag() then return true end
    for _, walked in ipairs(P.walkedBags()) do
        if walked == bag then return true end
    end
    return false
end

function P.readApi()
    local containers = BBB.Containers
    if type(containers) ~= "table" or not callable(containers.readApi)
        or not callable(containers.readSlot) or not callable(containers.slotCountOf) then
        return nil
    end
    local ok, api = pcall(containers.readApi)
    if ok and type(api) == "table" then return api end
    return nil
end

function P.flag(raw)
    local value = BBB.PlainValue(raw)
    if value == true or value == false then return value end
    return nil
end

-- The protection reads below answer nil when one raised or gave no plain answer, and the stack is
-- then left out. A read the client does not have answers no.

-- In use, bound, and holds loot, from the slot's own record.
function P.slotFlags(api, bag, slot)
    if api.modern then
        local ok, info = pcall(api.info, bag, slot)
        if not ok or type(info) ~= "table" then return nil, nil, nil end
        return P.flag(info.isLocked), P.flag(info.isBound), P.flag(info.hasLoot)
    end
    -- The pre-10.0 answer leaves out a flag that is not set.
    local ok, _, _, locked, _, _, loot, _, _, _, _, bound = pcall(api.info, bag, slot)
    if not ok then return nil, nil, nil end
    return locked == true, bound == true, loot == true
end

-- `GetContainerItemPurchaseInfo` answers nothing for an item that was not bought.
function P.refundable(bag, slot, location)
    local fn = P.fn("C_Container", "GetContainerItemPurchaseInfo", "GetContainerItemPurchaseInfo")
    if fn ~= nil then
        local ok, info, _, seconds = pcall(fn, bag, slot, false)
        if not ok then return nil end
        if type(info) ~= "nil" then
            local bought = P.plain(info)
            if type(bought) == "table" then seconds = bought.refundSeconds end
            seconds = tonumber(P.plain(seconds))
            if bought == nil or seconds == nil then return nil end
            if seconds > 0 then return true end
        end
    end
    local can = P.fn("C_Item", "CanBeRefunded")
    if can == nil or location == nil then return false end
    local ok, answer = pcall(can, location)
    if not ok then return nil end
    return P.flag(answer)
end

function P.location(bag, slot)
    local api = rawget(_G, "ItemLocation")
    if type(api) ~= "table" or not callable(rawget(api, "CreateFromBagAndSlot")) then
        return nil, false
    end
    -- Defined with a colon, so the table goes in as `self`.
    local ok, location = pcall(api.CreateFromBagAndSlot, api, bag, slot)
    if not ok then return nil, true end
    if type(location) == "table" then return location, false end
    return nil, false
end

function P.guidAt(location)
    local fn = P.fn("C_Item", "GetItemGUID")
    if fn == nil or location == nil then return nil, false end
    local ok, guid = pcall(fn, location)
    if not ok then return nil, true end
    guid = P.plain(guid)
    if type(guid) == "string" and guid ~= "" then return guid, false end
    return nil, false
end

function P.itemInfo(arg)
    local fn = P.fn("C_Item", "GetItemInfo", "GetItemInfo")
    if fn == nil or arg == nil then return false end
    return pcall(fn, arg)
end

-- Until the client has loaded the item, only its class is known.
function P.itemFacts(id, memo)
    local facts = memo.items[id]
    if facts ~= nil then return facts end
    facts = {}
    local info = P.fn("C_Item", "GetItemInfo", "GetItemInfo")
    if info ~= nil then
        local ok, name, _, _, _, needs, _, _, _, _, _, _, _, _, bind, _, _, reagent = pcall(info, id)
        name = P.plain(name)
        if not ok then
            facts.unsure = true
        elseif type(name) == "string" and name ~= "" then
            facts.name, facts.bind = name, tonumber(P.plain(bind))
            if facts.bind == nil and type(bind) ~= "nil" then facts.unsure = true end
            facts.needsLevel = P.whole(BBB.PlainValue(needs), 0, 255)
            facts.reagent = P.flag(reagent)
        end
    end
    local instant = P.fn("C_Item", "GetItemInfoInstant", "GetItemInfoInstant")
    if instant ~= nil then
        local okInstant, _, _, _, _, _, classId, subclassId = pcall(instant, id)
        if okInstant then
            facts.classId, facts.subclassId = tonumber(classId), tonumber(subclassId)
        else
            facts.unsure = true
        end
    end
    memo.items[id] = facts
    return facts
end

function P.maxStackOf(link, memo)
    local held = memo.stacks[link]
    if held ~= nil then return held or nil end
    local size
    local fn = P.fn("C_Item", "GetItemMaxStackSizeByID")
    if fn ~= nil then
        local ok, n = pcall(fn, link)
        if ok then size = P.whole(n, 1, 1000000) end
    end
    if size == nil then
        local ok, _, _, _, _, _, _, _, n = P.itemInfo(link)
        if ok then size = P.whole(n, 1, 1000000) end
    end
    memo.stacks[link] = size or false
    return size
end

function P.requestLoad(id, memo)
    if memo.requested[id] then return end
    memo.requested[id] = true
    P.state.waiting[id] = true
    local fn = P.fn("C_Item", "RequestLoadItemDataByID")
    if fn ~= nil then pcall(fn, id) end
end

-- `noValue` is the slot's own flag, nil for an item that is in no bag slot.
function P.saleFigures(id, link, count, memo, noValue)
    local key = tostring(link or id) .. "#" .. tostring(count) .. tostring(noValue)
    local held = memo.figures[key]
    if held == nil then
        held = {}
        if callable(BBB.StackSaleFigures) then
            local ok, vendor, figures = pcall(BBB.StackSaleFigures, BBB, id, link, count, noValue)
            if ok then
                held.vendor = tonumber(vendor)
                if type(figures) == "table" then held.figures = figures end
            end
        end
        memo.figures[key] = held
    end
    return held.vendor, held.figures
end

-- Whether the figures are those of the very version the link names. One seller's asking price for a
-- version is no worth of it.
function P.ownFigures(figures)
    return figures.exact and not BBB:QuoteOfOneSeller(figures.quote)
end

function P.newMemo()
    return { items = {}, stacks = {}, figures = {}, requested = {}, listable = {} }
end

-- What breaking a green down brings a character plainly known to disenchant, into its record `r`:
-- `breakNet`, after the auction house's cut, `breakAt` the oldest price behind it; `breakFloor`, what its
-- materials with a price bring where one has none; `breakLoading` while the client still loads the piece.
-- Neither figure for one that sells for more, at a price of its own and not another version's, nor for one
-- the game refuses, by the link's line or, of a stack in (bag, slot), by the slot's or a press.
function P.breakdown(r, memo, bag, slot)
    if r.quality ~= 2 or not P.isGear(r) or r.link == nil or not callable(BBB.DisenchantFigures) then return end
    if memo.breaks == nil then memo.breaks = BBB:CanDisenchant() == true end
    if not memo.breaks then return end
    local made, loading = BBB:DisenchantFigures(r.itemId, r.link)
    if loading then
        r.breakLoading = true
        P.requestLoad(r.itemId, memo)
    end
    if type(made) ~= "table" then return end
    local sold = not (r.versioned or r.neverListable) and P.auctionOf(r) or 0
    if (made.net or made.floor or 0) <= math.max(sold, P.vendorOf(r) or 0) then return end
    local page = BBB.DestroyLocal
    if bag ~= nil and type(page) == "table" and page.slotRefused(bag, slot) then return end
    r.breakNet, r.breakFloor, r.breakAt = made.net, made.floor, made.at
end

function P.onForever()
    local getVersion = BBB.GetGameVersion
    if not callable(getVersion) then return false end
    local ok, version = pcall(getVersion, BBB)
    return ok and version == "forever"
end

-- On WoW Forever an item missing from the shipped suffix table has no versions, so its figures are
-- its own whatever its link carries.
function P.foreverPlain(id)
    local rolls = BBB.ItemRollsSuffixes
    if id == nil or not callable(rolls) or not P.onForever() then return false end
    local ok, listed = pcall(rolls, BBB, id)
    return ok and listed == false
end

-- The full name of the version a link names ("... of the Bear") and, on WoW Forever, the part after
-- the item's own name; nil for the plain item.
function P.versionName(itemId, link)
    local parse = type(BBB.Containers) == "table" and BBB.Containers.ParseItemLink or nil
    if itemId == nil or type(link) ~= "string" or not callable(parse) then return nil end
    local ok, id, variant, whole = pcall(parse, link)
    if not ok or id ~= itemId or (variant == nil and whole == true) or P.foreverPlain(itemId) then
        return nil
    end
    if P.onForever() and callable(BBB.ItemVersionOfLink) and callable(BBB.ItemVersionName) then
        local okLink, named, suffix = pcall(BBB.ItemVersionOfLink, BBB, link)
        if okLink and named == itemId and type(suffix) == "number" and suffix > 0 then
            local okName, name, _, tail = pcall(BBB.ItemVersionName, BBB, itemId, suffix)
            if okName and type(name) == "string" and name ~= "" then return name, tail end
        end
    end
    -- A crafted item's link carries its quality icon inside the name.
    local name = link:match("|h%[(.-)%]|h") or ""
    name = name:gsub("|A.-|a", ""):gsub("|T.-|t", ""):gsub("%s+$", "")
    if name == "" then return nil end
    return name
end

function P.fullName(s)
    return P.versionName(s.itemId, s.link) or s.name
end

-- Whether the character still needs the stack (Needs.lua); nil when that cannot be read.
function P.routeKept(bag, slot, memo)
    if type(memo) ~= "table" then return false end
    if memo.keep == nil then
        local ok, walk = true, nil
        if callable(BBB.LevelingKeptStacks) then ok, walk = pcall(BBB.LevelingKeptStacks, BBB) end
        local read = ok and type(walk) == "table" and type(walk.kept) == "table"
        memo.keep = read and walk or false
        -- `LevelingKeptStacks` answers nil when nothing is needed. An answer that cannot be read,
        -- or that names a need it could not read, leaves every stack unknown.
        memo.needUnread = not read and not (ok and walk == nil) or read and walk.unread == true
    end
    if memo.needUnread then return nil end
    local row = memo.keep and memo.keep.kept[bag]
    return type(row) == "table" and row[slot] ~= nil
end

-- nil is an empty slot. A slot that does not read comes back as an `unsure` stack, never as free
-- room. `light` reads only what a merge needs.
function P.readStack(api, bag, slot, memo, light)
    local ok, read, unread = pcall(BBB.Containers.readSlot, api, bag, slot, nil, true)
    if ok and read == nil and not unread then return nil end
    if not ok or read == nil then return { bag = bag, slot = slot, count = 0, unsure = true } end
    local r = { bag = bag, slot = slot, link = read.link, itemId = read.itemId,
        count = read.count, locked = read.locked == true, quality = read.quality,
        noValue = read.noValue == true,
        versioned = read.readable == false or read.variant ~= nil }
    local location, locationRaised = P.location(bag, slot)
    local guid, guidRaised = P.guidAt(location)
    local inUse
    r.guid = guid
    inUse, r.bound, r.hasLoot = P.slotFlags(api, bag, slot)
    r.refundable = P.refundable(bag, slot, location)
    r.unsure = locationRaised or guidRaised or inUse == nil or r.bound == nil or r.hasLoot == nil
        or r.refundable == nil
    r.held = BBB.Containers.playerHeld(bag, slot)
    r.route = P.routeKept(bag, slot, memo)
    if r.link ~= nil then r.maxStack = P.maxStackOf(r.link, memo) end
    local id = P.whole(r.itemId, 1, P.MAX_ITEM_ID)
    r.itemId = id
    if r.versioned and P.foreverPlain(id) then r.versioned = false end
    if light or id == nil then return r end
    local facts = P.itemFacts(id, memo)
    r.name, r.classId, r.subclassId = facts.name, facts.classId, facts.subclassId
    r.needsLevel = facts.needsLevel
    -- BoundGear.lua loads after this file; its reads know every way a client answers these two.
    local gear = BBB.BoundGear or {}
    local quest = gear.questFlag and gear.questFlag(bag, slot)
    r.quest = facts.bind == P.BIND_QUEST or quest == true
    r.inSet = gear.inSet and gear.inSet(bag, slot, id)
    local listableRaised = false
    if callable(BBB.SlotNeverListable) then
        local okListable, never = pcall(BBB.SlotNeverListable, BBB, bag, slot, id, read.bound,
            memo.listable)
        r.neverListable = okListable and never == true
        listableRaised = not okListable
    else
        r.neverListable = false
    end
    r.unsure = r.unsure or facts.unsure == true or quest == nil or r.inSet == nil
        or r.route == nil or listableRaised
    if r.count >= 1 then
        local vendor, figures = P.saleFigures(id, r.link, r.count, memo, P.plain(read.noValue))
        r.vendor = vendor
        if figures then
            r.buyoutNet, r.marketNet, r.quote = figures.buyoutNet, figures.marketNet, figures.quote
            if P.ownFigures(figures) then r.versioned = false end
            memo.anyFigure = true
        end
        -- A worth that could not be read is none to go by.
        if not pcall(P.breakdown, r, memo, bag, slot) then r.unsure = true end
    end
    if r.name == nil or r.vendor == nil or r.quality == nil then P.requestLoad(id, memo) end
    return r
end

-- Finished objectives count too.
function P.objectives()
    local out = {}
    local count = P.fn("C_QuestLog", "GetNumQuestLogEntries")
    local info = P.fn("C_QuestLog", "GetInfo")
    local objectives = P.fn("C_QuestLog", "GetQuestObjectives")
    if count == nil or info == nil or objectives == nil then return out end
    local ok, n = pcall(count)
    n = ok and P.whole(n, 0, math.huge) or 0
    for index = 1, math.min(n, P.MAX_QUESTS) do
        local okInfo, entry = pcall(info, index)
        local questId = okInfo and type(entry) == "table" and P.whole(entry.questID, 1, P.MAX_ITEM_ID)
            or nil
        if questId ~= nil then
            local okList, list = pcall(objectives, questId)
            if okList and type(list) == "table" then
                for i = 1, math.min(#list, P.MAX_OBJECTIVES) do
                    local objective = list[i]
                    if type(objective) == "table" and objective.type == "item"
                        and type(objective.text) == "string" then
                        out[#out + 1] = objective.text
                    end
                end
            end
        end
    end
    return out
end

-- Coin and currency are left out. Nothing in this file takes loot.
function P.readLoot(memo)
    local items = {}
    local count = P.fn(nil, nil, "GetNumLootItems")
    local kind = P.fn(nil, nil, "GetLootSlotType")
    local linkOf = P.fn(nil, nil, "GetLootSlotLink")
    local infoOf = P.fn(nil, nil, "GetLootSlotInfo")
    if count == nil or kind == nil then return items end
    local ok, n = pcall(count)
    n = ok and P.whole(n, 0, math.huge) or 0
    local parse = type(BBB.Containers) == "table" and BBB.Containers.ParseItemLink or nil
    for slot = 1, math.min(n, P.MAX_LOOT) do
        local okKind, slotKind = pcall(kind, slot)
        if okKind and slotKind == P.LOOT_SLOT_ITEM then
            local item = { slot = slot, noValue = false, quest = false, neverListable = false }
            if linkOf ~= nil then
                local okLink, link = pcall(linkOf, slot)
                link = okLink and P.plain(link) or nil
                if type(link) == "string" and link ~= "" then item.link = link end
            end
            if infoOf ~= nil then
                local okInfo, _, name, qty, _, quality, locked, isQuest, questId = pcall(infoOf, slot)
                if okInfo then
                    item.name = type(name) == "string" and name or nil
                    item.count = P.whole(BBB.PlainValue(qty), 1, math.huge)
                    item.quality = tonumber(quality)
                    if locked == true or locked == false then item.locked = locked end
                    item.quest = isQuest == true or (tonumber(questId) or 0) > 0
                end
            end
            local id, variant, representable
            if item.link ~= nil and callable(parse) then
                local okParse
                okParse, id, variant, representable = pcall(parse, item.link)
                if not okParse then id = nil end
            end
            item.versioned = representable ~= true or variant ~= nil
            if id ~= nil then
                item.itemId = id
                if item.versioned and P.foreverPlain(id) then item.versioned = false end
                local facts = P.itemFacts(id, memo)
                item.classId, item.reagent, item.unread = facts.classId, facts.reagent, facts.name == nil
                if callable(BBB.SlotNeverListable) then
                    local okListable, never = pcall(BBB.SlotNeverListable, BBB, nil, nil, id, nil,
                        memo.listable)
                    item.neverListable = okListable and never == true
                end
                local vendor, figures = P.saleFigures(id, item.link, item.count or 1, memo)
                item.vendor = vendor
                if figures then
                    item.buyoutNet, item.marketNet, item.quote =
                        figures.buyoutNet, figures.marketNet, figures.quote
                    if P.ownFigures(figures) then item.versioned = false end
                    memo.anyFigure = true
                end
                pcall(P.breakdown, item, memo)
                if facts.name == nil or vendor == nil then P.requestLoad(id, memo) end
            end
            items[#items + 1] = item
        end
    end
    return items
end

-- ── The kept list and the switch ────────────────────────────────────────────

function P.section()
    if not callable(BBB.ProfileTable) then return nil end
    local ok, section = pcall(BBB.ProfileTable, BBB, "bags")
    if ok and type(section) == "table" then return section end
    return nil
end

function P.assign(tbl, key, value) tbl[key] = value end
function P.fetch(tbl, key) return tbl[key] end

function P.keptCap()
    local cap = BBB.StoredBound(BBB.BAG_SPACE_MAX_KEPT, P.KEPT_CEILING)
    return math.max(0, math.min(math.floor(cap), P.KEPT_CEILING))
end

-- nil and true for a stored value this build cannot read, which must then not be replaced.
function P.storedKept(section)
    local ok, list = pcall(P.fetch, section, "spaceKept")
    if not ok then return nil, true end
    if list == nil then return {}, false end
    if type(list) ~= "table" then return nil, true end
    local out, seen = {}, {}
    for i = 1, P.KEPT_POSITIONS do
        if #out >= P.KEPT_CEILING then break end
        local id = P.whole(list[i], 1, P.MAX_ITEM_ID)
        if id ~= nil and not seen[id] then
            seen[id] = true
            out[#out + 1] = id
        end
    end
    return out, false
end

-- false when the list cannot be read: it may name any item.
function P.keptSet()
    local section = P.section()
    local list = section and P.storedKept(section)
    if not list then return false end
    local set = {}
    for _, id in ipairs(list) do set[id] = true end
    return set
end

function P.storeKept(section, list)
    local copy = {}
    for i = 1, #list do copy[i] = list[i] end
    if #copy == 0 then copy = nil end
    if not pcall(P.assign, section, "spaceKept", copy) then return false end
    for _, fn in ipairs(P.keptListeners) do pcall(fn) end
    -- No bag event follows, and the marks on the bags depend on this list.
    if callable(BBB.RequestBagMarks) then pcall(BBB.RequestBagMarks, BBB) end
    return true
end

P.keptListeners = {}
function BagSpace.onKeptChange(fn)
    if callable(fn) then P.keptListeners[#P.keptListeners + 1] = fn end
end

--- The kept item ids, ascending, and true when the list cannot be read.
function BBB:BagSpaceKept()
    local section = P.section()
    local list, unreadable = nil, section == nil
    if section ~= nil then list, unreadable = P.storedKept(section) end
    list = list or {}
    local out = {}
    for i = 1, #list do out[i] = list[i] end
    table.sort(out)
    return out, unreadable == true
end

-- The kept items as a set, of the very list it was read from: a write puts another list in its place.
P.keeps = { list = nil, ids = nil }

--- Whether the player keeps `itemId`, on a plain yes: false where the list cannot be read.
function BBB:BagSpaceKeeps(itemId)
    local ok, list = pcall(P.fetch, P.section(), "spaceKept")
    if not ok or type(list) ~= "table" then return false end
    local keeps = P.keeps
    if keeps.list ~= list then keeps.list, keeps.ids = list, P.keptSet() or {} end
    return keeps.ids[tonumber(itemId)] == true
end

function BBB:BagSpaceKeptFull()
    local section = P.section()
    if section == nil then return false end
    local list, unreadable = P.storedKept(section)
    return not unreadable and #list >= P.keptCap()
end

--- Returns true, or false and `invalid`, `unreadable` or `full`. A full list drops nothing to make
--- room.
function BBB:BagSpaceKeep(itemId)
    local id = P.whole(itemId, 1, P.MAX_ITEM_ID)
    if id == nil then return false, "invalid" end
    local section = P.section()
    if section == nil then return false, "unreadable" end
    local list, unreadable = P.storedKept(section)
    if unreadable then return false, "unreadable" end
    for i = 1, #list do
        if list[i] == id then return true end
    end
    if #list >= P.keptCap() then return false, "full" end
    list[#list + 1] = id
    if not P.storeKept(section, list) then return false, "unreadable" end
    P.changed()
    return true
end

function BBB:BagSpaceOfferAgain(itemId)
    local id = P.whole(itemId, 1, P.MAX_ITEM_ID)
    if id == nil then return false, "invalid" end
    local section = P.section()
    if section == nil then return false, "unreadable" end
    local list, unreadable = P.storedKept(section)
    if unreadable then return false, "unreadable" end
    local rest, found = {}, false
    for i = 1, #list do
        if list[i] == id then found = true else rest[#rest + 1] = list[i] end
    end
    if not found then return true end
    if not P.storeKept(section, rest) then return false, "unreadable" end
    P.changed()
    return true
end

--- Whether a full-bags error while looting brings the list up; false when the setting cannot be
--- read.
function BBB:BagSpaceAutoShown()
    local section = P.section()
    if section == nil then return false end
    local ok, value = pcall(P.fetch, section, "space")
    return ok and value ~= false
end

function BBB:SetBagSpaceAutoShown(on)
    local section = P.section()
    if section == nil then return false, "unreadable" end
    local value = false
    if on then value = nil end
    if not pcall(P.assign, section, "space", value) then
        return false, "unreadable"
    end
    if callable(BBB.PreferenceChanged) then pcall(BBB.PreferenceChanged, BBB, "bags.space") end
    P.sync()
    return true
end

-- ── The reading ─────────────────────────────────────────────────────────────

-- `waved`: what waited when the player closed the list (P.waveOff), kept until the bags have room.
-- `asked`: the bags filled in a fight while this loot window was open.
P.state = { lootOpen = false, shown = false, shownBy = nil, waved = nil, asked = false,
    generation = 0, waiting = {}, registered = {}, last = nil }

function P.opts(memo, withLoot)
    return { kept = P.keptSet(), toolIds = BBB.BAG_SPACE_TOOL_IDS or {},
        objectives = P.objectives(), level = P.level(),
        loot = (withLoot and P.state.lootOpen) and P.readLoot(memo) or nil }
end

-- Whether an item goes in as the bags are: a slot it can use is free, or part stacks of it have
-- room for all. The second answer is true when the client has not said enough to know.
function P.fits(item, stacks, free, reagentFree, kinds)
    local asReagent, inKind = false, P.kindTakes(kinds, item)
    if (reagentFree or 0) > 0 then asReagent = item.reagent end
    if free > 0 or asReagent or inKind then return true end
    local may, room = asReagent == nil or inKind == nil, 0
    for _, s in ipairs(stacks) do
        if s.itemId ~= nil and s.itemId == item.itemId then
            if type(s.maxStack) == "number" then
                room = room + math.max(0, s.maxStack - (tonumber(s.count) or s.maxStack))
            else
                may = true
            end
        end
    end
    if item.count ~= nil and room >= item.count then return true end
    return false, may or (item.count == nil and room > 0)
end

function P.walk()
    local memo = P.newMemo()
    local stacks, free, slots, kinds = {}, 0, 0, {}
    local api = P.readApi()
    if api ~= nil then
        local bags, special = P.walkedBags()
        kinds = P.openKinds(special)
        for _, bag in ipairs(bags) do
            local n = BBB.Containers.slotCountOf(api, bag, P.MAX_SLOTS)
            slots = slots + n
            for slot = 1, n do
                local record = P.readStack(api, bag, slot, memo)
                if record == nil then free = free + 1 else stacks[#stacks + 1] = record end
            end
        end
    end
    -- The reagent bag is counted apart: its room is no room for ordinary loot.
    local reagent, reagentFree, reagentSlots = P.reagentBag(), nil, nil
    if api ~= nil and reagent ~= nil then
        reagentSlots = BBB.Containers.slotCountOf(api, reagent, P.MAX_SLOTS)
        reagentFree = 0
        for slot = 1, reagentSlots do
            local record = P.readStack(api, reagent, slot, memo)
            if record == nil then
                reagentFree = reagentFree + 1
            else
                record.reagentBag = true
                stacks[#stacks + 1] = record
            end
        end
        if reagentSlots == 0 then reagentFree, reagentSlots = nil, nil end
    end
    local opts = P.opts(memo, true)
    for _, item in ipairs(opts.loot or {}) do
        item.fits, item.mayFit = P.fits(item, stacks, free, reagentFree, kinds)
    end
    local result = BagSpace.rank(stacks, opts)
    result.free, result.slots, result.loot = free, slots, opts.loot
    result.reagentFree, result.reagentSlots = reagentFree, reagentSlots
    result.loading = result.leftOut.loading ~= nil
    result.pricesOpen = memo.anyFigure == true
    result.noPrices = not result.pricesOpen and P.noPrices() or nil
    result.room = result.drop ~= nil and result.drop.item.fits
    return result
end

-- "scan" when a scan by the player would bring prices, else "none". nil when prices are held,
-- whether or not anything carried has one.
function P.noPrices()
    local ok, has = false, nil
    if callable(BBB.HasPrices) then ok, has = pcall(BBB.HasPrices, BBB) end
    if ok and has and BBB.IN_GAME_PRICE_DELIVERY_ENABLED ~= false then return nil end
    local read, cause = false, nil
    if callable(BBB.CraftNoFiguresCause) then read, cause = pcall(BBB.CraftNoFiguresCause, BBB) end
    return read and cause == "scan" and "scan" or "none"
end

-- Walks the bags at most once a rendered frame, unless something it read may have changed.
function P.reading()
    local now = P.frameNow()
    local last = P.state.last
    if last ~= nil and now ~= nil and last.at == now
        and last.generation == P.state.generation then
        return last.result
    end
    local result = P.walk()
    P.state.last = { at = now, generation = P.state.generation, result = result }
    return result
end

-- Whether the list as it stands offers the stack `s`.
function P.offered(s)
    for _, row in ipairs(P.reading().rows) do
        if row.stack.bag == s.bag and row.stack.slot == s.slot then return true end
    end
    return false
end

-- One stack read afresh and judged alone: the record and its row, or its reason. What the character uses
-- itself is offered only while nothing else is, which the whole list alone can say.
function P.judge(bag, slot)
    local api = P.readApi()
    if api == nil then return nil end
    local memo = P.newMemo()
    local record = P.readStack(api, bag, slot, memo)
    if record == nil then return nil end
    if not P.isWalked(bag) then return record, nil, nil end
    if bag == P.reagentBag() then record.reagentBag = true end
    local result = BagSpace.rank({ record }, P.opts(memo, false))
    local row = result.rows[1]
    if row ~= nil and row.supply and not P.offered(record) then return record, nil, "supply" end
    return record, row, next(result.leftOut)
end

function P.frozenOf(row)
    local s = row.stack
    return { kind = "delete", bag = s.bag, slot = s.slot, link = s.link, guid = s.guid,
        itemId = s.itemId, name = P.fullName(s), count = s.count, loss = row.loss,
        basis = row.basis, reagentBag = s.reagentBag }
end

function P.position(s)
    return { bag = s.bag, slot = s.slot, link = s.link, guid = s.guid, count = s.count,
        reagentBag = s.reagentBag }
end

function P.samePosition(at, s)
    return at.bag == s.bag and at.slot == s.slot and at.link == s.link and at.guid == s.guid
        and at.count == s.count
end

function P.stop(reason, fields, frozen, context, fresh)
    local replaced = {}
    if type(context) == "table" then
        for key, value in pairs(context) do replaced[key] = value end
    end
    replaced.frozen = fresh
    return false, { reason = reason, fields = fields, context = replaced, frozen = frozen }
end

function P.revalidateDelete(frozen, context)
    local record, row, why = P.judge(frozen.bag, frozen.slot)
    if record == nil or record.link ~= frozen.link or record.guid ~= frozen.guid then
        return P.stop("item_changed", { { key = "item", was = frozen.name or frozen.link,
            now = record and (P.fullName(record) or record.link) or nil, kind = "text" } },
            frozen, context, nil)
    end
    if record.count ~= frozen.count then
        return P.stop("qty_changed", { { key = "qty", was = frozen.count, now = record.count,
            kind = "count" } }, frozen, context, nil)
    end
    if row == nil then
        local stopped, diff = P.stop("identity_unprovable", {}, frozen, context, nil)
        diff.leftOut = why
        return stopped, diff
    end
    if row.loss ~= frozen.loss or row.basis ~= frozen.basis then
        return P.stop("price_changed", { { key = "totalPrice", was = frozen.loss,
            now = row.loss, kind = "money" } }, frozen, context, P.frozenOf(row))
    end
    return true
end

function P.revalidateCombine(frozen, context)
    local facts = BBB:BagSpaceCombineFacts(frozen.from.bag, frozen.from.slot, frozen.to.bag,
        frozen.to.slot)
    if facts.fromLink ~= frozen.from.link or facts.toLink ~= frozen.to.link
        or facts.fromGuid ~= frozen.from.guid or facts.toGuid ~= frozen.to.guid then
        return P.stop("item_changed", { { key = "item", was = frozen.name or frozen.from.link,
            now = facts.fromLink, kind = "text" } }, frozen, context, nil)
    end
    if facts.apart then return P.stop("identity_unprovable", {}, frozen, context, nil) end
    local sum = (facts.fromCount or 0) + (facts.toCount or 0)
    if facts.fromCount ~= frozen.from.count or facts.toCount ~= frozen.to.count
        or facts.maxStack == nil or sum > facts.maxStack then
        return P.stop("qty_changed", { { key = "qty",
            was = (frozen.from.count or 0) + (frozen.to.count or 0), now = sum,
            kind = "count" } }, frozen, context, nil)
    end
    return true
end

--- Reads the slot afresh and carries no price. `candidate`: the list would offer it now. `leftOut`:
--- why it would not.
function BBB:BagSpaceStackIdentity(bag, slot)
    local record, row, why = P.judge(bag, slot)
    if record == nil then return nil end
    return { link = record.link, guid = record.guid, itemId = record.itemId,
        count = record.count, locked = record.locked, candidate = row ~= nil, leftOut = why }
end

--- Reads both slots afresh. `apart`: a merge would bind one or lose a refund, or nothing says it
--- would not.
function BBB:BagSpaceCombineFacts(fromBag, fromSlot, toBag, toSlot)
    local facts = {}
    local api = P.readApi()
    if api == nil then return facts end
    local memo = P.newMemo()
    local from = P.readStack(api, fromBag, fromSlot, memo, true)
    local to = P.readStack(api, toBag, toSlot, memo, true)
    if from ~= nil then
        facts.fromLink, facts.fromGuid = from.link, from.guid
        facts.fromCount, facts.fromLocked, facts.maxStack = from.count, from.locked, from.maxStack
    end
    if to ~= nil then
        facts.toLink, facts.toGuid, facts.toCount, facts.toLocked =
            to.link, to.guid, to.count, to.locked
    end
    facts.apart = from ~= nil and to ~= nil and not P.mergeable(from, to)
    return facts
end

-- ── Events ──────────────────────────────────────────────────────────────────

local shared = {}

-- The frame sets `shared.onAsk(kind, reason)`; `kind` is "show", "hide" or "repaint".
function P.ask(kind, reason)
    local hook = rawget(shared, "onAsk")
    if callable(hook) then pcall(hook, kind, reason) end
end

function P.changed()
    P.state.generation = P.state.generation + 1
    if P.state.shown then P.ask("repaint") end
end

P.SHOWN_EVENTS = { "LOOT_SLOT_CLEARED", "LOOT_SLOT_CHANGED", "BAG_UPDATE_DELAYED",
    "GET_ITEM_INFO_RECEIVED", "MERCHANT_SHOW", "MERCHANT_CLOSED", "QUEST_LOG_UPDATE" }

function P.want(event, on)
    local frame = P.events
    if frame == nil then return end
    local registered = P.state.registered
    if on and not registered[event] then
        if pcall(frame.RegisterEvent, frame, event) then registered[event] = true end
    elseif not on and registered[event] then
        pcall(frame.UnregisterEvent, frame, event)
        registered[event] = nil
    end
end

-- A switch that cannot be read keeps the error heard; the show asks the switch again.
function P.errorWanted()
    if P.state.shown then return true end
    return P.section() == nil or BBB:BagSpaceAutoShown()
end

function P.sync()
    local state = P.state
    -- Neither a lock nor a change in what the character needs sends a bag event. Registered here
    -- because ItemLock.lua and Needs.lua load after this file.
    local C = BBB.Containers
    if not P.lockHeard and type(C) == "table" and callable(C.onLockChange) then
        P.lockHeard = C.onLockChange(P.changed)
    end
    if not P.needHeard and callable(BBB.NeedsWatch) then P.needHeard = BBB:NeedsWatch(P.changed) end
    if not state.lootOpen then state.asked = false end
    -- Heard even with the switch off: the player can open the list by hand over a loot window.
    P.want("LOOT_OPENED", true)
    P.want("LOOT_CLOSED", true)
    P.want("UI_ERROR_MESSAGE", state.lootOpen and P.errorWanted())
    P.want("PLAYER_REGEN_ENABLED", state.asked)
    for _, event in ipairs(P.SHOWN_EVENTS) do P.want(event, state.shown) end
end

function P.fullBags(message)
    local full = rawget(_G, "ERR_INV_FULL")
    message = P.plain(message)
    return type(message) == "string" and type(full) == "string" and full ~= ""
        and message == full
end

function P.anyFree()
    local fn = P.fn("C_Container", "GetContainerNumFreeSlots", "GetContainerNumFreeSlots")
    if fn == nil then return nil end
    for _, bag in ipairs(P.walkedBags()) do
        local ok, free = pcall(fn, bag)
        if not ok then return nil end
        if (tonumber(free) or 0) > 0 then return true end
    end
    return false
end

-- Until the bags have room, a list the player closed stays closed, or it would return at every loot
-- window.
function P.lootEdge(state)
    if state.waved ~= nil and P.anyFree() == true then state.waved = nil end
end

-- The player closed a list that a full-bags error opened. What waited then, and what could be
-- combined, does not bring it back.
function P.waveOff()
    local r = P.reading()
    local waved = P.state.waved or { value = 0, pairs = {} }
    if r.bestLoot ~= nil then waved.value = math.max(waved.value, r.bestLoot.value) end
    for link in pairs(r.pairs) do waved.pairs[link] = true end
    P.state.waved = waved
end

-- Whether to show the list again after that: a quest item that does not fit, a drop worth more than
-- any waved off, or a new pair to combine.
function P.comesBack(waved)
    local r = P.reading()
    if r.questLoot ~= nil and not r.questLoot.item.fits then return true end
    local best = r.bestLoot
    if best ~= nil and best.beats and best.value > waved.value then return true end
    for link in pairs(r.pairs) do
        if not waved.pairs[link] then return true end
    end
    return false
end

-- Also true when the client cannot say.
function P.fighting()
    local kit = BBB.ActionKit
    return type(kit) ~= "table" or not callable(kit.inCombat) or kit.inCombat("closed")
end

function P.raise(state)
    if state.waved ~= nil and not P.comesBack(state.waved) then return end
    P.ask("show", "loot")
end

P.HANDLERS = {
    LOOT_OPENED = function(state)
        state.lootOpen, state.asked = true, false
        P.lootEdge(state)
        P.sync()
        P.changed()
    end,
    LOOT_CLOSED = function(state)
        state.lootOpen = false
        P.lootEdge(state)
        if state.shown and state.shownBy == "loot" then
            state.shown, state.shownBy = false, nil
            P.sync()
            state.generation = state.generation + 1
            P.ask("hide")
            return
        end
        P.sync()
        P.changed()
    end,
    UI_ERROR_MESSAGE = function(state, _, message)
        if not state.lootOpen or state.shown then return end
        if not P.fullBags(message) or not BBB:BagSpaceAutoShown() then return end
        if P.fighting() then
            state.asked = true
            P.sync()
            return
        end
        P.raise(state)
    end,
    PLAYER_REGEN_ENABLED = function(state)
        if not state.asked or P.fighting() then return end
        state.asked = false
        P.sync()
        if state.lootOpen and not state.shown and BBB:BagSpaceAutoShown()
            and P.anyFree() ~= true then
            P.raise(state)
        end
    end,
    GET_ITEM_INFO_RECEIVED = function(state, itemId, loaded)
        local id = tonumber(itemId)
        -- A refused item is no news, and drawing the list again would only ask for it again. It can still come.
        if id == nil or not state.waiting[id] or loaded == false then return end
        state.waiting[id] = nil
        P.changed()
    end,
}

function P.onEvent(_, event, ...)
    local handler = P.HANDLERS[event]
    if handler ~= nil then return handler(P.state, ...) end
    if P.state.shown then P.changed() end
end

do
    local create = rawget(_G, "CreateFrame")
    local ok, frame = false, nil
    if callable(create) then ok, frame = pcall(create, "Frame") end
    if ok and type(frame) == "table" then
        P.events = frame
        pcall(frame.SetScript, frame, "OnEvent", P.onEvent)
        P.sync()
    end
end

-- ── The seam the frame takes ────────────────────────────────────────────────

--- BagSpace.rank's answer with the bags' counts. `pricesOpen`: something carried or waiting has an
--- auction figure. `noPrices`: P.noPrices's word for why none could. `room`: the drop fits as it
--- is.
shared.reading = P.reading

function shared.versionName(stack)
    if type(stack) ~= "table" then return nil end
    return P.versionName(stack.itemId, stack.link)
end

--- The press acts on this copy, never on a row that was repainted since.
function shared.freeze(row)
    if type(row) ~= "table" or type(row.stack) ~= "table" then return nil end
    return P.frozenOf(row)
end

function shared.freezeCombine(combine)
    if type(combine) ~= "table" or type(combine.from) ~= "table"
        or type(combine.to) ~= "table" then
        return nil
    end
    return { kind = "combine", itemId = combine.from.itemId, name = combine.from.name,
        maxStack = combine.from.maxStack, from = P.position(combine.from),
        to = P.position(combine.to) }
end

--- Whether `frozen` is still what the list picks by itself: the same pair, or the same stack at the
--- same figure.
function shared.stands(frozen, r)
    if frozen.kind == "combine" then
        local offer = r.combine
        return offer ~= nil and P.samePosition(frozen.from, offer.from)
            and P.samePosition(frozen.to, offer.to)
    end
    local pick = r.pick
    return pick ~= nil and P.samePosition(frozen, pick.stack) and frozen.loss == pick.loss
        and frozen.basis == pick.basis
end

--- Whether the drop can use the slot that `frozen` leaves empty.
function shared.frees(frozen, r)
    local at = frozen.kind == "combine" and frozen.from or frozen
    return r.drop ~= nil and (not at.reagentBag or r.drop.item.reagent == true)
end

function shared.slotFree(r)
    return r.drop ~= nil and (r.free > 0
        or (r.drop.item.reagent == true and (r.reagentFree or 0) > 0))
end

--- The drop that a press on `frozen` makes room for, or nil when it needs none, is not worth giving
--- up any stack or cannot use the slot. A stack the player picks against its mark still makes room. The
--- game must plainly say that the player can take it.
function shared.takeFor(frozen, r)
    local item = r.drop and r.drop.item or nil
    if item == nil or r.room or (r.notWorth and frozen.kind == "delete") or item.locked ~= false
        or item.link == nil or not shared.frees(frozen, r) then
        return nil
    end
    return { slot = item.slot, link = item.link }
end

--- On false, `context.frozen` is what stands there now, or nil when nothing can be offered in its
--- place.
function shared.revalidate(frozen, context)
    if type(frozen) ~= "table" then
        return false, { reason = "identity_unprovable", fields = {}, context = context }
    end
    if frozen.kind == "combine" then return P.revalidateCombine(frozen, context) end
    return P.revalidateDelete(frozen, context)
end

--- The source-and-age words of the figure `row` (a row, or a waiting drop with its item as `stack`) goes
--- by, or nil for a vendor's: a sale's age, or, as the tooltip has it, "disenchant" and its oldest price's.
function shared.ageText(row)
    if type(row) ~= "table" or row.basis == "vendor" or row.basis == nil then return nil end
    local stack = type(row.stack) == "table" and row.stack or {}
    if row.basis == "disenchant" then
        local age = BBB:AgeSinceText(stack.breakAt)
        return age and BBB.LocaleLabel("TOOLTIP_DISENCHANT", "disenchant") .. BBB.JoinSeparator() .. age or nil
    end
    local quote = stack.quote
    if type(quote) ~= "table" or not callable(BBB.PriceAgeText) then return nil end
    local ok, text = pcall(BBB.PriceAgeText, BBB, quote, row.basis == "market" and "market" or nil, true)
    if ok and type(text) == "string" and text ~= "" then return text end
    return nil
end

--- `how` is "loot" when a full-bags error opened the list; LOOT_CLOSED then closes it.
function shared.noteShown(how)
    P.state.shown = true
    P.state.shownBy = how == "loot" and "loot" or "command"
    P.state.generation = P.state.generation + 1
    P.sync()
end

--- `byPlayer`: the player closed it. If a full-bags error had opened it, what waited is waved off
--- (P.waveOff).
function shared.noteHidden(byPlayer)
    if byPlayer and P.state.shownBy == "loot" then P.waveOff() end
    P.state.shown, P.state.shownBy = false, nil
    P.sync()
end

BBB._bagSpaceShared = shared
