-- BagSpace.lua — which carried stacks cost the player least to give up when loot will not
-- fit: the bag walk, what is left out and why, the ranking by what is really lost, the
-- combine that loses nothing, the loot still waiting, the player's kept list and the
-- switch that lets a full-bags error bring the list up. Retail and WoW Forever only:
-- `_Mainline.toc` alone lists this file.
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

-- Profession tools and class reagents a player carries for good: Mining Pick, Blacksmith
-- Hammer, Skinning Knife, Arclight Spanner, Gyromatic Micro-Adjustor, the five runed rods,
-- Philosopher's Stone, Flint and Tinder, Salt Shaker, Thieves' Tools and the four totems.
BBB.BAG_SPACE_TOOL_IDS = {
    [2901] = true, [5956] = true, [7005] = true, [6219] = true, [10498] = true,
    [6218] = true, [6339] = true, [11130] = true, [11145] = true, [16207] = true,
    [9149] = true, [4471] = true, [15846] = true, [5060] = true,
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
    if s.link == nil or s.itemId == nil or (tonumber(s.count) or 0) < 1 or s.unsure then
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

function P.rowBefore(a, b)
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
    return not s.held and not s.locked and s.link ~= nil and s.itemId ~= nil
        and (tonumber(s.count) or 0) >= 1 and not s.refundable
        and type(s.maxStack) == "number" and s.maxStack > 1 and s.count < s.maxStack
end

-- The two smallest stacks of one link that fit in one, from the group with the lowest
-- item id, then the lowest source position.
function P.combineOf(stacks)
    local groups, links = {}, {}
    for _, s in ipairs(stacks) do
        if P.combinable(s) then
            local group = groups[s.link]
            if group == nil then
                group = {}
                groups[s.link] = group
                links[#links + 1] = s.link
            end
            group[#group + 1] = s
        end
    end
    local best
    for _, link in ipairs(links) do
        local group = groups[link]
        if #group >= 2 then
            table.sort(group, P.stackBefore)
            local from, to = group[1], group[2]
            -- Emptying the ordinary slot is the one that makes room for any loot.
            if from.reagentBag and not to.reagentBag then from, to = to, from end
            if from.count + to.count <= from.maxStack then
                if best == nil or from.itemId < best.from.itemId
                    or (from.itemId == best.from.itemId and (from.bag < best.from.bag
                        or (from.bag == best.from.bag and from.slot < best.from.slot))) then
                    best = { from = from, to = to }
                end
            end
        end
    end
    return best
end

-- What one waiting loot item is worth to compare against, or nil where it cannot be said.
function P.lootValue(item)
    local q = item.quality
    if item.locked == nil or item.neverListable or q == nil or q >= 3
        or (q >= 2 and (item.classId == 2 or item.classId == 4)) then
        return nil
    end
    local has = P.hasFigure(item)
    if has and item.versioned then return nil end
    local v = P.vendorOf(item)
    local value
    if has then
        value = math.max(P.auctionOf(item), v or 0)
    elseif q == 0 then
        value = v
    end
    if value ~= nil and value > 0 then return value end
    return nil
end

--- The ranking, with no client call and no clock. `stacks` are the walk's records;
--- `opts = { kept = { [itemId] = true }, toolIds = { [itemId] = true }, objectives =
--- { text, ... }, loot = nil | { lootItem, ... } }`. Answers `{ rows, combine, leftOut,
--- verdict, bestLoot, questLoot, unknownLoot }`: each row `{ stack, loss, basis, overLoot }`
--- cheapest first, `leftOut` a count per reason, `bestLoot` and `questLoot` each `{ item,
--- index, name, value }` or nil, `unknownLoot` the first waiting item whose value is
--- unknown, `{ item, index, name }`, or nil.
function BagSpace.rank(stacks, opts)
    stacks = type(stacks) == "table" and stacks or {}
    opts = type(opts) == "table" and opts or {}
    local kept = type(opts.kept) == "table" and opts.kept or {}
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
                rows[#rows + 1] = { stack = s, loss = loss, basis = basis, overLoot = false }
            end
        end
    end
    table.sort(rows, P.rowBefore)
    local combine = P.combineOf(stacks)

    local loot = type(opts.loot) == "table" and opts.loot or nil
    local remaining, allKnown, bestLoot, questLoot, unknownLoot = 0, true, nil, nil, nil
    for index, item in ipairs(loot or {}) do
        if item.locked ~= true then
            remaining = remaining + 1
            local value = P.lootValue(item)
            if value == nil then
                allKnown = false
                if unknownLoot == nil then
                    unknownLoot = { item = item, index = index, name = item.name }
                end
            elseif bestLoot == nil or value > bestLoot.value then
                bestLoot = { item = item, index = index, name = item.name, value = value }
            end
            if questLoot == nil and (item.quest or item.classId == 12) then
                questLoot = { item = item, index = index, name = item.name, value = value }
            end
        end
    end
    -- A stack in the reagent bag makes room for a reagent alone, so it is no answer to
    -- what is waiting.
    local cheapest
    for _, row in ipairs(rows) do
        if not row.stack.reagentBag then
            cheapest = row.loss
            break
        end
    end
    local verdict
    if loot == nil or remaining == 0 then
        verdict = "none"
    elseif questLoot ~= nil then
        verdict = "quest"
    elseif combine ~= nil then
        verdict = "combine"
    elseif bestLoot ~= nil and cheapest ~= nil and bestLoot.value > cheapest then
        verdict = "worth_more"
    elseif allKnown and cheapest ~= nil and bestLoot ~= nil and bestLoot.value <= cheapest then
        verdict = "leave_it"
    else
        verdict = "unknown"
    end
    if verdict == "worth_more" or verdict == "leave_it" then
        for _, row in ipairs(rows) do
            row.overLoot = not row.stack.reagentBag and row.loss >= bestLoot.value
        end
    end
    return { rows = rows, combine = combine, leftOut = leftOut, verdict = verdict,
        bestLoot = bestLoot, questLoot = questLoot, unknownLoot = unknownLoot }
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
    local bags = {}
    for bag = 0, count do
        if bag ~= reagent and P.plainBag(bag) then bags[#bags + 1] = bag end
    end
    return bags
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

-- Each protection read answers its value and whether it raised: a read that raised
-- proves nothing, so the stack is left out as unreadable. An absent read is no raise.
function P.hasLoot(api, bag, slot)
    if api.modern then
        local ok, info = pcall(api.info, bag, slot)
        if not ok then return false, true end
        return type(info) == "table" and info.hasLoot == true, false
    end
    local ok, _, _, _, _, _, lootable = pcall(api.info, bag, slot)
    if not ok then return false, true end
    return lootable == true, false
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

-- The item's name, bind type and class, once per walk.
function P.itemFacts(id, memo)
    local facts = memo.items[id]
    if facts ~= nil then return facts end
    facts = {}
    local byId = P.fn("C_Item", "GetItemNameByID")
    if byId ~= nil then
        local ok, name = pcall(byId, id)
        if ok and type(name) == "string" and name ~= "" then facts.name = name end
    end
    local info = P.fn("C_Item", "GetItemInfo", "GetItemInfo")
    if info ~= nil then
        local ok, name, _, _, _, _, _, _, _, _, _, _, _, _, bind = pcall(info, id)
        if ok then
            if facts.name == nil and type(name) == "string" and name ~= "" then facts.name = name end
            facts.bind = tonumber(bind)
        else
            facts.unsure = true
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

function P.questFlag(bag, slot)
    local fn = P.fn("C_Container", "GetContainerItemQuestInfo", "GetContainerItemQuestInfo")
    if fn == nil then return false, false end
    local ok, isQuest, questId = pcall(fn, bag, slot)
    if not ok then return false, true end
    if type(isQuest) == "table" then isQuest, questId = isQuest.isQuestItem, isQuest.questID end
    return isQuest == true or (tonumber(questId) or 0) > 0, false
end

function P.inSet(bag, slot)
    local fn = P.fn("C_Container", "GetContainerItemEquipmentSetInfo",
        "GetContainerItemEquipmentSetInfo")
    if fn == nil then return false, false end
    local ok, inSet = pcall(fn, bag, slot)
    if not ok then return false, true end
    return inSet == true, false
end

function P.refundable(bag, slot, location)
    local raised = false
    local fn = P.fn("C_Container", "GetContainerItemPurchaseInfo", "GetContainerItemPurchaseInfo")
    if fn ~= nil then
        local ok, info, _, seconds = pcall(fn, bag, slot, false)
        if ok then
            if type(info) == "table" then seconds = info.refundSeconds end
            if (tonumber(seconds) or 0) > 0 then return true, false end
        else
            raised = true
        end
    end
    local can = P.fn("C_Item", "CanBeRefunded")
    if can ~= nil and location ~= nil then
        local ok, answer = pcall(can, location)
        if ok and answer == true then return true, false end
        if not ok then raised = true end
    end
    return false, raised
end

-- What the stack brings, once per item and count per walk.
function P.saleFigures(id, link, count, memo)
    local key = tostring(link or id) .. "#" .. tostring(count)
    local held = memo.figures[key]
    if held == nil then
        held = {}
        if callable(BBB.StackSaleFigures) then
            local ok, vendor, figures = pcall(BBB.StackSaleFigures, BBB, id, link, count)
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

-- On WoW Forever an item the shipped suffix table does not list comes in no variants, so
-- the item's figures are its own whatever its link carries.
function P.foreverPlain(id)
    local rolls, getVersion = BBB.ItemRollsSuffixes, BBB.GetGameVersion
    if id == nil or not callable(rolls) or not callable(getVersion) then return false end
    local okVersion, version = pcall(getVersion, BBB)
    if not okVersion or version ~= "forever" then return false end
    local ok, listed = pcall(rolls, BBB, id)
    return ok and listed == false
end

-- Whether a held leveling route keeps the stack (Leveling.lua, WoW Forever), read once a walk.
function P.routeKept(bag, slot, memo)
    if type(memo) ~= "table" then return false end
    if memo.keep == nil then
        local ok, walk = false, nil
        if callable(BBB.LevelingKeptStacks) then ok, walk = pcall(BBB.LevelingKeptStacks, BBB) end
        memo.keep = ok and type(walk) == "table" and type(walk.kept) == "table" and walk or false
    end
    local row = memo.keep and memo.keep.kept[bag]
    return type(row) == "table" and row[slot] ~= nil
end

-- One slot as the ranking takes it, or nil for an empty slot. `light` reads identity and
-- the stack size alone.
function P.readStack(api, bag, slot, memo, light)
    local ok, read = pcall(BBB.Containers.readSlot, api, bag, slot)
    if not ok or read == nil then return nil end
    local r = { bag = bag, slot = slot, link = read.link, itemId = read.itemId,
        count = read.count, locked = read.locked == true, quality = read.quality,
        bound = read.bound == true, noValue = read.noValue == true,
        versioned = read.readable == false or read.variant ~= nil }
    local location, locationRaised = P.location(bag, slot)
    local guid, guidRaised = P.guidAt(location)
    r.guid, r.unsure = guid, locationRaised or guidRaised
    r.held = BBB.Containers.playerHeld(bag, slot)
    r.route = P.routeKept(bag, slot, memo)
    if r.link ~= nil then r.maxStack = P.maxStackOf(r.link, memo) end
    local id = P.whole(r.itemId, 1, P.MAX_ITEM_ID)
    r.itemId = id
    if r.versioned and P.foreverPlain(id) then r.versioned = false end
    if light or id == nil then return r end
    local facts = P.itemFacts(id, memo)
    r.name, r.classId, r.subclassId = facts.name, facts.classId, facts.subclassId
    local quest, questRaised = P.questFlag(bag, slot)
    r.quest = facts.bind == P.BIND_QUEST or quest
    local setRaised, refundRaised, lootRaised
    r.inSet, setRaised = P.inSet(bag, slot)
    r.refundable, refundRaised = P.refundable(bag, slot, location)
    r.hasLoot, lootRaised = P.hasLoot(api, bag, slot)
    local listableRaised = false
    if callable(BBB.SlotNeverListable) then
        local okListable, never = pcall(BBB.SlotNeverListable, BBB, bag, slot, id, read.bound,
            memo.listable)
        r.neverListable = okListable and never == true
        listableRaised = not okListable
    else
        r.neverListable = false
    end
    r.unsure = r.unsure or facts.unsure == true or questRaised or setRaised or refundRaised
        or lootRaised or listableRaised
    if r.count >= 1 then
        local vendor, figures = P.saleFigures(id, r.link, r.count, memo)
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

-- The open loot window's items (coin and currency are not items). Nothing here takes one.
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
                    item.count = P.whole(qty, 1, math.huge)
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
                item.classId = P.itemFacts(id, memo).classId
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

function P.keptSet()
    local set = {}
    local section = P.section()
    local list = section and P.storedKept(section)
    for _, id in ipairs(list or {}) do set[id] = true end
    return set
end

function P.storeKept(section, list)
    local copy = {}
    for i = 1, #list do copy[i] = list[i] end
    if #copy == 0 then copy = nil end
    if not pcall(P.assign, section, "spaceKept", copy) then return false end
    for _, fn in ipairs(P.keptListeners) do pcall(fn) end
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

P.state = { lootOpen = false, shown = false, shownBy = nil, closedUntilFree = false,
    generation = 0, waiting = {}, registered = {}, last = nil }

function P.opts(memo, withLoot)
    return { kept = P.keptSet(), toolIds = BBB.BAG_SPACE_TOOL_IDS or {},
        objectives = P.objectives(),
        loot = (withLoot and P.state.lootOpen) and P.readLoot(memo) or nil }
end

function P.walk()
    local memo = P.newMemo()
    local stacks, free, slots = {}, 0, 0
    local api = P.readApi()
    if api ~= nil then
        for _, bag in ipairs(P.walkedBags()) do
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
    local result = BagSpace.rank(stacks, opts)
    result.free, result.slots, result.loot = free, slots, opts.loot
    result.reagentFree, result.reagentSlots = reagentFree, reagentSlots
    result.loading = result.leftOut.loading ~= nil
    result.pricesOpen = memo.anyFigure == true
    return result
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
        itemId = s.itemId, name = s.name, count = s.count, loss = row.loss,
        basis = row.basis, quote = s.quote }
end

function P.position(s)
    return { bag = s.bag, slot = s.slot, link = s.link, guid = s.guid, count = s.count }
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
            now = record and (record.name or record.link) or nil, kind = "text" } },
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
--- toCount, fromLocked, toLocked, maxStack }`, an empty slot's fields nil.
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

P.SHOWN_EVENTS = { "LOOT_SLOT_CLEARED", "BAG_UPDATE_DELAYED", "GET_ITEM_INFO_RECEIVED",
    "MERCHANT_SHOW", "MERCHANT_CLOSED", "QUEST_LOG_UPDATE" }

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

-- Registration only: an unreadable switch keeps the loot edges heard, and the show itself
-- asks the switch again.
function P.lootWanted()
    if P.state.shown then return true end
    return P.section() == nil or BBB:BagSpaceAutoShown()
end

function P.sync()
    local state = P.state
    -- A lock pressed or released moves what the list offers with no bag event: heard once,
    -- here, because the lock loads after this file.
    local C = BBB.Containers
    if not P.lockHeard and type(C) == "table" and callable(C.onLockChange) then
        P.lockHeard = C.onLockChange(P.changed)
    end
    local loot = P.lootWanted()
    if not loot then state.lootOpen = false end
    P.want("LOOT_OPENED", loot)
    P.want("LOOT_CLOSED", loot)
    P.want("UI_ERROR_MESSAGE", loot and state.lootOpen)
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

-- A list the player closed stays down until the bags have room again, so looting with
-- full bags does not bring it back at every loot window.
function P.lootEdge(state)
    if state.closedUntilFree and P.anyFree() == true then state.closedUntilFree = false end
end

P.HANDLERS = {
    LOOT_OPENED = function(state)
        state.lootOpen = true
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
        if not state.lootOpen or state.shown or state.closedUntilFree then return end
        if not P.fullBags(message) or not BBB:BagSpaceAutoShown() then return end
        local kit = BBB.ActionKit
        if type(kit) ~= "table" or not callable(kit.inCombat) or kit.inCombat("closed") then
            return
        end
        P.ask("show", "loot")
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

--- The list as it stands: `{ rows, combine, leftOut, verdict, bestLoot, questLoot,
--- unknownLoot, free, slots, loot, loading, pricesOpen }`; `pricesOpen` says whether any
--- carried or waiting item has an auction figure.
shared.reading = P.reading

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

--- The frame says it is hidden; `byPlayer` keeps a full-bags error from bringing it back
--- until a loot window opens or closes with a free slot in the bags. `/bbb space` still
--- shows it.
function shared.noteHidden(byPlayer)
    P.state.shown, P.state.shownBy = false, nil
    if byPlayer then P.state.closedUntilFree = true end
    P.sync()
end

BBB._bagSpaceShared = shared
