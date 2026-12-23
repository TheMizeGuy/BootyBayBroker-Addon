-- Needs.lua — what this character still needs, so that no list that sells offers it (Retail and
-- WoW Forever): what its held leveling routes take (Leveling.lua, WoW Forever alone), what its
-- own craft queue takes from outside (CraftQueue.lua), what fills the crates it carries
-- (CraftFavor.lua, WoW Forever alone) and what its open quests ask for, read here off the quest
-- log. One answer under one switch for the bag ring, the tooltip's word, the merchant's two lists,
-- Auctioning, Bag space and the Destroy page. It reads no price and starts no solve.
local _, BBB = ...

local floor, max, min = math.floor, math.max, math.min
local sort, concat = table.sort, table.concat

local function callable(value) return type(value) == "function" end

local function whole(value, low)
    value = tonumber(value)
    if value == nil or value ~= value or value < low or value == math.huge
        or value ~= floor(value) then
        return nil
    end
    return value
end

local N = { serial = 0, toldAt = 0, watchers = {}, NONE = {}, slots = {}, hearsItems = false,
    quests = { dirty = true, byQuest = {}, byName = {}, since = {} }, failed = {}, unread = false }
-- Moves with every change of a carried slot or of a stack the player locked.
N.bags = 0

-- Ceilings on what the client may claim, as BagSpace.lua bounds its own walks.
N.MAX_QUESTS, N.MAX_OBJECTIVES, N.MAX_SLOTS = 200, 40, 400
N.PREF = "leveling.keep"
-- How long a quest that never read counts as one that may ask for anything, in seconds: its text comes
-- within a few, and one the client never fills in holds no goods back for good.
N.UNREAD_HOLDS = 60

function N.ask(name, ...)
    local fn = BBB[name]
    if not callable(fn) then return nil end
    local ok, a, b, c, d = pcall(fn, BBB, ...)
    N.failed[name] = not ok or nil
    if ok then return a, b, c, d end
    return nil
end

function N.on() return N.ask("Preference", N.PREF) ~= false end

function N.now()
    local clock = rawget(_G, "GetTime")
    if not callable(clock) then return nil end
    return tonumber(BBB.PlainValue(clock()))
end

-- ── What open quests ask for ────────────────────────────────────────────────

-- A name as the quest log and the item data both spell it: the client's own hard spaces and
-- wide colon as plain ones.
function N.spelled(text)
    text = text:gsub("\194\160", " "):gsub("\226\128\175", " "):gsub("\239\188\154", ":")
    return text
end

-- The item an objective's line names: the line less its count, on whichever side that stands
-- ("0/8 Linen Cloth", "Linen Cloth: 0/8"). "" while the client has not loaded the name, nil for
-- a line with words on both sides of the count.
function N.itemIn(text)
    text = N.spelled(text)
    local before, after = text:match("^(.-)%d+%s*/%s*%d+(.*)$")
    if before == nil then before, after = text, "" end
    before = before:gsub("^%s+", ""):gsub("[%s:%(%-]+$", "")
    after = after:gsub("^[%s:%)%-]+", ""):gsub("%s+$", "")
    if before ~= "" and after ~= "" then return nil end
    return before ~= "" and before or after
end

