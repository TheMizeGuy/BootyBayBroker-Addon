-- BagSpace.lua — which carried stacks cost the player least to give up when loot will not
-- fit: the bag walk, what is left out and why, the ranking by what is really lost with the
-- character's own supplies last, the combine that loses nothing, the loot still waiting and
-- the one drop the list is for, the player's kept list and when a full-bags error brings the
-- list up. Retail and WoW Forever only: `_Mainline.toc` alone lists this file.
--
-- It reads prices only through BBB:StackSaleFigures (the player's own sources) and moves
-- nothing. Its figure-carrying reads are on BBB._bagSpaceShared, which the frame takes at
-- load; the public names here carry no figure.

local _, BBB = ...

local P = {}

-- Ceilings on what the client may claim, clear of any real client.
P.MAX_SLOTS = 400
P.MAX_QUESTS = 200
P.MAX_OBJECTIVES = 40
P.MAX_LOOT = 100
P.MAX_ITEM_ID = 2 ^ 31 - 1
-- The kept list's structural ceiling: a stored cap (AppData.lua included) cannot raise it
-- past what the SavedVariables budget measured.
P.KEPT_CEILING = 200
P.KEPT_POSITIONS = 400
-- Enum.LootSlotType.Item.
P.LOOT_SLOT_ITEM = 1
-- GetItemInfo's bind type for a quest item.
P.BIND_QUEST = 4
-- How far under the character's level a consumable's own level may lie and still be a supply.
P.SUPPLY_LEVELS = 15

-- Profession tools and class reagents a player carries for good. First every item the game's own
-- tables give a tool's category, by profession: what serves as an Arclight Spanner is one,
-- whatever its name (test_bound_gear.lua holds the list to that table). Then Flint and Tinder,
-- Salt Shaker, Thieves' Tools and the four totems.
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

-- What a vendor pays for the stack as the ranking counts it: nothing where the slot says
-- the stack has no value.
function P.vendorOf(s)
    if s.noValue then return 0 end
    return s.vendor
end

-- The larger of the auction figures present, or nil.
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

-- Why a stack is left out, the first rung that holds, or nil.
function P.leftOutReason(s, kept, toolIds, objectives)
    if s.held then return "player_locked" end
    if s.locked then return "locked" end
    if s.link == nil or s.itemId == nil or (tonumber(s.count) or 0) < 1 or s.unsure or kept == false then
        return "unreadable"
    end
    if s.quality == nil or s.vendor == nil or s.name == nil then return "loading" end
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
    local auction = P.auctionOf(s) or 0
    if math.max(auction, P.vendorOf(s)) <= 0 then return "no_value" end
    if not has and s.quality ~= 0 then return "unpriced" end
    return nil
end

-- A candidate's loss and its basis, or nil for a stack neither left out nor a candidate.
function P.lossOf(s)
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

-- What the character uses up itself, by the client's own item classes: food, potions, bandages
-- and the like whose level is no more than SUPPLY_LEVELS under the character's (or that have
-- none, or where either cannot be read), ammunition, and the reagents spells take (their own
-- class, or Miscellaneous's Reagent kind, where WoW Forever files nearly all of them; a grey there
-- is junk). Answers "consumable", "ammunition" or "reagent", or nil for anything else.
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

-- A weapon or a piece of armour: what it is worth to its wearer, or for its look, is in no price a
-- vendor pays.
function P.isGear(s) return s.classId == 2 or s.classId == 4 end

-- By `tier`: what the character uses itself after everything else, and any stack whose slot the
-- waiting drop cannot use after that; within one, what costs least to give up first.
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

-- Whether merging two stacks of one link loses nothing: no refund, and both bound or neither.
function P.mergeable(a, b)
    if a.unsure or b.unsure or a.refundable or b.refundable then return false end
    return (a.bound == true) == (b.bound == true)
end

