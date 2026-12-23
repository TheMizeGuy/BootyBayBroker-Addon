-- Needs.lua — what this character still needs, so that no list that sells offers it (Retail and
-- WoW Forever): what its held leveling routes take (Leveling.lua, WoW Forever alone), what its
-- own craft queue takes from outside (CraftQueue.lua), what fills the crates it carries
-- (CraftFavor.lua, WoW Forever alone) and what its open quests ask for, read here off the quest
-- log. One answer under one switch for the bag ring, the tooltip's word, the merchant's two lists,
-- Auctioning, Bag space and the Destroy page. Beside it, whatever the switch, those leave in the bags
-- what a Warehouse rule of the player's keeps there. It reads no price and starts no solve.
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

-- Bounds on what the client may claim.
N.MAX_QUESTS, N.MAX_OBJECTIVES, N.MAX_SLOTS = 200, 40, 400
N.PREF = "leveling.keep"
-- Seconds a quest that never read may hold goods back. Its text usually comes within a few, and one
-- the client never fills in must not hold them for good.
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

-- Quest text carries hard spaces and a wide colon where item data may not; both become plain.
function N.spelled(text)
    text = text:gsub("\194\160", " "):gsub("\226\128\175", " "):gsub("\239\188\154", ":")
    return text
end

-- The item an objective's line names, with the count on either side ("0/8 Linen Cloth", "Linen
-- Cloth: 0/8"). "" while the client has not loaded the name, nil for a line with words on both
-- sides of the count.
function N.itemIn(text)
    text = N.spelled(text)
    local before, after = text:match("^(.-)%d+%s*/%s*%d+(.*)$")
    if before == nil then before, after = text, "" end
    before = before:gsub("^%s+", ""):gsub("[%s:%(%-]+$", "")
    after = after:gsub("^[%s:%)%-]+", ""):gsub("%s+$", "")
    if before ~= "" and after ~= "" then return nil end
    return before ~= "" and before or after
end

-- `{ [item name] = units }`: the whole amount, gathered already or not, since the quest takes it
-- when it is handed in. nil where a line is secret or still loading.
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

-- A quest that cannot be read whole keeps its last whole reading, and a log that cannot be counted
-- keeps every quest's. `since` is when a quest that never read, or the log under "log", was first
-- found so.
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
        -- A header has no id; a secret id could be any quest's.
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

-- Item data that arrives later may complete a line that was still loading.
function N.hearItems(on)
    if N.frame == nil or N.hearsItems == on then return end
    N.hearsItems = on
    local method = on and N.frame.RegisterEvent or N.frame.UnregisterEvent
    if callable(method) then pcall(method, N.frame, "GET_ITEM_INFO_RECEIVED") end
end

-- The item's own name, not a stack's, which a random suffix lengthens. nil until the client loads
-- it.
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

-- The queue's needs past the crafts `covered`, or the last whole answer, kept under `key`, where
-- this count raises. `carried` is the bags as one count read them; `others(id)` is how much of them
-- goes elsewhere.
function N.queued(key, covered, carried, others)
    local needs, own = N.ask("CraftQueueNeeds", covered, carried, others)
    if type(needs) == "table" and type(own) == "table" then
        own.needs = needs
        N[key] = own
    end
    return N[key] or N.NOTHING
end