-- What one quest asks for, `{ [item name] = units }`: the whole amount of each item, gathered
-- already or not, since the quest takes it when it is handed in. nil where a line cannot be read
-- whole (a secret, a name still loading).
function N.asksFor(log, questId)
    local ok, list = pcall(log.GetQuestObjectives, questId)
    list = ok and BBB.PlainValue(list) or nil
    if type(list) ~= "table" then return nil end
    local out = {}
    for i = 1, min(#list, N.MAX_OBJECTIVES) do
        local line = list[i]
        local kind = type(line) == "table" and BBB.PlainValue(line.type) or nil
        if kind == nil then return nil end
        if kind == "item" then
            local text, units = BBB.PlainValue(line.text), BBB.PlainValue(line.numRequired)
            local name = type(text) == "string" and N.itemIn(text) or nil
            if type(text) ~= "string" or units == nil or name == "" then return nil end
            units = whole(units, 1)
            if name ~= nil and units ~= nil then out[name] = (out[name] or 0) + units end
        end
    end
    return out
end

-- The log read once after each change heard. A quest whose lines cannot be read whole keeps
-- what its last whole reading said, and a log that cannot be counted keeps every quest's. `since` says
-- when a quest that never read whole, or the log under "log", was first found so.
function N.readQuests()
    local Q, log = N.quests, rawget(_G, "C_QuestLog")
    Q.dirty = false
    if type(log) ~= "table" or not callable(log.GetNumQuestLogEntries)
        or not callable(log.GetQuestIDForLogIndex) or not callable(log.GetQuestObjectives) then
        return
    end
    local ok, entries = pcall(log.GetNumQuestLogEntries)
    entries = ok and whole(BBB.PlainValue(entries), 0) or nil
    if entries == nil then
        Q.since.log = Q.since.log or N.now()
        return
    end
    local byQuest, loading, since = {}, false, {}
    for index = 1, min(entries, N.MAX_QUESTS) do
        local read, id = pcall(log.GetQuestIDForLogIndex, index)
        local plain = read and BBB.PlainValue(id) or nil
        -- A header has no id; an id the client keeps to itself could be any quest's.
        if not read or (plain == nil and type(id) ~= "nil") then
            Q.since.log = Q.since.log or N.now()
            return
        end
        local questId = whole(plain, 1)
        if questId ~= nil then
            local asks = N.asksFor(log, questId)
            if asks == nil then loading = true end
            byQuest[questId] = asks or Q.byQuest[questId]
            if byQuest[questId] == nil then since[questId] = Q.since[questId] or N.now() end
        end
    end
    local byName = {}
    for _, asks in pairs(byQuest) do
        for name, units in pairs(asks) do
            local entry = byName[name] or { count = 0, quests = 0 }
            byName[name] = entry
            entry.count, entry.quests = entry.count + units, entry.quests + 1
        end
    end
    Q.byQuest, Q.byName, Q.since = byQuest, byName, since
    N.hearItems(loading)
end

-- While a line is loading, the item data that arrives next may complete it.
function N.hearItems(on)
    if N.frame == nil or N.hearsItems == on then return end
    N.hearsItems = on
    local method = on and N.frame.RegisterEvent or N.frame.UnregisterEvent
    if callable(method) then pcall(method, N.frame, "GET_ITEM_INFO_RECEIVED") end
end

-- The item's own name, never a stack's, which a version's suffix lengthens; nil while the
-- client has not loaded it.
function N.nameOf(id)
    local items = rawget(_G, "C_Item")
    local read = type(items) == "table" and items.GetItemNameByID or nil
    if not callable(read) then return nil end
    local ok, name = pcall(read, id)
    name = ok and BBB.PlainValue(name) or nil
    return type(name) == "string" and name ~= "" and N.spelled(name) or nil
end

-- ── The one answer ──────────────────────────────────────────────────────────

N.NOTHING = { needs = {}, direct = {}, makes = {}, slots = {}, keys = {} }

-- The queue's needs past the crafts `covered`; the last whole answer where this count raises, kept
-- under `key`. `carried`: the bags as this count read them, once for all it asks; `others(id)`: how much
-- of them goes elsewhere.
function N.queued(key, covered, carried, others)
    local needs, own = N.ask("CraftQueueNeeds", covered, carried, others)
    if type(needs) == "table" and type(own) == "table" then
        own.needs = needs
        N[key] = own
    end
    return N[key] or N.NOTHING
end

-- What the open quests ask for, as text: a count of the queue stands while it does.
function N.asks()
    local parts = {}
    for name, entry in pairs(N.quests.byName) do parts[#parts + 1] = name .. "=" .. entry.count end
    sort(parts)
    return concat(parts, "\n")
end

-- The routes' and the queue's needs by item, `{ routes, queue, name, buyRoutes, buyQueue }`. A queued
-- craft that is a step of a held route is in both counts, so the larger of the two stands: what the
-- route takes with the crafts past it, or what the whole queue does.
--
-- `buyRoutes` and `buyQueue` are what of it has to be bought: never the materials of a part where
-- nothing says the character will make it, nor a part the other of the two makes itself.
--
-- A part the bags hold for a quest or a crate, or for a route's other crafts, is none the queue can take:
-- it is still to be made, and its materials are needed.
function N.count(routes, crafts, makes)
    local out, covered, crates = {}, {}, N.ask("CrateNeeds") or {}
    for spell, n in pairs(crafts or {}) do covered["s:" .. spell] = n end
    N.asksAt = N.asks()
    local function handed(id)
        local name = N.asksAt ~= "" and N.nameOf(id) or nil
        local quest = name and N.quests.byName[name]
        return (quest and quest.count or 0) + (crates[id] or 0)
    end
    local all = N.queued("all", {}, nil, handed)
    local past = next(covered) ~= nil and N.queued("past", covered, all.carried, function(id)
        return handed(id) + (routes and routes[id] and routes[id].count or 0)
    end) or all
    for _, source in ipairs({ routes or {}, past.needs, all.needs }) do
        for id in pairs(source) do out[id] = out[id] or { routes = 0, queue = 0 } end
    end
    for id, entry in pairs(out) do
        local route = routes and routes[id]
        entry.routes, entry.name = route and route.count or 0, route and route.name
        entry.queue = max(past.needs[id] or 0, (all.needs[id] or 0) - entry.routes)
        local own = route and route.count - (route.maybe or 0) or 0
        local made = all.makes[id] or 0
        local buy = max(own + (past.direct[id] or 0) - made,
            (all.direct[id] or 0) - (makes and makes[id] or 0), 0)
        entry.buyRoutes = min(buy, max(0, own - made))
        entry.buyQueue = buy - entry.buyRoutes
    end
    -- The station and the tools a queued craft takes: one each, however many ask.
    for id in pairs(N.ask("LevelingToolsOf", all.keys, all.carried) or {}) do
        if not all.makes[id] then
            local entry = out[id] or { routes = 0, queue = 0, buyRoutes = 0, buyQueue = 0 }
            out[id] = entry
            if entry.routes + entry.queue < 1 then entry.queue = 1 end
            if entry.buyRoutes + entry.buyQueue < 1 then entry.buyQueue = 1 end
        end
    end
    -- What fills the crates in the bags (CraftFavor.lua).
    for id, units in pairs(crates) do
        out[id] = out[id] or { routes = 0, queue = 0, buyRoutes = 0, buyQueue = 0 }
        out[id].crates = units
    end
    all.carried, past.carried = nil, nil
    N.slots = {}
    for _, slot in ipairs(all.slots) do
        for _, id in ipairs(slot.tiers) do
            N.slots[id] = N.slots[id] or {}
            N.slots[id][#N.slots[id] + 1] = slot
        end
    end
    return out
end

-- Whether something the character may need could not be read: a source that raised with no earlier
-- answer to stand on, or a quest, or the whole log, that never read in its first minute.
function N.doubts()
    local failed = N.failed
    if failed.LevelingRouteNeeds or failed.CrateNeeds or (failed.CraftQueueNeeds and N.all == nil) then
        return true
    end
    local now = N.now()
    for _, at in pairs(N.quests.since) do
        if now ~= nil and now - at < N.UNREAD_HOLDS then return true end
    end
    return false
end

-- What is needed as it stands, into `N.byId` (N.count's) and `N.byName` (the quests'), and whether
-- some of it could not be read, into `N.unread`: counted again only where a source moved, or a second
-- after one that could not be read, and none with the switch off.
function N.look()
    local on = N.on()
    local routes, crafts, routesAt, makes, queueAt, recipesAt, rowsAt
    if on then
        routes, crafts, routesAt, makes = N.ask("LevelingRouteNeeds")
        queueAt, recipesAt, rowsAt = N.ask("CraftQueueSerial")
    end
    local now = N.now()
    local again = on and N.unread and now ~= nil and now - (N.askedAt or 0) >= 1
    -- The bags count too: a part they hold needs no materials.
    local stands = not again and N.byId ~= nil and N.wasOn == on and N.routesAt == routesAt
        and N.queueAt == queueAt and N.recipesAt == recipesAt and N.rowsAt == rowsAt
        and N.bagsAt == N.bags
    if stands and not (on and N.quests.dirty) and N.unread == (on and N.doubts()) then return end
    N.askedAt = now
    if on and (again or N.quests.dirty) then N.readQuests() end
    if not stands then
        N.byId = on and N.count(routes, crafts, makes) or {}
        N.wasOn, N.routesAt, N.queueAt = on, routesAt, queueAt
        N.recipesAt, N.rowsAt, N.bagsAt = recipesAt, rowsAt, N.bags
    end
    if on and stands and N.asksAt ~= N.asks() then N.byId = N.count(routes, crafts, makes) end
    N.byName = on and N.quests.byName or N.NONE
    N.unread = on and N.doubts()
    local parts = { N.unread and "unread" or nil }
    for id, entry in pairs(N.byId) do
        parts[#parts + 1] = id .. ":" .. entry.routes .. ":" .. entry.queue .. ":"
            .. (entry.crates or 0) .. ":" .. tostring(entry.name)
    end
    for name, entry in pairs(N.byName) do
        parts[#parts + 1] = name .. "=" .. entry.count .. ":" .. entry.quests
    end
    sort(parts)
    local sig, was = concat(parts, "\n"), N.sig or ""
    N.sig = sig
    if sig ~= was then
        N.serial = N.serial + 1
        N.soon()
    end
    if N.unread and next(N.quests.since) ~= nil then N.wait() end
end

-- One timer while a quest has not read: the client may never say another word of it, and the lists
-- hear that it holds nothing back any more.
function N.wait()
    if N.waiting then return end
    N.waiting = BBB.ClientAfter(N.UNREAD_HOLDS + 1, function()
        N.waiting = false
        N.check()
    end) and true or false
end

-- What each source needs of item `id`: the routes', the queue's and the quests' units, the
-- profession where one route alone needs it, how many quests ask, and the carried crates' units.
function N.of(id)
    local entry, quest = N.byId[id], nil
    if next(N.byName) ~= nil then
        local name = N.nameOf(id)
        quest = name and N.byName[name]
    end
    return entry and entry.routes or 0, entry and entry.queue or 0, quest and quest.count or 0,
        entry and entry.name, quest and quest.quests or 0, entry and entry.crates or 0
end

function N.total(id)
    local routes, queue, quests, _, _, crates = N.of(id)
    return routes + queue + quests + crates
end

-- `n` units in words: named by the one source that needs them, else as the player's own need.
-- `asking` is how many quests ask; `more`: the units still to buy, over a merchant's goods; `crates`:
-- the units carried crates take.
function N.text(n, routes, queue, name, asking, more, crates)
    n = BBB.GroupDigits(("%.0f"):format(n))
    crates = crates ~= nil and crates > 0
    if (routes > 0 and 1 or 0) + (queue > 0 and 1 or 0) + (crates and 1 or 0) + asking > 1 then
        if more then return BBB.FormatLabel("TOOLTIP_BUY_ANY", "You need %s more", n) end
        return BBB.FormatLabel("TOOLTIP_KEEP_ANY", "You need %s", n)
    elseif crates then
        if more then return BBB.FormatLabel("TOOLTIP_BUY_CRATE", "Crate needs %s more", n) end
        return BBB.FormatLabel("TOOLTIP_KEEP_CRATE", "Crate needs %s", n)
    elseif asking > 0 then
        if more then return BBB.FormatLabel("TOOLTIP_BUY_QUEST", "Quest needs %s more", n) end
        return BBB.FormatLabel("TOOLTIP_KEEP_QUEST", "Quest needs %s", n)
    elseif queue > 0 then
        if more then return BBB.FormatLabel("TOOLTIP_BUY_QUEUE", "Craft queue needs %s more", n) end
        return BBB.FormatLabel("TOOLTIP_KEEP_QUEUE", "Craft queue needs %s", n)
    elseif type(name) == "string" and name ~= "" then
        if more then return BBB.FormatLabel("TOOLTIP_BUY_ROUTE", "%s route needs %s more", name, n) end
        return BBB.FormatLabel("TOOLTIP_KEEP_ROUTE", "%s route needs %s", name, n)
    end
    if more then return BBB.FormatLabel("TOOLTIP_BUY_ROUTES", "Leveling routes need %s more", n) end
    return BBB.FormatLabel("TOOLTIP_KEEP_ROUTES", "Leveling routes need %s", n)
end

--- How many units of `itemId` this character still needs, summed over its held leveling routes,
--- its craft queue, its open quests and the crates it carries, and the words a surface says it in
--- ("Craft queue needs 40"): `count, text`. 0 and no words where nothing needs it or the player's
--- switch is off.
function BBB:NeedCount(itemId)
    local id = whole(itemId, 1)
    if id == nil then return 0 end
    N.look()
    local routes, queue, quests, name, asking, crates = N.of(id)
    local count = routes + queue + quests + crates
    if count < 1 then return 0 end
    return count, N.text(count, routes, queue, name, asking, nil, crates)
end

--- Whether an open quest asks for `itemId` by name, however much of it is carried: false where the
--- player's switch is off. BBB:NeedCount says how many are still needed.
function BBB:QuestAsksFor(itemId)
    local id = whole(itemId, 1)
    if id == nil then return false end
    N.look()
    local _, _, _, _, asking = N.of(id)
    return asking > 0
end

--- What still needs `itemId`: "route", "queue", "crate" or "quest" (one of each, however many
--- units), "several" where more than one does, nil where nothing does.
function BBB:NeedSource(itemId)
    local id = whole(itemId, 1)
    if id == nil then return nil end
    N.look()
    local routes, queue, _, _, asking, crates = N.of(id)
    local sources = (routes > 0 and 1 or 0) + (queue > 0 and 1 or 0) + (crates > 0 and 1 or 0) + asking
    if sources == 0 then return nil end
    if sources > 1 then return "several" end
    return routes > 0 and "route" or queue > 0 and "queue" or crates > 0 and "crate" or "quest"
end

--- A number that moves whenever what is needed does.
function BBB:NeedSerial()
    N.look()
    return N.serial
end

function N.first(a, b)
    if a.count ~= b.count then return a.count > b.count end
    return a.order < b.order
end

--- The carried stacks that cover the need, read now: `{ kept = { [bag] = { [slot] = itemId } },
--- surplus = { [itemId] = units carried past the need }, need = { [itemId] = count }, unread }`, or
--- nil where nothing is needed. `unread` is true while something the character may need could not be
--- read (a quest just accepted, a source that raised), so any other stack may be needed too; it is
--- asked again. Stacks the player locked meet the need first, then bound stacks,
--- kept while they meet it, then the largest stacks (bag order between equals) until it is
--- met, so every stack past it is whole. Read it only: the bags are walked once a frame, and again
--- once a slot, a lock or a need moved, however many stacks ask.
function BBB:NeededStacks()
    N.look()
    if next(N.byId) == nil and next(N.byName) == nil and not N.unread then return nil end
    local now, last = N.now(), N.walked
    if last ~= nil and now ~= nil and last.at == now and last.serial == N.serial
        and last.bags == N.bags then
        return last.out
    end
    local C = BBB.Containers
    if type(C) ~= "table" or not callable(C.carriedBags) or not callable(C.numSlots)
        or not callable(C.slotItem) then
        return nil
    end
    local needs, found, order = {}, {}, 0
    for _, bag in ipairs(C.carriedBags()) do
        local okSlots, slots = pcall(C.numSlots, bag)
        slots = okSlots and whole(BBB.PlainValue(slots), 0) or 0
        for slot = 1, min(slots, N.MAX_SLOTS) do
            local ok, id, count, bound = pcall(C.slotItem, bag, slot)
            id = ok and whole(BBB.PlainValue(id), 1) or nil
            if id ~= nil and needs[id] == nil then needs[id] = N.total(id) end
            count = id ~= nil and needs[id] > 0 and whole(BBB.PlainValue(count), 1) or nil
            if count then
                order = order + 1
                local list = found[id] or {}
                found[id] = list
                list[#list + 1] = { bag = bag, slot = slot, count = count, order = order,
                    bound = BBB.PlainValue(bound) == true,
                    held = callable(C.playerHeld) and C.playerHeld(bag, slot) == true }
            end
        end
    end
    local out = { kept = {}, surplus = {}, need = {}, unread = N.unread or nil }
    for id in pairs(N.byId) do out.need[id] = N.total(id) end
    for id, list in pairs(found) do
        local left, total = needs[id], 0
        out.need[id] = left
        for _, st in ipairs(list) do
            total = total + st.count
            if st.held then left = left - st.count end
        end
        sort(list, N.first)
        -- A bound stack is offered elsewhere (the Destroy page, outgrown gear at a merchant),
        -- so it is kept as any other, before them.
        for pass = 1, 2 do
            for _, st in ipairs(list) do
                if not st.held and st.bound == (pass == 1) and left > 0 then
                    left = left - st.count
                    local row = out.kept[st.bag] or {}
                    out.kept[st.bag] = row
                    row[st.slot] = id
                end
            end
        end
        out.surplus[id] = total > needs[id] and total - needs[id] or 0
    end
    N.walked = { at = now, serial = N.serial, bags = N.bags, out = out }
    return out
end

-- What this account holds of item `id`, as the Materials tab counts what is short: the bags as
-- they stand, then the banks, the mailbox and the other characters (`places`, N.places'). nil where
-- the client gives no count.
function N.held(id, places)
    local items = rawget(_G, "C_Item")
    local read = type(items) == "table" and items.GetItemCount or nil
    if not callable(read) then return nil end
    local ok, bags = pcall(read, id)
    bags = ok and whole(BBB.PlainValue(bags), 0) or nil
    if bags == nil then return nil end
    local place = places[id] or {}
    return bags + (tonumber(place.bank) or 0) + (tonumber(place.alts) or 0)
end

-- What stands outside the bags of item `id` and of every other quality that fills a slot of the
-- queue with it, asked again once a second while one item is hovered.
function N.places(id)
    local memo, now = N.stored, N.now()
    if memo == nil or memo.id ~= id or now == nil or now < memo.at or now - memo.at >= 1 then
        local wanted = { [id] = true }
        for _, slot in ipairs(N.slots[id] or {}) do
            for _, other in ipairs(slot.tiers) do wanted[other] = true end
        end
        memo = { id = id, at = now or 0, places = N.ask("CraftStoredCounts", wanted) or {} }
        N.stored = memo
    end
    return memo.places
end

-- What of item `id` has to be bought before what is held comes off it: the routes', the queue's, the
-- quests' and the carried crates' units.
function N.toBuy(id)
    local entry, _, _, quests = N.byId[id], N.of(id)
    return entry and entry.buyRoutes or 0, entry and entry.buyQueue or 0, quests,
        entry and entry.crates or 0
end

-- Units of item `id` the queue's slots need no more, since another quality held fills them: of each,
-- what is held past everything else that takes it.
function N.filled(id, places)
    local units = 0
    for _, slot in ipairs(N.slots[id] or {}) do
        local left = slot.times
        for _, other in ipairs(slot.tiers) do
            if other ~= id and left > 0 then
                local routes, queue, quests, crates = N.toBuy(other)
                local taken = max(0, routes + queue + quests + crates - slot.times * slot.per[other])
                local spare = max(0, (N.held(other, places) or 0) - taken)
                local fills = min(left, floor(spare / slot.per[other]))
                left, units = left - fills, units + fills * slot.per[id]
            end
        end
    end
    return units
end

--- How many units of `itemId` are still to buy, and the words for it over a merchant's goods ("Craft
--- queue needs 40 more"): `count, text`; 0 and no words where none is, or what is held cannot be
--- read. Less than BBB:NeedCount's need by what the account holds, any quality that fills a slot of
--- the queue counted, and by the materials of parts it holds or may yet get another way.
function BBB:NeedToBuy(itemId)
    local id = whole(itemId, 1)
    if id == nil then return 0 end
    N.look()
    local routes, queue, quests, crates = N.toBuy(id)
    local count = routes + queue + quests + crates
    if count < 1 then return 0 end
    local places = N.places(id)
    local held = N.held(id, places)
    held = held and held + N.filled(id, places)
    if held == nil or held >= count then return 0 end
    local _, _, _, name, asking = N.of(id)
    return count - held, N.text(count - held, routes, queue, name, asking, true, crates)
end

-- ── The names the selling surfaces ask by ───────────────────────────────────
-- From when the leveling routes alone were kept.

--- `BBB:NeedCount`'s count, and the profession's name where one leveling route alone needs the
--- item: `count, name`.
function BBB:LevelingKeepCount(itemId)
    local id = whole(itemId, 1)
    if id == nil then return 0 end
    N.look()
    local routes, queue, quests, name, _, crates = N.of(id)
    local count = routes + queue + quests + crates
    if count < 1 then return 0 end
    return count, count == routes and name or nil
end

--- `BBB:NeedCount`'s words; nil where nothing needs the item.
function BBB:LevelingKeepText(itemId)
    return (select(2, self:NeedCount(itemId)))
end

--- Every item needed, `{ [itemId] = count }`, a table of the caller's own; an item a quest alone
--- asks for only while it is carried, since the quest log names it and gives no id.
function BBB:LevelingKeeps()
    local walk, out = self:NeededStacks(), {}
    for id, count in pairs(walk and walk.need or {}) do out[id] = count end
    return out
end

function BBB:LevelingKeepSerial() return self:NeedSerial() end

function BBB:LevelingKeptStacks() return self:NeededStacks() end

-- ── Telling the lists ───────────────────────────────────────────────────────

-- On the next frame, however many ask: another look, and the lists on screen told where what is
-- needed moved since they last were. Never from inside a surface's own read.
function N.soon()
    if N.due then return end
    N.due = BBB.ClientAfter(0, N.check) and true or false
end

function N.check()
    pcall(N.look)
    N.due = false
    if N.toldAt == N.serial then return end
    N.toldAt = N.serial
    N.ask("RequestBagMarks")
    N.ask("AHPostMarkDirty")
    N.ask("AuctioningRefresh")
    for i = 1, #N.watchers do pcall(N.watchers[i]) end
end

--- For a source with no listener of this file's own (a write to the craft queue, the switch):
--- the lists on screen follow on the next frame. Before anything asked, nothing rests on it.
function BBB:NeedsChanged()
    if N.byId ~= nil then N.soon() end
end

--- `fn()` after what is needed moved, for a list this file does not name.
function BBB:NeedsWatch(fn)
    if not callable(fn) then return false end
    N.watchers[#N.watchers + 1] = fn
    return true
end

do
    local create = rawget(_G, "CreateFrame")
    local ok, frame = false, nil
    if callable(create) then ok, frame = pcall(create, "Frame") end
    if ok and type(frame) == "table" and callable(frame.SetScript) and callable(frame.RegisterEvent) then
        N.frame = frame
        frame:SetScript("OnEvent", function(_, event)
            if event == "BAG_UPDATE" or event == "BAG_UPDATE_DELAYED" then
                N.bags = N.bags + 1
                return
            end
            N.quests.dirty = true
            BBB:NeedsChanged()
        end)
        for _, event in ipairs({ "QUEST_LOG_UPDATE", "BAG_UPDATE", "BAG_UPDATE_DELAYED" }) do
            pcall(frame.RegisterEvent, frame, event)
        end
    end
    local C = BBB.Containers
    if type(C) == "table" and callable(C.onLockChange) then
        C.onLockChange(function() N.bags = N.bags + 1 end)
    end
end