-- A pair of the part stacks in `group` (one link's, all bound or none, smallest first) that fits in
-- one: the smallest of an ordinary bag onto the smallest other, which frees a slot any loot can use,
-- else, with `reagentRoom`, the smallest onto the next, which frees one of the reagent bag's.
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

-- The pair to combine, one that frees an ordinary slot first, then the lowest item id's, then
-- the lowest source position; beside it the links of every pair on offer.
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

-- The least one waiting loot item is worth, on what figure ("buyout", "market" or "vendor"),
-- and whether that is all it is worth. A rare, gear that is no junk (what a piece is worth to its
-- looter is no price), a version priced only as its item, an item with no auction figure and one
-- that can never be listed are worth at least that: the list may call such a drop worth more,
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
    if worth <= 0 then return nil, nil, false end
    return worth, basis, item.locked ~= nil and quality ~= nil and quality < 3
        and (quality == 0 or not P.isGear(item)) and not item.neverListable
        and (own or (not has and quality == 0))
end

-- The least a slot costs among `rows`: any slot for a crafting reagent, one of an ordinary bag for
-- anything else. The character's own supplies count only where nothing else could go.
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

-- What waits in the loot window against the rows: the drop the list is for, the best known,
-- the quest item and the first with no figure at all, how many the player can take, and
-- whether every one is known to be worth no more than some stack it could replace. The drop is
-- the quest item, else the most valuable worth more than such a stack, else the dearest worth at
-- least its figure, else the one with no figure, else the most valuable: the press takes it, so
-- one known to be worth too little comes last. An item that goes in the bags as they are needs no
-- slot, so it counts only where no other waits.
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

--- The ranking, with no client call and no clock. `stacks` are the walk's records;
--- `opts = { kept = { [itemId] = true }, toolIds = { [itemId] = true }, objectives =
--- { text, ... }, level = <the character's, or nil>, loot = nil | { lootItem, ... } }`; `kept`
--- false is a list that cannot be read, which may name any stack.
--- Answers `{ rows, combine, pairs, leftOut, verdict, drop, pick, bestLoot, questLoot,
--- unknownLoot }`: each row `{ stack, loss, basis, overLoot, supply }`, cheapest first with the
--- character's supplies after everything else and last what frees no slot the drop can use;
--- `pairs` the links of every pair to combine; `leftOut` a count per reason; `drop` what waits
--- that the list is for, as `bestLoot`, `questLoot` and `unknownLoot` are nil or `{ item, index,
--- name, value, basis, atLeast, beats }` (`atLeast`: it may be worth more than `value`); `pick`
--- the one row that may stand picked without the player's click: the first, where it is a grey at
--- its vendor price in an ordinary bag (gear only where the auction house is known to pay no
--- more), the drop is worth more and it is known not to fit as it is (a loot item's `fits`, and
--- `mayFit` where that cannot be told yet).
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

    local w = P.weigh(type(opts.loot) == "table" and opts.loot or nil, rows)
    local drop = w.drop
    local reagentRoom = drop == nil or drop.item.reagent == true
    local combine, offered = P.combineOf(stacks, reagentRoom)
    local verdict
    if w.waiting == 0 then
        verdict = "none"
    elseif w.quest ~= nil then
        verdict = "quest"
    elseif combine ~= nil then
        verdict = "combine"
    elseif w.best ~= nil and w.best.beats then
        verdict = "worth_more"
    elseif w.settled and not drop.item.fits then
        verdict = "leave_it"
    else
        verdict = "unknown"
    end

    local judged = (verdict == "worth_more" or verdict == "leave_it") and not drop.atLeast
    for _, row in ipairs(rows) do
        local usable = reagentRoom or not row.stack.reagentBag
        row.tier = (usable and 0 or 2) + (row.supply and 1 or 0)
        row.overLoot = judged and usable and row.loss >= drop.value
    end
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
        verdict = verdict, drop = drop, pick = pick, bestLoot = w.best, questLoot = w.quest,
        unknownLoot = w.unknown }
end

BBB.BagSpace = BagSpace

-- ── Client reads ────────────────────────────────────────────────────────────

-- A client function by callability: the namespace's member, else the bare global.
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

-- A value tainted code may keep and compare, or nil.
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