-- What the quests ask for, as text, so that a change of it can be seen.
function N.asks()
    local parts = {}
    for name, entry in pairs(N.quests.byName) do parts[#parts + 1] = name .. "=" .. entry.count end
    sort(parts)
    return concat(parts, "\n")
end

-- Needs by item, `{ routes, queue, name, buyRoutes, buyQueue, buyAlone, alone }`. A queued craft
-- that is also a step of a held route is in both counts, so the larger of the two stands. The `buy`
-- fields leave out materials of parts nothing says the character will make, and parts the route or
-- the queue makes itself; `buyAlone` counts the queue with no route, `alone` the same with those
-- materials. A part held for a quest, a crate or a route's other crafts is not the queue's to use,
-- so its materials are still needed. `stock` (BBB:CraftCarried's) stands in for the bags.
function N.count(routes, crafts, makes, stock)
    local out, covered, crates = {}, {}, N.ask("CrateNeeds") or {}
    for spell, n in pairs(crafts or {}) do covered["s:" .. spell] = n end
    N.asksAt = N.asks()
    local function handed(id)
        local name = N.asksAt ~= "" and N.nameOf(id) or nil
        local quest = name and N.quests.byName[name]
        return (quest and quest.count or 0) + (crates[id] or 0)
    end
    local all = N.queued(stock and "allWith" or "all", {}, stock, handed)
    local past = next(covered) ~= nil and N.queued(stock and "pastWith" or "past", covered, all.carried, function(id)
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
        entry.buyAlone, entry.alone = all.direct[id] or 0, all.needs[id] or 0
    end
    -- A queued craft's station and tools: one of each, however many crafts ask.
    for id in pairs(N.ask("LevelingToolsOf", all.keys, all.carried) or {}) do
        if not all.makes[id] then
            local entry = out[id] or { routes = 0, queue = 0, buyRoutes = 0, buyQueue = 0 }
            out[id] = entry
            if entry.routes + entry.queue < 1 then entry.queue = 1 end
            if entry.buyRoutes + entry.buyQueue < 1 then entry.buyQueue = 1 end
            if (entry.buyAlone or 0) < 1 then entry.buyAlone = 1 end
            entry.alone = max(entry.alone or 0, 1)
        end
    end
    for id, units in pairs(crates) do
        out[id] = out[id] or { routes = 0, queue = 0, buyRoutes = 0, buyQueue = 0 }
        out[id].crates = units
    end
    all.carried, past.carried = nil, nil
    N.covered, N.routeTools = covered, nil
    N.slots = {}
    for _, slot in ipairs(all.slots) do
        for _, id in ipairs(slot.tiers) do
            N.slots[id] = N.slots[id] or {}
            N.slots[id][#N.slots[id] + 1] = slot
        end
    end
    return out
end

-- Whether something needed may be unknown: a source raised with no earlier answer to stand on, or a
-- quest or the log has not read within its first minute.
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
-- after one that could not be read. With the switch off (`N.isOn`) nothing is, until something asks what
-- is still to buy or to fetch (`buying`), which that switch does not speak of: the answers for what is sold
-- stay none.
function N.look(buying)
    N.isOn = N.on()
    N.buys = N.buys or buying == true
    local on = N.isOn or N.buys
    local mode = N.isOn and "on" or on and "buys" or "off"
    local routes, crafts, routesAt, makes, queueAt, recipesAt, rowsAt
    if on then
        routes, crafts, routesAt, makes = N.ask("LevelingRouteNeeds")
        queueAt, recipesAt, rowsAt = N.ask("CraftQueueSerial")
    end
    local now = N.now()
    local again = on and N.unread and now ~= nil and now - (N.askedAt or 0) >= 1
    -- The bags count too: a part they hold needs no materials.
    local stands = not again and N.byId ~= nil and N.mode == mode and N.routesAt == routesAt
        and N.queueAt == queueAt and N.recipesAt == recipesAt and N.rowsAt == rowsAt
        and N.bagsAt == N.bags
    if stands and not (on and N.quests.dirty) and N.unread == (on and N.doubts()) then return end
    N.askedAt = now
    if on and (again or N.quests.dirty) then N.readQuests() end
    if not stands then
        N.byId = on and N.count(routes, crafts, makes) or {}
        N.mode, N.routesAt, N.queueAt = mode, routesAt, queueAt
        N.recipesAt, N.rowsAt, N.bagsAt = recipesAt, rowsAt, N.bags
    end
    if on and stands and N.asksAt ~= N.asks() then N.byId = N.count(routes, crafts, makes) end
    N.byName = on and N.quests.byName or N.NONE
    N.unread = on and N.doubts()
    local parts = { N.unread and "unread" or nil }
    if mode == "buys" then parts[#parts + 1] = "off" end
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

-- The client may never send another event for a quest that has not read, so a timer ends its hold.
function N.wait()
    if N.waiting then return end
    N.waiting = BBB.ClientAfter(N.UNREAD_HOLDS + 1, function()
        N.waiting = false
        N.check()
    end) and true or false
end

-- What each source needs of item `id`: the routes', the queue's and the quests' units, the
-- profession where one route alone needs it, how many quests ask, and the carried crates' units. `byId`
-- another count of N.count's than the one that stands.
function N.of(id, byId)
    local entry, quest = (byId or N.byId)[id], nil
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

-- Names the one source that needs the units, or says "You need" for several. `asking` is how many
-- quests ask, `more` picks the words for units still to buy, `crates` is the crates' units.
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
--- switch is off. `apart` leaves the held leveling routes out.
function BBB:NeedCount(itemId, apart)
    local id = whole(itemId, 1)
    if id == nil then return 0 end
    N.look()
    if not N.isOn then return 0 end
    local routes, queue, quests, name, asking, crates = N.of(id)
    if apart then routes, queue = 0, (N.byId[id] or N.NONE).alone or 0 end
    local count = routes + queue + quests + crates
    if count < 1 then return 0 end
    return count, N.text(count, routes, queue, name, asking, nil, crates)
end

--- Whether an open quest asks for `itemId`, however much of it is carried; with the switch off only `always`.
function BBB:QuestAsksFor(itemId, always)
    local id = whole(itemId, 1)
    if id == nil then return false end
    N.look(always)
    local _, _, _, _, asking = N.of(id)
    return (N.isOn or always == true) and asking > 0
end

--- "route", "queue", "crate" or "quest", "several" where more than one needs it, nil where nothing
--- does.
function BBB:NeedSource(itemId)
    local id = whole(itemId, 1)
    if id == nil then return nil end
    N.look()
    if not N.isOn then return nil end
    local routes, queue, _, _, asking, crates = N.of(id)
    local sources = (routes > 0 and 1 or 0) + (queue > 0 and 1 or 0) + (crates > 0 and 1 or 0) + asking
    if sources == 0 then return nil end
    if sources > 1 then return "several" end
    return routes > 0 and "route" or queue > 0 and "queue" or crates > 0 and "crate" or "quest"
end

-- How many units of each item the player's Warehouse rules keep in the bags from a sale (Warehouse.lua), read once a
-- frame: nil where they cannot be read. They are no need: nothing is to buy for them. A change of them moves
-- `N.serial` as one of what is needed does.
function N.ruled()
    local now = N.now()
    if now == nil or N.rulesAt ~= now then
        local rules, parts = N.NONE, {}
        if callable(BBB.WarehouseKeepsInBags) then rules = N.ask("WarehouseKeepsInBags", true) end
        for id, units in pairs(rules or N.NONE) do parts[#parts + 1] = id .. ":" .. units end
        sort(parts)
        local sig, was = rules and concat(parts, ",") or "unread", N.rulesSig
        N.rules, N.rulesAt, N.rulesSig = rules, now, sig
        if was ~= nil and sig ~= was then
            N.serial = N.serial + 1
            N.soon()
        end
    end
    return N.rules
end

-- What was bought for others of the player's characters and is still to be given to them (UI/HouseFeeds.lua's
-- BBB:HouseBoughtForOthers), read once a frame: none with the player's switch off or where that file is not
-- loaded. A change of it moves `N.serial` as one of the rules does.
function N.theirs()
    local now = N.now()
    if now == nil or N.theirsAt ~= now then
        local held, parts = N.isOn and N.ask("HouseBoughtForOthers") or N.NONE, {}
        for id, versions in pairs(held) do
            for version, names in pairs(versions) do parts[#parts + 1] = id .. ":" .. version .. ":" .. #names end
        end
        sort(parts)
        local sig, was = concat(parts, ","), N.theirsSig
        N.given, N.theirsAt, N.theirsSig = held, now, sig
        if was ~= nil and sig ~= was then
            N.serial = N.serial + 1
            N.soon()
        end
    end
    return N.given
end

-- The version of the item `link` names, 0 for the plain one, nil where it cannot be read.
function N.version(link)
    local _, version = N.ask("ItemVersionOfLink", link)
    return version
end

--- A number that moves with every change of a carried slot or of a stack the player locked.
function BBB:NeedBags() return N.bags end

--- A number that moves whenever what is needed does, or what a Warehouse rule keeps.
function BBB:NeedSerial()
    N.look()
    N.ruled()
    N.theirs()
    return N.serial
end

function N.first(a, b)
    if a.count ~= b.count then return a.count > b.count end
    return a.order < b.order
end

--- The carried stacks that stay, for the need or for the units a Warehouse rule keeps where those
--- are more: `{ kept = { [bag] = { [slot] = itemId } }, surplus = { [itemId] = units past that },
--- need = { [itemId] = count }, unread }`, or nil where nothing is to stay. While `unread` is true,
--- any other stack may be needed too. Stacks the player locked meet the need first, then bound
--- stacks, then the largest; only whole stacks are kept. Also kept is one copy of each piece bought
--- for another of the player's characters (N.theirs). With the player's switch off only the rules
--- count. The table is shared: read only.
function BBB:NeededStacks()
    N.look()
    local rules, on = N.ruled(), N.isOn
    local unread, theirs = rules == nil or on and N.unread, N.theirs()
    if next(rules or N.NONE) == nil and not unread and next(theirs) == nil
        and not (on and (next(N.byId) ~= nil or next(N.byName) ~= nil)) then
        return nil
    end
    local now, last = N.now(), N.walked
    if last ~= nil and now ~= nil and last.at == now and last.serial == N.serial
        and last.bags == N.bags and last.on == on then
        return last.out
    end
    local function stays(id) return max(on and N.total(id) or 0, rules and rules[id] or 0) end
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
            local ok, id, count, bound, _, link = pcall(C.slotItem, bag, slot)
            id = ok and whole(BBB.PlainValue(id), 1) or nil
            if id ~= nil and needs[id] == nil then needs[id] = stays(id) end
            local names = id ~= nil and theirs[id] ~= nil and BBB.PlainValue(bound) ~= true
                and theirs[id][N.version(link) or false] or nil
            count = id ~= nil and (needs[id] > 0 or theirs[id] ~= nil) and whole(BBB.PlainValue(count), 1) or nil
            if count then
                order = order + 1
                local list = found[id] or {}
                found[id] = list
                list[#list + 1] = { bag = bag, slot = slot, count = count, order = order,
                    bound = BBB.PlainValue(bound) == true, names = names,
                    held = callable(C.playerHeld) and C.playerHeld(bag, slot) == true }
            end
        end
    end
    local out = { kept = {}, surplus = {}, need = {}, unread = unread or nil }
    for id in pairs(on and N.byId or N.NONE) do out.need[id] = stays(id) end
    for id, list in pairs(found) do
        local left, total, given = needs[id], 0, {}
        out.need[id] = left
        local function keep(st)
            local row = out.kept[st.bag] or {}
            out.kept[st.bag] = row
            row[st.slot] = id
        end
        for _, st in ipairs(list) do
            total = total + st.count
            if st.names ~= nil and (given[st.names] or 0) < #st.names then
                -- Another character's own: neither for a need here nor for sale.
                given[st.names], total = (given[st.names] or 0) + 1, total - st.count
                if not st.held then keep(st) end
                st.held = true
            elseif st.held then
                left = left - st.count
            end
        end
        sort(list, N.first)
        -- Bound stacks can still be destroyed or sold to a merchant, so they are kept too, and
        -- first.
        for pass = 1, 2 do
            for _, st in ipairs(list) do
                if not st.held and st.bound == (pass == 1) and left > 0 then
                    left = left - st.count
                    keep(st)
                end
            end
        end
        out.surplus[id] = total > needs[id] and total - needs[id] or 0
    end
    N.walked = { at = now, serial = N.serial, bags = N.bags, on = on, out = out }
    return out
end

-- The bags as they stand, plus the banks, the mailbox and the other characters from `places`. nil
-- where the client gives no count.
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
-- queue with it, asked again once a second while one item is hovered; nil while that is not known.
function N.places(id)
    local memo, now = N.stored, N.now()
    if memo == nil or memo.id ~= id or now == nil or now < memo.at or now - memo.at >= 1 then
        local wanted = { [id] = true }
        for _, slot in ipairs(N.slots[id] or {}) do
            for _, other in ipairs(slot.tiers) do wanted[other] = true end
        end
        local places, unread = N.ask("CraftStoredCounts", wanted)
        -- What the other characters hold is not known yet: asked again at the next call.
        if unread then return nil end
        memo = { id = id, at = now or 0, places = places or {} }
        N.stored = memo
    end
    return memo.places
end

-- What of item `id` has to be bought before what is held comes off it: the routes', the queue's, the
-- quests' and the carried crates' units; `apart`, with no route counted.
function N.toBuy(id, apart)
    local entry, _, _, quests = N.byId[id], N.of(id)
    entry = entry or N.NONE
    if apart then return 0, entry.buyAlone or 0, quests, entry.crates or 0 end
    return entry.buyRoutes or 0, entry.buyQueue or 0, quests, entry.crates or 0
end

-- Units of item `id` the queue's slots need no more, since another quality held (`heldOf(item)`) fills
-- them: of each, what is held past everything else that takes it, of all `takes(item)` says do.
function N.filled(id, takes, heldOf)
    local units = 0
    for _, slot in ipairs(N.slots[id] or {}) do
        local left = slot.times
        for _, other in ipairs(slot.tiers) do
            if other ~= id and left > 0 then
                local taken = max(0, takes(other) - slot.times * slot.per[other])
                local spare = max(0, (heldOf(other) or 0) - taken)
                local fills = min(left, floor(spare / slot.per[other]))
                left, units = left - fills, units + fills * slot.per[id]
            end
        end
    end
    return units
end

-- What the account holds of item `id`, any quality that fills a slot of the queue with it counted; nil
-- where the client gives no count. `apart` as N.toBuy's.
function N.heldToFill(id, apart)
    local places = N.places(id)
    local held = places and N.held(id, places)
    return held and held + N.filled(id, function(other)
        local routes, queue, quests, crates = N.toBuy(other, apart)
        return routes + queue + quests + crates
    end, function(other) return N.held(other, places) end)
end

--- How many units of `itemId` are still to buy, and the words for it over a merchant's goods ("Craft
--- queue needs 40 more"): `count, text`; 0 and no words where none is, or what is held cannot be
--- read. Less than BBB:NeedCount's need by what the account holds, any quality that fills a slot of
--- the queue counted, and by the materials of parts it holds or may yet get another way. `apart` leaves
--- the held leveling routes out, for a surface that counts their goods off their own shopping lists. The
--- player's switch, which speaks of what is sold, does not touch it.
function BBB:NeedToBuy(itemId, apart)
    local id = whole(itemId, 1)
    if id == nil then return 0 end
    N.look(true)
    local routes, queue, quests, crates = N.toBuy(id, apart)
    local count = routes + queue + quests + crates
    if count < 1 then return 0 end
    local held = N.heldToFill(id, apart)
    if held == nil or held >= count then return 0 end
    local _, _, _, name, asking = N.of(id)
    return count - held, N.text(count - held, routes, queue, name, asking, true, crates)
end

--- The same for goods a merchant sells: at least what the craft queue is short of by its plan, as the Materials
--- tab says it (BBB:CraftQueueShort), the larger of the two and never their sum.
function BBB:NeedAtMerchant(itemId, apart)
    local count, text = self:NeedToBuy(itemId, apart)
    local short = N.ask("CraftQueueShort", itemId) or 0
    if short <= count then return count, text end
    return short, N.text(short, 0, short, nil, 0, true)
end

-- The least id of the qualities any of which fills a slot of the queue with item `id`; nil for a good of one.
function N.kin(id)
    local least = nil
    for _, slot in ipairs(N.slots[id] or {}) do
        for _, other in ipairs(slot.tiers) do least = min(least or other, other) end
    end
    return least
end

--- What is needed where the character has the units `held[itemId]` says at hand, wherever they lie: a part
--- among them is as good as made and takes no materials, while BBB:NeedCount counts the bags' parts alone.
--- `{ [itemId] = { need, crafts, short, kin } }`: `need` all that needs the item, `crafts` what of it the
--- held routes and the craft queue take, `short` how many of those `held` does not cover once the quests and
--- the crates have theirs, any quality that fills a slot of the queue counted, `kin` one number for all the
--- qualities that fill the same slot, nil for a good of one. Second, true where what the routes or the queue
--- take could not be counted. A quest or a crate that cannot be read is not in the count, which leaves `short`
--- the smaller. The player's switch, which speaks of what is sold, does not touch it.
function BBB:NeedsWith(held)
    N.look(true)
    local out = {}
    local routes, crafts, _, makes = N.ask("LevelingRouteNeeds", held)
    local uncounted = N.failed.LevelingRouteNeeds == true
    -- No earlier count stands in for one that raises: it was made with another stock. What the count leaves of
    -- itself is this stock's, so the bags' own is put back; the queue's quality slots rest on no stock.
    local slots, covered, tools = N.slots, N.covered, N.routeTools
    N.allWith, N.pastWith = nil, nil
    local byId, ids = N.count(routes, crafts, makes, { byId = held }), {}
    uncounted = uncounted or N.allWith == nil or (next(crafts or N.NONE) ~= nil and N.pastWith == nil)
    N.slots, N.covered, N.routeTools = slots, covered, tools
    for id in pairs(byId) do ids[id] = true end
    for id in pairs(next(N.byName) ~= nil and held or {}) do ids[id] = true end
    local function takes(id)
        local r, q, s, _, _, c = N.of(id, byId)
        return r + q + s + c, r + q
    end
    local function heldOf(id) return held[id] or 0 end
    for id in pairs(ids) do
        local need, own = takes(id)
        if need > 0 then
            local met = max(0, heldOf(id) - (need - own)) + (own > 0 and N.filled(id, takes, heldOf) or 0)
            out[id] = { need = need, crafts = own, short = max(0, own - met), kin = N.kin(id) }
        end
    end
    return out, uncounted
end

--- The most of `itemId` that may be needed, how many are held for it, and the profession's name where one
--- route alone needs it: `need, held, name`. BBB:NeedToBuy's need with what a Shop missing press lists
--- besides, the materials of the parts that are made and the tools a route lacks. With the routes in it, what
--- the other characters hold is left out, as a route's page leaves it; `apart` as there, with theirs, as the
--- Materials tab counts. 0 alone where nothing needs it, and nil second where what is held cannot be read.
function BBB:NeedAndHeld(itemId, apart)
    local id = whole(itemId, 1)
    if id == nil then return 0 end
    N.look(true)
    local routes, queue, quests, name, _, crates = N.of(id)
    if apart then routes, queue = 0, (N.byId[id] or N.NONE).alone or 0 end
    local need = routes + queue + quests + crates
    if need < 1 and not apart then
        N.routeTools = N.routeTools or N.ask("LevelingToolsOf", N.covered or N.NONE) or N.NONE
        need = N.routeTools[id] and 1 or 0
    end
    if need < 1 then return 0 end
    local held = N.heldToFill(id, apart)
    if held ~= nil and not apart then
        held = held - (tonumber((N.places(id)[id] or N.NONE).alts) or 0)
    end
    return need, held, name
end

-- ── The names the selling surfaces ask by ───────────────────────────────────

--- How many units of `itemId` no list that sells may take: `BBB:NeedCount`'s, or what a Warehouse rule keeps in
--- the bags where that is more (math.huge for all); and the profession's name where one leveling route alone
--- needs the item: `count, name`.
function BBB:LevelingKeepCount(itemId)
    local id = whole(itemId, 1)
    if id == nil then return 0 end
    N.look()
    local ruled = (N.ruled() or N.NONE)[id] or 0
    local routes, queue, quests, name, _, crates = N.of(id)
    local count = N.isOn and routes + queue + quests + crates or 0
    local theirs = 0
    for _, names in pairs(N.theirs()[id] or N.NONE) do theirs = theirs + #names end
    if max(count, ruled) + theirs < 1 then return 0 end
    return max(count, ruled) + theirs, count > 0 and count >= ruled and count == routes and name or nil
end

--- Why units of `itemId` stay, in words that stand alone: `BBB:NeedCount`'s, or the Warehouse rule's own where that
--- keeps more; nil where nothing holds any. A piece bought for another of the player's characters says whose it is,
--- by the version `link` names or, without one, any.
function BBB:LevelingKeepText(itemId, link)
    local need, text = self:NeedCount(itemId)
    local theirs = N.theirs()[tonumber(itemId)] or N.NONE
    local names = link ~= nil and theirs[N.version(link) or false] or link == nil and need < 1 and select(2, next(theirs))
    if names then
        return BBB.FormatLabel("MAIL_LOCAL_NEEDS", "%s needs %s", BBB.SafeEcho(names[1], 128), BBB.GroupDigits("1"))
    end
    if ((N.ruled() or N.NONE)[tonumber(itemId)] or 0) <= need then return text end
    local rule = N.ask("WarehousePolicyText", (N.ask("WarehouseRuleFor", itemId)))
    local raise = type(BBB.UI) == "table" and BBB.UI.OpenOnCapital
    return callable(raise) and raise(rule) or rule or text
end

--- Every item of which some is to stay, `{ [itemId] = count }`, a table of the caller's own; one a quest alone
--- asks for only while it is carried, since the quest log names it and gives no id, and so one a Warehouse
--- rule alone keeps.
function BBB:LevelingKeeps()
    local walk, out = self:NeededStacks(), {}
    for id, count in pairs(walk and walk.need or {}) do out[id] = count end
    return out
end

function BBB:LevelingKeepSerial() return self:NeedSerial() end

function BBB:LevelingKeptStacks() return self:NeededStacks() end

-- ── Telling the lists ───────────────────────────────────────────────────────

-- Runs on the next frame, never from inside a surface's own read.
function N.soon()
    if N.due then return end
    N.due = BBB.ClientAfter(0, N.check) and true or false
end

function N.check()
    pcall(N.look)
    pcall(N.ruled)
    pcall(N.theirs)
    N.due = false
    if N.toldAt == N.serial then return end
    N.toldAt = N.serial
    N.ask("RequestBagMarks")
    N.ask("AHPostMarkDirty")
    N.ask("AuctioningRefresh")
    for i = 1, #N.watchers do pcall(N.watchers[i]) end
end

--- For a source with no listener of this file's own (a write to the craft queue or to a Warehouse rule, the
--- switch): the lists on screen follow on the next frame. Before anything asked, nothing rests on it.
function BBB:NeedsChanged()
    N.rulesAt, N.theirsAt = nil, nil
    if N.byId ~= nil then N.soon() end
end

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