-- The character's level, or nil where the client gives no plain answer.
function P.level()
    return P.whole(BBB.PlainValue(BBB.ClientCall(rawget(_G, "UnitLevel"), "player")), 1, 255)
end

-- The carried bags the walk reads: the backpack and the equipped bags by index, never the
-- reagent bag (walked apart), and only those an ordinary item can go in.
function P.plainBag(bag)
    local fn = P.fn("C_Container", "GetContainerNumFreeSlots", "GetContainerNumFreeSlots")
    if fn == nil then return true end
    local ok, _, family = pcall(fn, bag)
    if not ok then return true end
    family = tonumber(family)
    return family == nil or family == 0
end

-- Those bags and, second, the equipped ones of a special kind (herbs, arrows).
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

-- The kinds of the `special` bags that have a slot free, as the client's family bits.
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

-- Whether a bag of one of `kinds` takes the item: the two share a bit, and a bag or a quiver goes
-- in none of them (MoveAdapter.lua's bagTakes, ItemLockSort.lua's L.fits). nil where the client has
-- not said the item's kind; a loaded item it names none for has none.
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

-- The reagent bag's container where the client has one, else nil.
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

-- A client's yes or no: true, false, or nil where it says neither plainly.
function P.flag(raw)
    local value = BBB.PlainValue(raw)
    if value == true or value == false then return value end
    return nil
end

-- Each protection read answers true, false, or nil where it raised or gave no plain answer: that
-- proves nothing, so the stack is left out as unreadable. A read the client lacks says no.

-- Whether the slot's own record says the stack is in use, is bound, and opens.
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

-- Whether a refund is still open for the stack. The first read answers nothing for an item that was
-- not bought.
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
    -- A static method defined with a colon: the table goes in as `self`.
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

-- The item's name, bind type, needed level, class and whether it is a crafting reagent, once
-- per walk; until the client has loaded the item, its class alone.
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

-- Whether the client still has to load the item, asked once per walk.
function P.requestLoad(id, memo)
    if memo.requested[id] then return end
    memo.requested[id] = true
    P.state.waiting[id] = true
    local fn = P.fn("C_Item", "RequestLoadItemDataByID")
    if fn ~= nil then pcall(fn, id) end
end

-- What the stack brings, once per item, count and `noValue` (its own flag, or nil for an item in
-- no slot of the bags) per walk.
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

function P.newMemo()
    return { items = {}, stacks = {}, figures = {}, requested = {}, listable = {} }
end

function P.onForever()
    local getVersion = BBB.GetGameVersion
    if not callable(getVersion) then return false end
    local ok, version = pcall(getVersion, BBB)
    return ok and version == "forever"
end

-- On WoW Forever an item the shipped suffix table does not list comes in no variants, so
-- the item's figures are its own whatever its link carries.
function P.foreverPlain(id)
    local rolls = BBB.ItemRollsSuffixes
    if id == nil or not callable(rolls) or not P.onForever() then return false end
    local ok, listed = pcall(rolls, BBB, id)
    return ok and listed == false
end

-- The full name of the version of `itemId` a link names ("... of the Bear"), and on WoW Forever
-- the part after the item's own name; nil for the plain item, which its id names.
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
    -- Without the quality icon a crafted piece's link draws in its name.
    local name = link:match("|h%[(.-)%]|h") or ""
    name = name:gsub("|A.-|a", ""):gsub("|T.-|t", ""):gsub("%s+$", "")
    if name == "" then return nil end
    return name
end

-- A stack's own name, its version's where it is one.
function P.fullName(s)
    return P.versionName(s.itemId, s.link) or s.name
end

-- Whether the character still needs the stack (Needs.lua, Retail and WoW Forever), read once a walk;
-- nil where that could not be read.
function P.routeKept(bag, slot, memo)
    if type(memo) ~= "table" then return false end
    if memo.keep == nil then
        local ok, walk = true, nil
        if callable(BBB.LevelingKeptStacks) then ok, walk = pcall(BBB.LevelingKeptStacks, BBB) end
        local read = ok and type(walk) == "table" and type(walk.kept) == "table"
        memo.keep = read and walk or false
        -- No walk at all says that nothing is needed; one that names a need it could not read holds all.
        memo.needUnread = not read and not (ok and walk == nil) or read and walk.unread == true
    end
    if memo.needUnread then return nil end
    local row = memo.keep and memo.keep.kept[bag]
    return type(row) == "table" and row[slot] ~= nil
end

-- One slot as the ranking takes it, or nil for an empty slot; one that does not read is a stack
-- nothing is known of, never a free slot. `light` reads what a merge asks alone: identity, the
-- stack size, whether it is bound and whether a refund is open.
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
    -- BoundGear.lua's reads (it loads after this file) know every way a client answers these two.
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
            -- Figures of this stack's own version price it as itself.
            if figures.exact then r.versioned = false end
            memo.anyFigure = true
        end
    end
    if r.name == nil or r.vendor == nil or r.quality == nil then P.requestLoad(id, memo) end
    return r
end

-- The quest log's item objectives, finished or not: an empty list where it cannot be read.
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

-- The open loot window's items (coin and currency are not items). Nothing in this file takes one.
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
                    if figures.exact then item.versioned = false end
                    memo.anyFigure = true
                end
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

-- The stored list as this build reads it, or nil and true where a stored value is there
-- that this build cannot read (and so may not replace).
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

-- The kept items by id, or false where the list cannot be read.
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
    -- No bag event follows, and the ring rests on this list (BagHighlight.lua).
    if callable(BBB.RequestBagMarks) then pcall(BBB.RequestBagMarks, BBB) end
    return true
end

P.keptListeners = {}
function BagSpace.onKeptChange(fn)
    if callable(fn) then P.keptListeners[#P.keptListeners + 1] = fn end
end

--- The items the player keeps off the list, by id, ascending. Second answer: true where
--- the list cannot be read (no settings section, or a stored value this build cannot
--- read), which the first answers as none.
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

--- Whether the kept list holds its cap, so a Keep would be refused `full`.
function BBB:BagSpaceKeptFull()
    local section = P.section()
    if section == nil then return false end
    local list, unreadable = P.storedKept(section)
    return not unreadable and #list >= P.keptCap()
end

--- Keep `itemId` off the list. Answers true, or false and `invalid`, `unreadable` or
--- `full`: past the cap nothing is added and nothing is let go.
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

--- Offer `itemId` on the list again. Answers true, or false and `invalid` or `unreadable`.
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

--- Does a full-bags error while looting bring the list up? False for an unreadable answer.
function BBB:BagSpaceAutoShown()
    local section = P.section()
    if section == nil then return false end
    local ok, value = pcall(P.fetch, section, "space")
    return ok and value ~= false
end

--- Switch it. Answers true, or false and `unreadable`.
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

-- `waved`: what the player's X waved off (P.waveOff), until the bags have room. `asked`: the bags
-- filled in a fight with this loot window open.
P.state = { lootOpen = false, shown = false, shownBy = nil, waved = nil, asked = false,
    generation = 0, waiting = {}, registered = {}, last = nil }

function P.opts(memo, withLoot)
    return { kept = P.keptSet(), toolIds = BBB.BAG_SPACE_TOOL_IDS or {},
        objectives = P.objectives(), level = P.level(),
        loot = (withLoot and P.state.lootOpen) and P.readLoot(memo) or nil }
end

-- Whether a waiting item goes in the bags as they are: a free slot it can use, one of a bag of its
-- own kind included (`kinds`), or part stacks of the same item with room for all of it. Where it
-- does not, the second answer is whether it may once the client has said what it has not yet.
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

-- Where no price is held for this house at all: "scan" where one of the player's own would bring
-- them, else "none". nil where prices are held, whether or not anything carried has one.
function P.noPrices()
    local ok, has = false, nil
    if callable(BBB.HasPrices) then ok, has = pcall(BBB.HasPrices, BBB) end
    if ok and has and BBB.IN_GAME_PRICE_DELIVERY_ENABLED ~= false then return nil end
    local read, cause = false, nil
    if callable(BBB.CraftNoFiguresCause) then read, cause = pcall(BBB.CraftNoFiguresCause, BBB) end
    return read and cause == "scan" and "scan" or "none"
end

-- One walk per frame instant, walked again only once something it read may have moved.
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

-- One stack read afresh and judged alone: the record and its row, or its reason.
function P.judge(bag, slot)
    local api = P.readApi()
    if api == nil then return nil end
    local memo = P.newMemo()
    local record = P.readStack(api, bag, slot, memo)
    if record == nil then return nil end
    if not P.isWalked(bag) then return record, nil, nil end
    if bag == P.reagentBag() then record.reagentBag = true end
    local result = BagSpace.rank({ record }, P.opts(memo, false))
    return record, result.rows[1], next(result.leftOut)
end

function P.frozenOf(row)
    local s = row.stack
    return { kind = "delete", bag = s.bag, slot = s.slot, link = s.link, guid = s.guid,
        itemId = s.itemId, name = P.fullName(s), count = s.count, loss = row.loss,
        basis = row.basis, quote = s.quote, reagentBag = s.reagentBag }
end

function P.position(s)
    return { bag = s.bag, slot = s.slot, link = s.link, guid = s.guid, count = s.count,
        reagentBag = s.reagentBag }
end

-- Whether a frozen position is still the stack `s`, unchanged.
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

--- The stack in (bag, slot) read afresh, with no figure: `{ link, guid, itemId, count,
--- locked, candidate, leftOut }`, or nil for an empty slot. `candidate` is whether the list
--- would offer it now, `leftOut` the reason it would not.
function BBB:BagSpaceStackIdentity(bag, slot)
    local record, row, why = P.judge(bag, slot)
    if record == nil then return nil end
    return { link = record.link, guid = record.guid, itemId = record.itemId,
        count = record.count, locked = record.locked, candidate = row ~= nil, leftOut = why }
end

--- Two slots read afresh for a combine: `{ fromLink, toLink, fromGuid, toGuid, fromCount,
--- toCount, fromLocked, toLocked, maxStack, apart }`, an empty slot's fields nil. `apart`: the two
--- stay two stacks, since a merge would bind one or lose a refund, or nothing says it would not.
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

-- The frame's hook: `shared.onAsk(kind, reason)`, kind "show", "hide" or "repaint".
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

-- Whether the full-bags error may matter. Registration only: an unreadable switch keeps it heard,
-- and the show itself asks the switch again.
function P.errorWanted()
    if P.state.shown then return true end
    return P.section() == nil or BBB:BagSpaceAutoShown()
end

function P.sync()
    local state = P.state
    -- A lock pressed or released, and what the character still needs, move what the list offers
    -- with no bag event: each heard once, here, because both load after this file.
    local C = BBB.Containers
    if not P.lockHeard and type(C) == "table" and callable(C.onLockChange) then
        P.lockHeard = C.onLockChange(P.changed)
    end
    -- So does a change of what the character still needs (Needs.lua, which loads later too).
    if not P.needHeard and callable(BBB.NeedsWatch) then P.needHeard = BBB:NeedsWatch(P.changed) end
    if not state.lootOpen then state.asked = false end
    -- Heard whatever the switch says: opened by hand over a loot window, the list is for its loot.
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

-- Whether a walked bag has a free slot: true, false, or nil where it cannot be read.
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

-- What the player waved off stays off until the bags have room again, so looting with full
-- bags does not bring the list back over it at every loot window.
function P.lootEdge(state)
    if state.waved ~= nil and P.anyFree() == true then state.waved = nil end
end

-- The player's X over a list a full-bags error brought up: what was waiting and what could be
-- combined then is waved off, with whatever an earlier X did.
function P.waveOff()
    local r = P.reading()
    local waved = P.state.waved or { value = 0, pairs = {} }
    if r.bestLoot ~= nil then waved.value = math.max(waved.value, r.bestLoot.value) end
    for link in pairs(r.pairs) do waved.pairs[link] = true end
    P.state.waved = waved
end

-- Whether what waits now is worth the list again after the X: a quest item with no room, a drop
-- worth more than the best one waved off and than some stack it could replace, or another pair.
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

-- Whether the client says the character is in a fight, one it cannot say included.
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
    GET_ITEM_INFO_RECEIVED = function(state, itemId)
        local id = tonumber(itemId)
        if id == nil or not state.waiting[id] then return end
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

--- The list as it stands: BBB.BagSpace.rank's answer with `free`, `slots`, `reagentFree`,
--- `reagentSlots`, `loot`, `loading`; `pricesOpen`, whether any carried or waiting item has an
--- auction figure; `noPrices`, why none could ("scan", the player's own is what is missing, or
--- "none"), nil where prices are held; and `room`, whether the drop fits as it is.
shared.reading = P.reading

--- The version a stack is, as P.versionName names it: its full name and the end of it that says
--- which, or nil for a plain item.
function shared.versionName(stack)
    if type(stack) ~= "table" then return nil end
    return P.versionName(stack.itemId, stack.link)
end

--- The selection a row's click captures; the press acts on it and never on a repainted row.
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

--- Whether the list's own pick `frozen` still is what the reading `r` stands picked: the same
--- pair, or the same grey at the same figure.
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

--- Whether the slot `frozen` leaves empty is one the drop of the reading `r` can use.
function shared.frees(frozen, r)
    local at = frozen.kind == "combine" and frozen.from or frozen
    return r.drop ~= nil and (not at.reagentBag or r.drop.item.reagent == true)
end

--- Whether a slot the drop of the reading `r` can use stands free.
function shared.slotFree(r)
    return r.drop ~= nil and (r.free > 0
        or (r.drop.item.reagent == true and (r.reagentFree or 0) > 0))
end

--- The drop a press on `frozen` makes room for, for the press to take once the bags show the
--- slot free: `{ slot, link }`, or nil where nothing waits, there is room as it is, the drop is
--- not worth a slot, the freed one is no use to it, or the game does not plainly say the player
--- can take it.
function shared.takeFor(frozen, r)
    local item = r.drop and r.drop.item or nil
    if item == nil or r.room or r.verdict == "leave_it" or item.locked ~= false or item.link == nil
        or not shared.frees(frozen, r) then
        return nil
    end
    return { slot = item.slot, link = item.link }
end

--- True, or false and the confirm kit's difference `{ reason, fields, context }`;
--- `context` is the caller's own with `frozen` replaced by what stands now (nil where
--- nothing can be offered in its place).
function shared.revalidate(frozen, context)
    if type(frozen) ~= "table" then
        return false, { reason = "identity_unprovable", fields = {}, context = context }
    end
    if frozen.kind == "combine" then return P.revalidateCombine(frozen, context) end
    return P.revalidateDelete(frozen, context)
end

--- A row's source-and-age words, or nil for a vendor figure.
function shared.ageText(row)
    if type(row) ~= "table" or row.basis == "vendor" or row.basis == nil then return nil end
    local quote = row.quote or (type(row.stack) == "table" and row.stack.quote) or nil
    if type(quote) ~= "table" or not callable(BBB.PriceAgeText) then return nil end
    local ok, text = pcall(BBB.PriceAgeText, BBB, quote,
        row.basis == "market" and "market" or nil, true)
    if ok and type(text) == "string" and text ~= "" then return text end
    return nil
end

--- The frame says it is shown: `how` is "loot" for a show the full-bags error asked for,
--- which LOOT_CLOSED takes down again, anything else for one the player asked for.
function shared.noteShown(how)
    P.state.shown = true
    P.state.shownBy = how == "loot" and "loot" or "command"
    P.state.generation = P.state.generation + 1
    P.sync()
end

--- The frame says it is hidden. `byPlayer`, over a list a full-bags error brought up, waves
--- off what was waiting: such an error brings the list back only for a quest item or something
--- better, until a loot window opens or closes with a free slot in the bags. `/bbb space` still
--- shows it.
function shared.noteHidden(byPlayer)
    if byPlayer and P.state.shownBy == "loot" then P.waveOff() end
    P.state.shown, P.state.shownBy = false, nil
    P.sync()
end

BBB._bagSpaceShared = shared
