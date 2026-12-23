-- UI/WatchFinder.lua — Watch's item finder (WoW Forever): the box on the Watch tab that
-- finds an item to add by a link, its number or any part of its name, and the list of what
-- it found. Names come only from what the addon already holds: the player's own lines,
-- the bags, the saved name index, the ids it holds a price for (enumerated for their names
-- alone) and the items the shipped gear table gives a variant. A green ("of the Bear") is
-- found by its base name and by its variant's name, one row a variant. It asks the auction
-- house nothing, reads no figure (what stands beside the versions of one item is handed over by
-- Shopping, `figure` below), and a row's hover is the item's own tooltip with none
-- of the addon's price rows on it. Names are read in
-- bounded turns on a frame of its own, only while the box is in use, held for the
-- auction-house visit and never stored.
--
-- The Warehouse's rule box (Warehouse.lua) and Shopping's header box (UI/ShoppingFrames.lua) are
-- finders over the same index, built through the options UI.WatchFinder documents. Shopping's reads an
-- amount beside the name ("40 linen") and a whole list pasted or typed into it (ListText.lua): each
-- entry found by its whole name, once every name that could be it is read.

local _, BBB = ...

BBB.UI = BBB.UI or {}
local UI = BBB.UI

-- A function, called when a text is drawn: this file loads before the locales.
local label = BBB.LocaleLabel

BBB.WATCH_FINDER_READS_PER_TURN = BBB.WATCH_FINDER_READS_PER_TURN or 400
BBB.WATCH_FINDER_REQUESTS_PER_TURN = BBB.WATCH_FINDER_REQUESTS_PER_TURN or 40
BBB.WATCH_FINDER_IN_FLIGHT = BBB.WATCH_FINDER_IN_FLIGHT or 200
BBB.WATCH_FINDER_TIMEOUT_SECONDS = BBB.WATCH_FINDER_TIMEOUT_SECONDS or 10
BBB.WATCH_FINDER_RESORT_SECONDS = BBB.WATCH_FINDER_RESORT_SECONDS or 1
-- Rows in view; the list holds up to `WATCH_FINDER_MATCHES` and scrolls.
BBB.WATCH_FINDER_RESULTS = BBB.WATCH_FINDER_RESULTS or 8
BBB.WATCH_FINDER_MATCHES = BBB.WATCH_FINDER_MATCHES or 200
BBB.WATCH_FINDER_MIN_LETTERS = BBB.WATCH_FINDER_MIN_LETTERS or 2
BBB.WATCH_FINDER_NAME_RETRY_SECONDS = BBB.WATCH_FINDER_NAME_RETRY_SECONDS or 1
BBB.WATCH_FINDER_NAME_TRIES = BBB.WATCH_FINDER_NAME_TRIES or 3

local floor = math.floor
local find, byte, match = string.find, string.byte, string.match

local F = {}   -- one finder: its box, its query and its results
local X = {}   -- the visit's name index and the job that fills it
-- The best rows of a query by `F.before`, in a heap whose root is the worst one kept. Slot `limit +
-- 1` holds the row being weighed, and `count` is every match.
local C = { id = {}, suf = {}, tier = {}, heap = {}, group = {}, order = {}, n = 0, count = 0,
    limit = 0 }

-- Read when used, so AppData.lua or a test can change a bound.
local function bound(value, shipped)
    if type(BBB.StoredBound) ~= "function" then return shipped end
    return BBB.StoredBound(value, shipped)
end

local function call(object, method, ...)
    if type(object) ~= "table" or type(object[method]) ~= "function" then return false end
    return pcall(object[method], object, ...)
end

-- A reader of ItemSuffixes.lua; nil away from WoW Forever.
local function suffixes(name, ...)
    local fn = BBB[name]
    if type(fn) ~= "function" then return nil end
    local ok, a, b, c = pcall(fn, BBB, ...)
    if not ok then return nil end
    return a, b, c
end

-- ── Client reads ──
-- Only `X.ask` makes the client load an item.

local function itemApi(name)
    local ns = _G.C_Item
    if type(ns) == "table" and type(ns[name]) == "function" then return ns[name] end
    return nil
end

function X.now()
    local clock = _G.GetTime
    if type(clock) ~= "function" then return 0 end
    local ok, now = pcall(clock)
    if not ok or type(now) ~= "number" then return 0 end
    return now
end

-- Checks the cache first where the client can, because asking for the name of an uncached item
-- makes the client load it, with no limit on how many.
function X.cachedName(id)
    local isCached, byId = itemApi("IsItemDataCachedByID"), itemApi("GetItemNameByID")
    local name
    if isCached ~= nil and byId ~= nil then
        local ok, cached = pcall(isCached, id)
        if not (ok and cached) then return nil end
        local okName, got = pcall(byId, id)
        name = okName and got or nil
    else
        local info = itemApi("GetItemInfo") or _G.GetItemInfo
        if type(info) ~= "function" then return nil end
        local ok, got = pcall(info, id)
        name = ok and got or nil
    end
    if type(name) ~= "string" or name == "" then return nil end
    return name
end

function X.quality(id)
    local read = itemApi("GetItemQualityByID")
    if read == nil then return nil end
    local ok, quality = pcall(read, id)
    if not ok then return nil end
    return tonumber(quality)
end

-- "versions" (gear with several variants), "plain" (gear with one), "pet" (never watched) or
-- "item".
function X.kindOf(id)
    local kind = X.kind[id]
    if kind ~= nil then return kind end
    kind = suffixes("ItemVersionKind", id)
    if kind ~= "versions" and kind ~= "plain" and kind ~= "pet" then kind = "item" end
    X.kind[id] = kind
    return kind
end

-- Whether an item is something crafts take (trade goods, reagents, gems), by the class the client
-- answers with no load: rows ordered by it do not move while names load.
local GOODS = { [3] = true, [5] = true, [7] = true }
function X.goods(id)
    local held = X.shelf[id]
    if held == nil then
        local read = itemApi("GetItemInfoInstant") or _G.GetItemInfoInstant
        held = false
        if type(read) == "function" then
            local ok, _, _, _, _, _, class = pcall(read, id)
            class = ok and BBB.PlainValue(class) or nil
            held = class ~= nil and GOODS[class] == true
        end
        X.shelf[id] = held
    end
    return held
end

-- ── The index ───────────────────────────────────────────────────────────────

function X.reset()
    X.name, X.fold, X.order, X.known = {}, {}, {}, {}
    X.reads, X.waits, X.queued = { head = 1, tail = 0 }, { head = 1, tail = 0 }, {}
    X.asked, X.tries, X.failed, X.kind, X.refused = {}, {}, {}, {}, {}
    X.inFlight, X.gen, X.seeds, X.pricedSeeded = 0, 0, 0, false
    X.ids, X.scratch = {}, {}
    -- The gear table's items are learned when cached, and loaded only once a query names a variant,
    -- so an ordinary search costs no loads.
    X.suffixSeeded, X.tableOnly, X.tableSkipped, X.tableAsk = false, {}, {}, false
    -- `sfold`: a variant's name in folded form. `suffixList`: every variant once.
    X.sfold, X.suffixList = {}, nil
    -- A variant's full name: the game's in `vname` once it answers, else a composed one in `vcomp`.
    -- `vtail` and `vctail` are the ends that are never cut.
    X.vname, X.vtail, X.vcomp, X.vctail = {}, {}, {}, {}
    X.vtries, X.vreadAt, X.vwait = {}, {}, {}
    X.variantWords = {}
    -- Whole names to their item (a list where several share one), the items with a number in the
    -- name, the ids a price is held for, and each item's shelf (X.goods).
    X.byFold, X.numbered, X.held, X.shelf, X.bookSeeded = {}, {}, {}, {}, false
end
X.reset()
X.finders = setmetatable({}, { __mode = "k" })

-- The game writes a curly apostrophe where players type a straight one.
local CURLY_APOSTROPHE = "\226\128\153"

function X.foldText(text)
    if type(BBB.WatchPhraseFold) == "function" then
        local ok, folded = pcall(BBB.WatchPhraseFold, BBB, text)
        if ok and type(folded) == "string" then return folded end
    end
    local folded
    if type(UI.SearchFold) == "function" then folded = UI.SearchFold(text) else folded = string.lower(text) end
    if find(folded, CURLY_APOSTROPHE, 1, true) then
        folded = folded:gsub(CURLY_APOSTROPHE, "'")
    end
    return folded
end

-- Whether the variant's name comes before the base name in this language, and what joins the two.
function X.suffixOrder()
    local first, join = suffixes("ItemSuffixOrder")
    if type(join) ~= "string" then return false, " " end
    return first == true, join
end

function X.suffixFold(s)
    local folded = X.sfold[s]
    if folded ~= nil then return folded end
    local name = suffixes("ItemSuffixName", s)
    folded = type(name) == "string" and X.foldText(name) or false
    X.sfold[s] = folded
    return folded
end

function X.allSuffixes()
    if X.suffixList ~= nil then return X.suffixList end
    local seen, out = {}, {}
    local ids, list = {}, X.scratch
    for i = 1, tonumber((suffixes("ItemSuffixItemIds", ids))) or 0 do
        for j = 1, tonumber((suffixes("ItemSuffixList", ids[i], list))) or 0 do
            local s = list[j]
            if not seen[s] then
                seen[s] = true
                out[#out + 1] = s
            end
        end
    end
    table.sort(out)
    X.suffixList = out
    return out
end

function X.learn(id, name)
    if X.name[id] ~= nil then return false end
    local fold = X.foldText(name)
    X.name[id], X.fold[id] = name, fold
    local same = X.byFold[fold]
    if type(same) == "table" then
        same[#same + 1] = id
    else
        X.byFold[fold] = same ~= nil and { same, id } or id
    end
    if find(fold, "%d") then X.numbered[#X.numbered + 1] = id end
    X.known[id] = nil
    X.order[#X.order + 1] = id
    X.gen = X.gen + 1
    return true
end

function X.validId(id)
    id = tonumber(id)
    if id == nil or id < 1 or id >= 2 ^ 31 or id ~= floor(id) then return nil end
    return id
end

-- Two queues, so a cached name never waits behind an uncached one that has no room to be asked.
function X.push(queue, id)
    X.queued[id] = true
    queue.tail = queue.tail + 1
    queue[queue.tail] = id
end

function X.pop(queue)
    local id = queue[queue.head]
    queue[queue.head] = nil
    queue.head = queue.head + 1
    if queue.head > queue.tail then queue.head, queue.tail = 1, 0 end
    X.queued[id] = nil
    return id
end

function X.size(queue)
    return queue.tail - queue.head + 1
end

-- Queues an id, with its name if the source knows it. An id that failed is queued again only with a
-- name. `fromTable` marks an id that only the gear table names.
function X.enqueue(id, name, fromTable)
    id = X.validId(id)
    if id == nil or X.name[id] ~= nil then return end
    if fromTable then
        if X.queued[id] or X.asked[id] ~= nil or X.failed[id] then return end
        X.tableOnly[id] = true
    else
        X.tableOnly[id], X.tableSkipped[id] = nil, nil
    end
    if type(name) == "string" and name ~= "" and X.known[id] == nil then X.known[id] = name end
    if X.queued[id] or X.asked[id] ~= nil then return end
    if X.failed[id] and X.known[id] == nil then return end
    X.push(X.reads, id)
end

function X.loading()
    return X.size(X.reads) > 0 or X.size(X.waits) > 0 or X.inFlight > 0
end

-- Names left to read, or variant rows on screen waiting for the game's name.
function X.working()
    return X.loading() or next(X.vwait) ~= nil
end

function X.seedList(list)
    if type(list) ~= "table" or type(list.lines) ~= "table" then return end
    for _, line in ipairs(list.lines) do
        if type(line) == "table" then X.enqueue(line.itemId) end
    end
end

-- Returns the count alone: `PricedItemIds` also says which price sources are open, which a list of
-- names has no use for.
function X.priced(ids)
    local n = BBB:PricedItemIds(ids)
    return n
end

-- Every source but the recipe book, the held prices and the gear table on every activation, those
-- once a visit: the held prices again once a scan or a delivery lands (X.pricesMoved), and not as read
-- while none is held. A source that is absent or raises adds nothing. The held prices are a source only
-- for a finder whose `heldPrices` is not false (F.heldPrices), the recipes' materials and products for
-- one built with `recipes`.
function X.seed(finder)
    X.seeds = X.seeds + 1
    if type(BBB.ShoppingLocalWatchList) == "function" then
        local ok, list = pcall(BBB.ShoppingLocalWatchList, BBB)
        if ok then X.seedList(list) end
    end
    if type(BBB.ShoppingLocalLists) == "function" then
        local ok, lists = pcall(BBB.ShoppingLocalLists, BBB)
        if ok and type(lists) == "table" then
            for _, list in ipairs(lists) do X.seedList(list) end
        end
    end
    if type(BBB.CraftCarried) == "function" then
        local ok, carried = pcall(BBB.CraftCarried, BBB)
        if ok and type(carried) == "table" and type(carried.byId) == "table" then
            for id in pairs(carried.byId) do X.enqueue(id) end
        end
    end
    if type(BBB.SavedItemNameIds) == "function" and type(BBB.SavedItemName) == "function" then
        local ok, n = pcall(BBB.SavedItemNameIds, BBB, X.ids)
        for i = 1, (ok and tonumber(n)) or 0 do
            local id = X.ids[i]
            if X.name[id] == nil then
                local okName, name = pcall(BBB.SavedItemName, BBB, id)
                X.enqueue(id, okName and name or nil)
            end
        end
    end
    if not X.bookSeeded and finder ~= nil and finder._opts.recipes == true
        and type(BBB.LevelingBookItems) == "function" then
        local ok, n = pcall(BBB.LevelingBookItems, BBB, X.ids)
        n = ok and tonumber(n) or 0
        X.bookSeeded = n > 0
        for i = 1, n do X.enqueue(X.ids[i]) end
    end
    if not X.pricedSeeded and F.heldPrices(finder) then
        X.hearPrices()
        local ok, n = pcall(X.priced, X.ids)
        n = ok and tonumber(n) or 0
        X.pricedSeeded = n > 0
        for i = 1, n do
            X.held[X.ids[i]] = true
            X.enqueue(X.ids[i])
        end
    end
    if not X.suffixSeeded then
        X.suffixSeeded = true
        for i = 1, tonumber((suffixes("ItemSuffixItemIds", X.ids))) or 0 do
            X.enqueue(X.ids[i], nil, true)
        end
    end
    for i = #X.ids, 1, -1 do X.ids[i] = nil end
end

-- A scan or a delivery landed: what it prices is a source again, at once for a box in use.
function X.pricesMoved()
    X.pricedSeeded = false
    for finder in pairs(X.finders) do
        if finder._active and F.inUse(finder) then
            X.seed(finder)
            X.drive()
            return
        end
    end
end

function X.hearPrices()
    if X.hears then return end
    X.hears = true
    for _, name in ipairs({ "RegisterPriceSourcesListener", "RegisterScanSnapshotListener" }) do
        if type(BBB[name]) == "function" then pcall(BBB[name], BBB, X.pricesMoved) end
    end
end

-- A query named a variant, so load the table's uncached items now, once per visit.
function X.askTable()
    if X.tableAsk then return end
    X.tableAsk = true
    for id in pairs(X.tableSkipped) do
        X.tableSkipped[id] = nil
        if X.name[id] == nil and not X.queued[id] and X.asked[id] == nil and not X.failed[id] then
            X.push(X.reads, id)
        end
    end
    X.drive()
end

-- ── The job ─────────────────────────────────────────────────────────────────

local ITEM_EVENTS = { "ITEM_DATA_LOAD_RESULT", "GET_ITEM_INFO_RECEIVED" }

function X.ensureFrame()
    if X.frame ~= nil then return X.frame end
    local create = _G.CreateFrame
    if type(create) ~= "function" then return nil end
    local ok, frame = pcall(create, "Frame")
    if not ok or type(frame) ~= "table" then return nil end
    X.frame = frame
    call(frame, "SetScript", "OnEvent", X.onEvent)
    call(frame, "RegisterEvent", "AUCTION_HOUSE_CLOSED")
    return frame
end

-- Listens to item events only while a load is out.
function X.listen(on)
    on = on == true
    if X.listening == on or X.frame == nil then return end
    X.listening = on
    for _, event in ipairs(ITEM_EVENTS) do
        call(X.frame, on and "RegisterEvent" or "UnregisterEvent", event)
    end
end

function X.anyInUse()
    for finder in pairs(X.finders) do
        if F.inUse(finder) then return true end
    end
    return false
end

-- `OnUpdate` runs only while a box is in use and there is work.
function X.drive()
    local work = X.frame ~= nil and X.working() and X.anyInUse()
    if work == (X.driving == true) then return end
    X.driving = work
    call(X.frame, "SetScript", "OnUpdate", work and X.turn or nil)
end

-- Loads an item once; its answer or `X.expire` settles it.
function X.ask(id, now)
    if X.asked[id] ~= nil then return false end
    local loader = itemApi("RequestLoadItemDataByID")
    if loader == nil then
        X.failed[id] = true
        return false
    end
    X.asked[id] = now
    X.tries[id] = (X.tries[id] or 0) + 1
    X.inFlight = X.inFlight + 1
    X.listen(true)
    pcall(loader, id)
    return true
end

function X.settleAsk(id)
    if X.asked[id] == nil then return false end
    X.asked[id] = nil
    X.inFlight = X.inFlight - 1
    if X.inFlight <= 0 then
        X.inFlight = 0
        X.listen(false)
    end
    return true
end

-- A load with no answer is tried once more, then counts as failed for the visit.
function X.expire(now)
    local timeout = bound(BBB.WATCH_FINDER_TIMEOUT_SECONDS, 10)
    for id, at in pairs(X.asked) do
        if now - at >= timeout then
            X.settleAsk(id)
            if (X.tries[id] or 0) >= 2 then X.failed[id] = true else X.push(X.waits, id) end
        end
    end
end

-- Puts every open load back in the queue for the next time a box is used.
function X.dropAsks()
    for id in pairs(X.asked) do
        X.asked[id] = nil
        X.tries[id] = math.max(0, (X.tries[id] or 1) - 1)
        X.push(X.waits, id)
    end
    X.inFlight = 0
    X.listen(false)
end

-- Learns a name from a source or the cache, else loads the item if there is room, else leaves it
-- waiting. Returns whether it asked for a load.
function X.read(id, now, canAsk)
    if X.name[id] ~= nil then return false end
    local failed = X.failed[id]
    local name = X.known[id] or (not failed and X.cachedName(id)) or nil
    if name ~= nil then
        X.learn(id, name)
        return false
    end
    if failed then return false end
    if X.tableOnly[id] and not X.tableAsk then
        X.tableSkipped[id] = true
        return false
    end
    if canAsk then return X.ask(id, now) end
    X.push(X.waits, id)
    return false
end

function X.turn()
    local now = X.now()
    X.expire(now)
    local reads, asks = 0, 0
    local readCap = bound(BBB.WATCH_FINDER_READS_PER_TURN, 400)
    local askCap = bound(BBB.WATCH_FINDER_REQUESTS_PER_TURN, 40)
    local flightCap = bound(BBB.WATCH_FINDER_IN_FLIGHT, 200)
    while X.size(X.waits) > 0 and asks < askCap and X.inFlight < flightCap do
        if X.read(X.pop(X.waits), now, true) then asks = asks + 1 end
    end
    while reads < readCap and X.size(X.reads) > 0 do
        local canAsk = asks < askCap and X.inFlight < flightCap
        if X.read(X.pop(X.reads), now, canAsk) then asks = asks + 1 end
        reads = reads + 1
    end
    X.retryNames(now)
    X.settle(now)
    X.drive()
end

function X.onEvent(_, event, first, loaded)
    if event == "AUCTION_HOUSE_CLOSED" then return X.houseClosed() end
    local id = tonumber(first)
    if id == nil then return end
    if X.settleAsk(id) then
        local name = loaded ~= false and X.cachedName(id) or nil
        if name ~= nil then X.learn(id, name) else X.failed[id] = true end
    end
    for finder in pairs(X.finders) do
        if finder._idQuery == id then F.rerun(finder) end
    end
    X.settle(X.now())
    X.drive()
end

-- While names arrive, runs a standing query again at most once per `WATCH_FINDER_RESORT_SECONDS`,
-- and once more at the end.
function X.settle(now)
    local resort = bound(BBB.WATCH_FINDER_RESORT_SECONDS, 1)
    local loading = X.loading()
    for finder in pairs(X.finders) do
        local state = finder._state
        if finder._list ~= nil then
            if F.visible(finder) and (not loading or now - finder._list.triedAt >= resort) then
                F.tryList(finder)
            end
        elseif state == "id_loading" and X.failed[finder._idQuery] then
            F.rerun(finder)
        elseif state ~= "idle" and finder._idQuery == nil
            and (finder._gen ~= X.gen or (state == "loading" and not loading)) then
            if not loading or now - (finder._ranAt or 0) >= resort then F.rerun(finder) end
        end
        F.notify(finder)
    end
end

-- The house closed: the visit's names and the rows it held go, and the next visit seeds
-- again. `keepTyped`: a query typed into a finder of the house's own (one not built
-- `releaseHidden`, Watch's on a dock tab out of sight) stays, and runs again when it shows.
-- `keepLists`: so does a list still waiting for its names, in any box.
function X.release(keepTyped, keepLists)
    X.listen(false)
    if X.driving then
        X.driving = false
        call(X.frame, "SetScript", "OnUpdate", nil)
    end
    X.reset()
    for finder in pairs(X.finders) do
        if (keepTyped and finder._opts.releaseHidden ~= true or keepLists and finder._list ~= nil)
            and finder:Typed() then
            finder._idQuery, finder._gen = nil, nil
            F.show(finder, "loading", 0)
        else
            finder:Clear()
        end
    end
    C.id, C.suf, C.tier, C.heap, C.group, C.order = {}, {}, {}, {}, {}, {}
    C.n, C.count, C.by, C.byQuery = 0, 0, nil, nil
end

-- `releaseHidden` marks a box that belongs to a surface outside the auction house.
function X.keptOpen(finder)
    return finder._opts.releaseHidden == true and F.visible(finder)
end

-- Clears every finder except one still on screen elsewhere, which keeps the names until it is
-- hidden.
function X.houseClosed()
    local kept = false
    for finder in pairs(X.finders) do
        if X.keptOpen(finder) then kept = true end
    end
    if not kept then return X.release() end
    for finder in pairs(X.finders) do
        if not X.keptOpen(finder) then finder:Clear() end
    end
end

-- With no finder left on screen the names go now, since such a box may never see an auction house
-- close. Text typed at the auction house stays unless it is known to be closed.
function X.releaseUnseen()
    if X.seeds == 0 and #X.order == 0 and not X.working() then return end
    for finder in pairs(X.finders) do
        if F.visible(finder) then return end
    end
    local open = nil
    if type(BBB.IsAuctionHouseOpen) == "function" then
        local ok, answer = pcall(BBB.IsAuctionHouseOpen, BBB)
        if ok then open = answer end
    end
    X.release(open ~= false, true)
end

-- ── A variant row's name ──
-- Read from the game only for rows on screen.

-- No answer, or only the base name, means not yet: the row waits and is read again.
function X.readVersion(id, s, key)
    local name, fromGame, tail = suffixes("ItemVersionName", id, s)
    if fromGame ~= true or type(name) ~= "string" or name == "" then return false end
    X.vname[key], X.vtail[key], X.vwait[key] = name, tail, nil
    return true
end

-- The name to draw and the end of it that is never cut: the game's, else a composed one while the
-- game is asked.
function X.versionName(id, s, key)
    local name = X.vname[key]
    if name ~= nil then return name, X.vtail[key] end
    if X.vtries[key] == nil then
        X.vtries[key], X.vreadAt[key] = 1, X.now()
        if X.readVersion(id, s, key) then return X.vname[key], X.vtail[key] end
        X.vwait[key] = true
        X.drive()
    end
    name = X.vcomp[key]
    if name == nil then
        local base = X.name[id]
        name = suffixes("ItemVersionCompose", base, s) or base or false
        if type(name) == "string" and type(base) == "string" and #name > #base + 1
            and find(name, base, 1, true) == 1 and byte(name, #base + 1) == 32 then
            X.vctail[key] = name:sub(#base + 1)
        end
        X.vcomp[key] = name
    end
    if name == false then return nil, nil end
    return name, X.vctail[key]
end

-- Reads waiting names again for rows on screen, up to `WATCH_FINDER_NAME_TRIES` times each.
function X.retryNames(now)
    if next(X.vwait) == nil then return end
    local retry = bound(BBB.WATCH_FINDER_NAME_RETRY_SECONDS, 1)
    local tries = bound(BBB.WATCH_FINDER_NAME_TRIES, 3)
    for finder in pairs(X.finders) do
        local ok, first, last = call(finder.list, "VisibleRange")
        if ok and type(first) == "number" and type(last) == "number" then
            local rows, answered = finder._rows, false
            for i = first, math.min(last, finder._n or 0) do
                local key = rows.id[i]
                if X.vwait[key] and now - (X.vreadAt[key] or 0) >= retry then
                    X.vreadAt[key] = now
                    X.vtries[key] = (X.vtries[key] or 1) + 1
                    if X.readVersion(rows.item[i], rows.suffix[i], key) then
                        answered = true
                    elseif X.vtries[key] >= tries then
                        X.vwait[key] = nil
                    end
                end
            end
            if answered then call(finder.list, "Refresh") end
        end
    end
    -- Rows out of sight stop waiting; scrolling back reads them again.
    for key in pairs(X.vwait) do
        if not F.onScreen(key) then X.vwait[key], X.vtries[key] = nil, nil end
    end
end

-- ── Matching ────────────────────────────────────────────────────────────────

local function trim(text)
    return match(text, "^%s*(.-)%s*$") or ""
end

-- A word starts after a space, a hyphen, an apostrophe or a parenthesis.
local function boundary(b) return b == 32 or b == 45 or b == 39 or b == 40 end

-- 1: the name is the query. 2: it begins with it. 3: a word in it does. 4: found elsewhere.
function F.tier(fold, q)
    if fold == q then return 1 end
    local at = find(fold, q, 1, true)
    if at == 1 then return 2 end
    while at do
        if boundary(byte(fold, at - 1)) then return 3 end
        at = find(fold, q, at + 1, true)
    end
    return 4
end

-- Makes no string, as it runs for every name.
local function endsWith(text, tail)
    local n = #tail
    return n <= #text and find(text, tail, #text - n + 1, true) ~= nil
end

-- Splits the query wherever a base name could join a variant's: at each space, or at each character
-- in languages that put nothing between them (Chinese). `Q.open` is the query without its closing
-- space.
function F.prepare(q)
    local Q = { q = q, heads = {}, rests = {}, stamp = {}, splits = {} }
    if byte(q, #q) == 32 then Q.open = q:sub(1, #q - 1) end
    local _, letters = q:gsub("[^\128-\191%s]", "")
    Q.letters = letters
    Q.first, Q.join = X.suffixOrder()
    if Q.join == "" then
        for at = 2, #q do
            local b = byte(q, at)
            if b < 128 or b > 191 then
                Q.heads[#Q.heads + 1] = q:sub(1, at - 1)
                Q.rests[#Q.rests + 1] = q:sub(at)
            end
        end
        return Q
    end
    local at = find(q, " ", 2, true)
    while at ~= nil and at < #q do
        Q.heads[#Q.heads + 1] = q:sub(1, at - 1)
        Q.rests[#Q.rests + 1] = q:sub(at + 1)
        at = find(q, " ", at + 1, true)
    end
    return Q
end

-- The tier of a match inside the variant's own name, or false. Kept per query, since many items
-- share a variant.
function F.inSuffix(Q, s)
    local tier = Q.stamp[s]
    if tier ~= nil then return tier end
    tier = false
    local sf = X.suffixFold(s)
    if sf then
        local q = Q.q
        if Q.first then
            -- The variant comes first here, so a match at its start begins the full name.
            if find(sf, q, 1, true) then
                tier = F.tier(sf, q)
                if tier == 1 then tier = 2 end
            elseif Q.open ~= nil and endsWith(sf, Q.open) then
                tier = (#sf == #Q.open) and 2 or (boundary(byte(sf, #sf - #Q.open)) and 3 or 4)
            end
        else
            local at = find(sf, q, 1, true)
            if at ~= nil then
                tier = 4
                while at do
                    if at == 1 or boundary(byte(sf, at - 1)) then tier = 3 break end
                    at = find(sf, q, at + 1, true)
                end
            end
        end
    end
    Q.stamp[s] = tier
    return tier
end

-- The splits of the query whose variant part fits variant `s`, or false. Kept per query.
function F.splitsOf(Q, s)
    local ks = Q.splits[s]
    if ks ~= nil then return ks end
    ks = false
    local sf = #Q.heads > 0 and X.suffixFold(s) or false
    if sf then
        for k = 1, #Q.heads do
            local fits
            if Q.first then fits = endsWith(sf, Q.heads[k]) else fits = find(sf, Q.rests[k], 1, true) == 1 end
            if fits then
                if not ks then ks = {} end
                ks[#ks + 1] = k
            end
        end
    end
    Q.splits[s] = ks
    return ks
end

-- The tier when the query runs across the join of base name `f` and variant `s`, or nil.
function F.spans(Q, f, s)
    local ks = F.splitsOf(Q, s)
    if not ks then return nil end
    local sf = X.suffixFold(s)
    local a, b = f, sf
    if Q.first then a, b = sf, f end
    local best
    for i = 1, #ks do
        local k = ks[i]
        local head, rest = Q.heads[k], Q.rests[k]
        local fits
        if Q.first then fits = find(b, rest, 1, true) == 1 else fits = endsWith(a, head) end
        if fits then
            local tier
            if #a == #head then
                tier = (rest == b) and 1 or 2
            else
                tier = boundary(byte(a, #a - #head)) and 3 or 4
            end
            if best == nil or tier < best then best = tier end
        end
    end
    return best
end

-- A variant's best tier, by its own name or across the join, or nil.
function F.ownTier(Q, f, s)
    local tier = F.inSuffix(Q, s) or nil
    local span = F.spans(Q, f, s)
    if span ~= nil and (tier == nil or span < tier) then tier = span end
    return tier
end

-- Two letters inside a variant's name ("li" in "of healing") do not count, or an ordinary search
-- would load the whole gear table.
function F.reachesVariant(Q)
    local q = Q.q
    for _, s in ipairs(X.allSuffixes()) do
        if F.splitsOf(Q, s) then return true end
        local sf = Q.letters >= 3 and X.suffixFold(s) or nil
        if sf then
            local at = find(sf, q, 1, true)
            while at do
                if at == 1 or boundary(byte(sf, at - 1)) then return true end
                at = find(sf, q, at + 1, true)
            end
        end
    end
    return false
end

-- The root is the worst row kept.
function F.siftUp(i)
    local heap = C.heap
    while i > 1 do
        local p = floor(i / 2)
        if not F.before(heap[p], heap[i]) then return end
        heap[p], heap[i] = heap[i], heap[p]
        i = p
    end
end

function F.siftDown(i)
    local heap, n = C.heap, C.n
    while true do
        local worst, l = i, 2 * i
        if l <= n and F.before(heap[worst], heap[l]) then worst = l end
        if l + 1 <= n and F.before(heap[worst], heap[l + 1]) then worst = l + 1 end
        if worst == i then return end
        heap[i], heap[worst] = heap[worst], heap[i]
        i = worst
    end
end

-- A new gathering of at most `limit` rows for `finder`, which may put what crafts take first among
-- the matches of one tier (`goodsFirst`).
function F.gather(finder, limit)
    C.n, C.count, C.limit = 0, 0, math.max(1, limit)
    C.goods = finder._opts.goodsFirst == true
end

-- Adds a match. `s` is the variant: 0 for the item itself, -1 for one row that stands for all its
-- variants. Over the limit it replaces the worst row kept.
local function add(id, s, tier)
    C.count = C.count + 1
    local n, limit = C.n, C.limit
    if n < limit then
        n = n + 1
        C.n = n
        C.id[n], C.suf[n], C.tier[n], C.heap[n] = id, s, tier, n
        return F.siftUp(n)
    end
    local spare = limit + 1
    C.id[spare], C.suf[spare], C.tier[spare] = id, s, tier
    local root = C.heap[1]
    if not F.before(spare, root) then return end
    C.id[root], C.suf[root], C.tier[root] = id, s, tier
    F.siftDown(1)
end

-- The order: the tier, then a pet after everything else, then (`C.goods`) what crafts take before
-- anything else, then the base name's bytes, then the variant's (the item's own row first), then the
-- id, then the variant. Names, classes and ids alone decide it, so rows do not move while names load.
function F.before(a, b)
    local ta, tb = C.tier[a], C.tier[b]
    if ta ~= tb then return ta < tb end
    local ia, ib = C.id[a], C.id[b]
    local pa, pb = X.kindOf(ia) == "pet", X.kindOf(ib) == "pet"
    if pa ~= pb then return pb end
    if C.goods and X.goods(ia) ~= X.goods(ib) then return X.goods(ia) end
    local fa, fb = X.fold[ia], X.fold[ib]
    if fa ~= fb then return fa < fb end
    local sa, sb = C.suf[a], C.suf[b]
    if (sa > 0) ~= (sb > 0) then return sb > 0 end
    if sa > 0 then
        local na, nb = X.suffixFold(sa) or "", X.suffixFold(sb) or ""
        if na ~= nb then return na < nb end
    end
    if ia ~= ib then return ia < ib end
    return sa < sb
end

local function addVariants(id, tier)
    local list = X.scratch
    for j = 1, tonumber((suffixes("ItemSuffixList", id, list))) or 0 do add(id, list[j], tier) end
end

-- Finds the matches of a name query and returns how many there were. A longer query searches only
-- the last one's matches.
function F.runName(finder, q)
    if finder._lastQuery == q and finder._lastGen == X.gen and C.by == finder and C.byQuery == q then
        return C.count
    end
    local source = X.order
    local last = finder._lastQuery
    if last ~= nil and finder._lastGen == X.gen and #q > #last and q:sub(1, #last) == last then
        source = finder._matches
    end
    local Q = F.prepare(q)
    local matched, groups = {}, {}
    local fold, list = X.fold, X.scratch
    -- With `byItem`, gear is treated like any other item.
    local variants = finder._opts.byItem ~= true
    -- First count the items whose base name matches. One alone lists all its variants; two or more
    -- get one row each, plus any variant the query itself names.
    for i = 1, #source do
        local id = source[i]
        local f = fold[id]
        if f ~= nil and variants and X.kindOf(id) == "versions" then
            local baseTier
            if find(f, Q.q, 1, true) then
                baseTier = F.tier(f, Q.q)
            elseif Q.open ~= nil and not Q.first and endsWith(f, Q.open) then
                baseTier = (#f == #Q.open) and 2
                    or (boundary(byte(f, #f - #Q.open)) and 3 or 4)
            end
            if baseTier ~= nil then
                groups[#groups + 1] = id
                C.group[id] = baseTier
            end
        end
    end
    local single = #groups == 1 and groups[1] or nil
    local many = #groups >= 2
    F.gather(finder, bound(BBB.WATCH_FINDER_MATCHES, 200))
    for i = 1, #source do
        local id = source[i]
        local f = fold[id]
        if f ~= nil then
            if variants and X.kindOf(id) == "versions" then
                local baseTier = C.group[id]
                local hit = baseTier ~= nil
                local fromBase = baseTier ~= nil and math.max(2, baseTier) or nil
                for j = 1, tonumber((suffixes("ItemSuffixList", id, list))) or 0 do
                    local s = list[j]
                    local tier = F.ownTier(Q, f, s)
                    if tier ~= nil then
                        if id == single then tier = math.min(tier, fromBase) end
                        add(id, s, tier)
                        hit = true
                    elseif id == single then
                        add(id, s, fromBase)
                    end
                end
                if many and baseTier ~= nil then add(id, -1, baseTier) end
                if hit then matched[#matched + 1] = id end
            elseif find(f, Q.q, 1, true) then
                matched[#matched + 1] = id
                add(id, 0, F.tier(f, Q.q))
            end
        end
    end
    for _, id in ipairs(groups) do C.group[id] = nil end
    if variants and not X.tableAsk and F.reachesVariant(Q) then X.askTable() end
    finder._lastQuery, finder._lastGen, finder._matches = q, X.gen, matched
    F.ordered()
    C.by, C.byQuery = finder, q
    return C.count
end

-- Sorts the rows kept; returns how many matched in all.
function F.ordered()
    local order = C.order
    for i = 1, C.n do order[i] = C.heap[i] end
    for i = #order, C.n + 1, -1 do order[i] = nil end
    table.sort(order, F.before)
    C.by, C.byQuery = nil, nil
    return C.count
end

-- Digits alone, or an id inside a pasted item link or web address.
function F.queryId(q, raw)
    local digits = match(q, "^%d+$") or match(raw, "item=(%d+)") or match(raw, "item:(%d+)")
    return X.validId(digits)
end

-- A run that no input caused leaves the list where the player scrolled it.
function F.rerun(finder)
    finder._still = true
    local ok, err = pcall(F.run, finder)
    finder._still = nil
    if not ok then error(err, 0) end
end

-- What the box says, read as one line of a list, for a finder that takes amounts (`opts.amounts`).
function F.entry(finder, raw)
    if finder._opts.amounts ~= true or type(BBB.ListText) ~= "table" then return nil end
    return BBB.ListText.entry(raw)
end

-- Whether a name holding a number holds `q`: "17 pound" is a name before it is seventeen of something.
function F.numberInName(q)
    for i = 1, #X.numbered do
        if find(X.fold[X.numbered[i]], q, 1, true) then return true end
    end
    return false
end

-- One line with its amount: the first of its readings that finds something, the amount kept beside the
-- rows (`_qty`) for the pick. A number alone may yet be an amount, so it lists nothing before Enter
-- (`_entered`), and then names an item.
function F.runLine(finder, entry, raw)
    finder._idQuery = nil
    local id = entry.id
    if entry.number ~= nil and finder._entered == raw then id = entry.number end
    if X.validId(id) ~= nil then
        finder._lastQuery, finder._matches = nil, nil
        finder._qty = BBB.ListText.qtyOf(entry, function(name) return X.foldText(name) == X.fold[id] end)
        finder._wanted = entry.suffix ~= nil and F.key(id, entry.suffix) or nil
        return F.runId(finder, id)
    end
    local short = match(entry.text, "^[xX]?%s*%d[%d%.,]*%s*[xX]?$") ~= nil
    for _, reading in ipairs(short and {} or entry.readings) do
        local q = X.foldText(reading.name)
        local _, letters = q:gsub("[^\128-\191]", "")
        if letters < bound(BBB.WATCH_FINDER_MIN_LETTERS, 2) then
            short = true
        elseif reading.qty ~= nil or not find(q, "%d") or F.numberInName(q) then
            local n = F.runName(finder, q)
            if n > 0 then
                finder._qty = reading.qty
                finder._capped = n > bound(BBB.WATCH_FINDER_MATCHES, 200)
                return F.show(finder, "results", n)
            end
        end
    end
    finder._lastQuery, finder._matches = nil, nil
    return F.show(finder, short and "idle" or X.loading() and "loading" or "none", 0)
end

function F.run(finder)
    finder._ranAt, finder._gen = X.now(), X.gen
    finder._capped, finder._qty, finder._wanted = false, nil, nil
    if finder._pinned ~= nil then
        finder._qty = finder._pinQty
        return F.runPinned(finder)
    end
    if finder._list ~= nil then return F.tryList(finder) end
    local raw = finder.box:GetContents()
    local entry = F.entry(finder, raw)
    if entry ~= nil then return F.runLine(finder, entry, raw) end
    local q = trim(finder.box:Query())
    local inner = match(q, '^"(.*)"$') or match(q, "^\194\171(.*)\194\187$")
    if inner ~= nil then q = trim(inner) end
    local id = F.queryId(q, raw)
    if id ~= nil then
        finder._lastQuery, finder._matches = nil, nil
        return F.runId(finder, id)
    end
    finder._idQuery = nil
    local _, letters = q:gsub("[^\128-\191]", "")
    if letters < bound(BBB.WATCH_FINDER_MIN_LETTERS, 2) then
        finder._lastQuery, finder._matches = nil, nil
        return F.show(finder, "idle", 0)
    end
    local n = F.runName(finder, X.foldText(q))
    finder._capped = n > bound(BBB.WATCH_FINDER_MATCHES, 200)
    if n > 0 then return F.show(finder, "results", n) end
    return F.show(finder, X.loading() and "loading" or "none", 0)
end

function F.itemRows(id, finder)
    F.gather(finder, bound(BBB.WATCH_FINDER_MATCHES, 200))
    if F.kind(finder, id) == "versions" then addVariants(id, 1) else add(id, 0, 1) end
    return F.ordered()
end

-- `byItem` reads all gear as plain items.
function F.kind(finder, id)
    local kind = X.kindOf(id)
    if finder._opts.byItem == true and (kind == "versions" or kind == "plain") then return "item" end
    return kind
end

-- Shows the variants of the item that `F.pin` chose.
function F.runPinned(finder)
    local id = finder._pinned
    local name = X.name[id] or X.cachedName(id)
    -- Asked for by its number, and run again as it lands.
    if name == nil then return F.runId(finder, id) end
    X.learn(id, name)
    finder._idQuery = nil
    if finder._pinText ~= name then
        finder._pinText, finder._seen = name, name
        finder.box:SetQuery(name, true)
    end
    return F.show(finder, "results", F.itemRows(id, finder))
end

function F.runId(finder, id)
    finder._idQuery = id
    local name = X.name[id] or X.cachedName(id)
    if name ~= nil then
        X.learn(id, name)
        return F.show(finder, "results", F.itemRows(id, finder))
    end
    local exists = itemApi("DoesItemExistByID")
    if exists ~= nil then
        local ok, real = pcall(exists, id)
        if ok and real == false then return F.show(finder, "no_id", 0) end
    end
    if X.failed[id] then return F.show(finder, "no_id", 0) end
    if X.asked[id] == nil and X.ensureFrame() ~= nil then X.ask(id, X.now()) end
    if X.failed[id] then return F.show(finder, "no_id", 0) end
    X.drive()
    F.gather(finder, 1)
    add(id, 0, 1)
    return F.show(finder, "id_loading", F.ordered())
end

-- ── The results ─────────────────────────────────────────────────────────────

local ITEM_COLUMN = { key = "item", cell = "item", titleId = "ITEM", flex = true, min = 104, sortable = false }
-- One item's versions with what each is listed for.
local FIGURED = { ITEM_COLUMN,
    { key = "buyout", cell = "money", titleKey = "MARKET_COL_BUYOUT", titleFallback = "Min buyout",
        sortable = false } }

local BADGE = {
    listed = { "muted", function() return label("SHOP_WATCH_FIND_LISTED", "On the list") end },
    cannot = { "warn", function() return label("SHOP_STATUS_WATCH_CANNOT", "Can't watch") end },
    full = { "muted", function() return label("SHOP_WATCH_FIND_FULL", "List full") end },
    add = { "info", function() return label("SHOP_WATCH_FIND_ADD", "Add") end },
    -- 41 is the most variants an item has, so the column is measured at its widest.
    variants = { "info", function()
        return BBB.FormatLabel("SHOP_WATCH_FIND_VARIANTS", "%d variants", 41)
    end },
}

-- One function per count, so drawing a row allocates nothing.
function X.variantWord(n)
    local fn = X.variantWords[n]
    if fn == nil then
        fn = function() return BBB.FormatLabel("SHOP_WATCH_FIND_VARIANTS", "%d variants", n) end
        X.variantWords[n] = fn
    end
    return fn
end

-- The item id, "<id>:<s>" for a variant, or "g:<id>" for one row that stands for all variants.
function F.key(id, s)
    if s == nil or s == 0 then return id end
    if s < 0 then return "g:" .. id end
    return id .. ":" .. s
end

-- Returns the item, its variant or nil, and whether the row stands for all variants.
function F.parseKey(key)
    if type(key) == "number" then return key, nil, false end
    if type(key) ~= "string" then return nil end
    local group = match(key, "^g:(%d+)$")
    if group ~= nil then return tonumber(group), nil, true end
    local id, s = match(key, "^(%d+):(%d+)$")
    return tonumber(id), tonumber(s), false
end

-- The items on Watch's list, by id or "<id>:<s>", and its number of lines.
function F.watchList()
    local listed, lines = {}, 0
    if type(BBB.ShoppingLocalWatchList) ~= "function" then return listed, lines end
    local ok, list = pcall(BBB.ShoppingLocalWatchList, BBB)
    if not ok or type(list) ~= "table" or type(list.lines) ~= "table" then return listed, lines end
    for _, line in ipairs(list.lines) do
        if type(line) == "table" then
            lines = lines + 1
            local id, s = tonumber(line.itemId), tonumber(line.suffix)
            if id ~= nil then listed[s ~= nil and (id .. ":" .. s) or id] = true end
        end
    end
    return listed, lines
end

-- Gear with one variant is on the list as variant 0.
function F.word(key, id, s, listed, full)
    if s ~= nil and s < 0 then return "variants" end
    local identity = key
    if s == nil and X.kindOf(id) == "plain" then identity = id .. ":0" end
    if listed[identity] then return "listed" end
    if X.kindOf(id) == "pet" or X.refused[key] then return "cannot" end
    if full then return "full" end
    return "add"
end

-- One item's versions by what each is listed for, cheapest first and the ones nobody lists last, where
-- the surface hands that figure over (`figure`): the figures by the match's place, else nil.
function F.byFigure(finder)
    local read = finder._opts.figure
    if finder._pinned == nil or type(read) ~= "function" then return nil end
    local of, place = {}, {}
    for i = 1, C.n do
        local at = C.order[i]
        local ok, copper = pcall(read, C.id[at], C.suf[at])
        of[at], place[at] = ok and tonumber(copper) or nil, i
    end
    table.sort(C.order, function(a, b)
        if (of[a] == nil) ~= (of[b] == nil) then return of[b] == nil end
        if of[a] ~= of[b] then return of[a] < of[b] end
        return place[a] < place[b]
    end)
    return of
end

-- The list with the figures' column, or without it.
function F.showFigures(finder, on)
    if finder._opts.figure == nil or finder.list == nil or finder._figured == on then return end
    finder._figured = on
    if finder._providers == nil then
        finder._providers = { [true] = F.provider(finder, FIGURED), [false] = F.provider(finder) }
    end
    call(finder.list, "SetProvider", finder._providers[on])
end

-- Names that arrive sort the rows again, so the highlight and the first visible row stay with their
-- items; only input scrolls.
function F.show(finder, state, n)
    finder._state = state
    n = math.min(n or 0, bound(BBB.WATCH_FINDER_MATCHES, 200), C.n)
    local figures = n > 0 and F.byFigure(finder) or nil
    F.showFigures(finder, figures ~= nil)
    local rows = finder._rows
    local held = finder._highlight ~= nil and rows.id[finder._highlight] or finder._wanted
    local still = finder._still == true
    local top = nil
    if still then
        local ok, first = call(finder.list, "VisibleRange")
        if ok and type(first) == "number" then top = rows.id[first] end
    end
    local listed, lines = {}, 0
    if n > 0 and finder._opts.badges ~= false then listed, lines = F.watchList() end
    local full = lines >= bound(BBB.AHW_MAX_LINES, 10)
    local list = X.scratch
    for i = 1, n do
        local at = C.order[i]
        local id, s = C.id[at], C.suf[at]
        local key = F.key(id, s)
        rows.id[i], rows.item[i] = key, id
        rows.suffix[i] = s > 0 and s or nil
        rows.name[i], rows.quality[i] = X.name[id], X.quality(id)
        rows.word[i] = F.word(key, id, s ~= 0 and s or nil, listed, full)
        rows.count[i] = s < 0 and tonumber((suffixes("ItemSuffixList", id, list))) or nil
        rows.figure[i] = figures ~= nil and figures[at] or nil
    end
    for i = n + 1, #rows.item do rows.item[i] = nil end
    -- Last, under every match, the words themselves (`onPhrase`).
    local phrase, phraseWord = F.phraseOf(finder, state)
    if phrase ~= nil then
        n = n + 1
        rows.id[n], rows.item[n], rows.suffix[n], rows.name[n] = "p:" .. phrase, nil, nil, phrase
        rows.quality[n], rows.word[n], rows.count[n], rows.figure[n] = nil, phraseWord, nil, nil
        if state ~= "results" then
            state = "results"
            finder._state = state
        end
    end
    for i = n + 1, #rows.id do
        rows.id[i], rows.item[i], rows.suffix[i], rows.name[i] = nil, nil, nil, nil
        rows.quality[i], rows.word[i], rows.count[i], rows.figure[i] = nil, nil, nil, nil
    end
    finder._n = n
    local view = finder.list
    if view ~= nil then
        -- With `hostPlaces` the caller shows the list; shown here, it would appear for a frame
        -- where it was built.
        if not finder._opts.hostPlaces then call(view, state == "idle" and "Hide" or "Show") end
        local at, topAt = n > 0 and 1 or nil, nil
        for i = 1, n do
            if rows.id[i] == held then at = i end
            if top ~= nil and rows.id[i] == top then topAt = i end
        end
        -- Refresh first: the list limits a scroll by the count it last read.
        call(view, "Refresh")
        if topAt ~= nil then
            local ok, first = call(view, "VisibleRange")
            if not ok or first ~= topAt then call(view, "ScrollTo", topAt) end
        end
        F.highlight(finder, at, still)
    end
    F.notify(finder)
end

-- The words in the box as a phrase the surface can take, and the row's word; nil for a number, a
-- link, a green pinned to its versions, and a box of fewer letters than a name search takes. With no
-- match yet and names on their way it waits: Enter takes the first row, which would be the words.
function F.phraseOf(finder, state)
    local verdict = finder._opts.phraseWord
    if type(finder._opts.onPhrase) ~= "function" or type(verdict) ~= "function"
        or (state ~= "results" and state ~= "none") or finder._idQuery ~= nil or finder._pinned ~= nil then
        return nil
    end
    local raw = finder.box:GetContents()
    if find(raw, "[|%d]") then return nil end
    local ok, phrase, word = pcall(verdict, raw, finder._rows.item)
    if not ok or type(phrase) ~= "string" then return nil end
    return phrase, word
end

function F.onScreen(key)
    for finder in pairs(X.finders) do
        local ok, first, last = call(finder.list, "VisibleRange")
        if ok and type(first) == "number" and type(last) == "number" then
            for i = first, math.min(last, finder._n or 0) do
                if finder._rows.id[i] == key then return true end
            end
        end
    end
    return false
end

-- The row Enter picks, shown as the list's selection. `still` leaves the scroll alone.
function F.highlight(finder, index, still)
    finder._highlight = index
    local list = finder.list
    if list == nil then return end
    finder._mirror = true
    call(list, "SetSelection", index and { finder._rows.id[index] } or {})
    finder._mirror = false
    if index == nil or still then return end
    call(list, "RevealId", finder._rows.id[index])
end

function F.step(finder, delta)
    local n = finder._n or 0
    if n == 0 then return end
    F.highlight(finder, math.max(1, math.min(n, (finder._highlight or 0) + delta)))
end

-- A click on the highlighted row deselects it, so an empty selection means that row.
function F.onRow(finder, list)
    if finder._mirror then return end
    local ok, selection = call(list, "Selection")
    local key = ok and type(selection) == "table" and selection[1] or nil
    if key == nil and finder._highlight ~= nil then key = finder._rows.id[finder._highlight] end
    if key ~= nil then F.pick(finder, key) end
end

-- Lists the variants of one item, with its base name in the box. The next key goes back to
-- searching.
function F.pin(finder, id)
    finder._pinned, finder._pinQty, finder._pinText = id, finder._qty, nil
    finder._highlight = nil
    F.run(finder)
end

-- The pick goes to the surface, whose add is the authority: on an add, or a refusal
-- because the list is fixed while Watch runs (its box then out of sight), the finder
-- clears itself and answers true; a refusal that Watch cannot take the row is remembered.
-- A group row adds nothing: it lists that item's variants. `stay`: a pick with an amount leaves the
-- keyboard in the emptied box, for the next line of a list.
function F.pick(finder, key, link, stay)
    local words = type(key) == "string" and match(key, "^p:(.+)$") or nil
    if words ~= nil then
        local ok, added = pcall(finder._opts.onPhrase, words)
        if ok and added then finder:Clear() end
        return ok and added == true
    end
    local onPick = finder._opts.onPick
    if type(onPick) ~= "function" then return false end
    local id, s, group = F.parseKey(key)
    if id == nil then return false end
    if group then
        F.pin(finder, id)
        return false
    end
    if s == nil and F.kind(finder, id) == "plain" then s = 0 end
    local qty = finder._qty
    local ok, added, code = pcall(onPick, id, link, s, qty)
    if ok and (added or code == "fixed") then
        finder:Clear(stay == true and qty ~= nil)
        return true
    end
    if ok and (code == "ambiguous" or code == "version_unknown" or code == "versions_many") then
        X.refused[key] = true
    end
    if ok and code == "needs_version" and F.visible(finder) then
        F.pin(finder, id)
        return false
    end
    if finder._state ~= "idle" then
        local at = finder._highlight
        for i = 1, finder._n or 0 do
            if finder._rows.id[i] == key then at = i end
        end
        F.rerun(finder)
        if at ~= nil and at <= (finder._n or 0) then F.highlight(finder, at, true) end
    end
    return false
end

function F.onEnter(finder)
    local raw = finder.box:GetContents()
    local entry = F.entry(finder, raw)
    if entry ~= nil and entry.number ~= nil and finder._entered ~= raw then
        finder._entered = raw
        F.run(finder)
        return "keepFocus"
    end
    local at = finder._state ~= "idle" and finder._highlight or nil
    if entry ~= nil and (at == nil or entry.id ~= nil) and F.takeList(finder, raw) then return "keepFocus" end
    -- Nothing to pick yet, with names on their way: the keyboard stays for the Enter that does.
    if at == nil then return entry ~= nil and finder._state == "loading" and "keepFocus" or nil end
    local key = finder._rows.id[at]
    if key ~= nil then
        local _, _, group = F.parseKey(key)
        local qty = finder._qty
        local picked = F.pick(finder, key, nil, true)
        if (group and finder._pinned) or (picked and qty ~= nil) then return "keepFocus" end
    end
end

local function linkName(link)
    local name = type(link) == "string" and match(link, "|h%[(.-)%]|h") or nil
    if name == nil then return nil end
    return trim((name:gsub("|A.-|a", ""):gsub("|T.-|t", "")))
end

-- A shift-clicked or dragged link (the box already shows its name), or one pasted in. A
-- link naming one variant is that variant, its name learned for the variant and never for
-- the base item; a green's link naming none lists its variants and says nothing. A drag
-- released over the watch list reaches the box out of sight too: the surface still
-- answers for the item, and nothing stays in a box the player cannot clear. `qty`: the amount that
-- stood in the box before it, or beside it in what was pasted.
function F.onLink(finder, id, link, name, qty)
    id = X.validId(id)
    if id == nil then return end
    finder._qty = qty
    local variants = finder._opts.byItem ~= true
    local lid, s, why = suffixes("ItemVersionOfLink", link)
    local key = (variants and lid == id and s ~= nil and s > 0) and F.key(id, s) or id
    if not F.visible(finder) then
        if not F.pick(finder, key, link) then finder:Clear() end
        return
    end
    if not finder._active then F.activate(finder) end
    name = name or linkName(link)
    if type(name) ~= "string" or name == "" then name = nil end
    local green = X.kindOf(id) == "versions"
    if variants and lid == id and why == "needs_version" then
        if name ~= nil then X.learn(id, name) end
        return F.pin(finder, id)
    end
    if name ~= nil then
        if key ~= id then
            X.vname[key], X.vtail[key], X.vwait[key] = name, nil, nil
        elseif not green then
            X.learn(id, name)
        end
    end
    if F.pick(finder, key, link, true) then return end
    -- Refused: show the item's variants, or its own row.
    if green and variants and X.name[id] ~= nil then return F.pin(finder, id) end
    if name ~= nil and finder.box:GetContents() ~= name then finder.box:SetContents(name) end
    finder._highlight = nil
    F.run(finder)
end

-- The amount typed before a link that then took the box over ("40", then a shift-click), or nil.
function F.amountTyped(finder)
    if finder._opts.amounts ~= true then return nil end
    return tonumber(match(finder._seen or "", "^%s*[xX]?%s*(%d+)%s*[xX]?%s*$"))
end

-- So many bytes more in one change is no keystroke: a paste, which a list acts on at once.
local PASTED = 16

function F.onQuery(finder)
    finder._highlight = nil
    local raw = finder.box:GetContents()
    local pasted = #raw - #(finder._seen or "") >= PASTED
    finder._seen = raw
    if finder._list ~= nil and finder._list.raw ~= raw then finder._list = nil end
    if finder._pinned ~= nil and raw ~= finder._pinText then finder._pinned = nil end
    if pasted and F.takeList(finder, raw) then return end
    local linked = tonumber(match(raw, "|Hitem:(%d+)"))
    if linked ~= nil then
        local entry = F.entry(finder, raw)
        if entry == nil then return F.onLink(finder, linked, raw, nil) end
        local qty = BBB.ListText.qtyOf(entry, function(name) return name == entry.name end)
        return F.onLink(finder, entry.id, entry.link, entry.name, qty)
    end
    if not finder._active and finder:Typed() then F.activate(finder) end
    F.run(finder)
    if not F.inUse(finder) then F.idle(finder) end
end

-- ── A list, pasted or typed ─────────────────────────────────────────────────

-- The item a whole name is, of several of that name what crafts take, then what a price is held for,
-- then the lowest number; its variant where the name is a green's in full; and whether no name still
-- on its way could be a better answer. A green's base name alone is no one item to buy.
function F.named(fold)
    local held = X.byFold[fold]
    local best, rank
    for _, id in ipairs(type(held) == "table" and held or { held }) do
        local kind = X.kindOf(id)
        if kind ~= "versions" and kind ~= "pet" then
            local at = X.goods(id) and 1 or X.held[id] and 2 or 3
            if best == nil or at < rank or (at == rank and id < best) then best, rank = id, at end
        end
    end
    if best ~= nil then return best, X.kindOf(best) == "plain" and 0 or nil, rank < 3 end
    return F.versionNamed(fold)
end

-- A green named in full ("Bandit Cloak of the Bear"): its item and its variant.
function F.versionNamed(fold)
    local Q = F.prepare(fold)
    for k = 1, #Q.heads do
        local base, own = Q.heads[k], Q.rests[k]
        if Q.first then base, own = own, base end
        local held = X.byFold[base]
        for _, id in ipairs(type(held) == "table" and held or { held }) do
            local list = X.scratch
            for j = 1, tonumber((suffixes("ItemSuffixList", id, list))) or 0 do
                if X.suffixFold(list[j]) == own then return id, list[j], true end
            end
        end
    end
    return nil
end

-- One entry of a list as a line to buy, `false` where it names no item to buy, nil while names that
-- could answer it are on their way.
function F.lineOf(finder, entry, done)
    local id = X.validId(entry.id or entry.number)
    if id == nil then
        for _, reading in ipairs(entry.readings) do
            local found, s, sure = F.named(X.foldText(reading.name))
            if found ~= nil then
                if not (sure or done) then return nil end
                return { itemId = found, suffix = s, qty = reading.qty or 1, text = entry.text }
            end
        end
        -- A green in full, whose item the client has not named: the gear table's are asked now.
        for _, reading in ipairs(not X.tableAsk and finder._opts.byItem ~= true and entry.readings or {}) do
            if F.reachesVariant(F.prepare(X.foldText(reading.name))) then
                X.askTable()
                done = done and not X.loading()
                break
            end
        end
        if done then return false end
        return nil
    end
    local fold = X.fold[id]
    if fold == nil and not (done or X.failed[id]) then return nil end
    if fold == nil and entry.link == nil then return false end
    local s, kind = entry.suffix, F.kind(finder, id)
    if entry.link ~= nil then
        local lid, version = suffixes("ItemVersionOfLink", entry.link)
        s = lid == id and version or nil
    end
    if kind == "pet" or (kind == "versions" and (s or 0) == 0) then return false end
    local qty = BBB.ListText.qtyOf(entry, function(name) return X.foldText(name) == fold end)
    return { itemId = id, suffix = s or (kind == "plain" and 0) or nil, link = entry.link,
        qty = qty or 1, text = entry.text }
end

-- The list the box holds, tried against the names at hand: handed on (`opts.onList`) once each entry is
-- answered. A row that is one item whole is that item, else each of its parts. Nothing in it an item: no
-- match, and the text stays to be put right.
function F.tryList(finder)
    local held, done = finder._list, not X.loading()
    held.triedAt = X.now()
    local rows, missing, title, guessed, wait = {}, {}, held.list.title, nil, false
    for _, row in ipairs(held.list.rows) do
        local line = row.parts ~= nil and row.id == nil and F.lineOf(finder, row, true)
        if line then
            rows[#rows + 1] = line
        else
            for _, part in ipairs(row.parts or { row }) do
                line = F.lineOf(finder, part, done)
                if line then
                    rows[#rows + 1] = line
                elseif line == nil then
                    wait = true
                elseif part.maybeTitle ~= nil then
                    title, guessed = part.maybeTitle, part.text
                else
                    missing[#missing + 1] = part.text
                end
            end
        end
    end
    if wait then return F.show(finder, "loading", 0) end
    finder._list = nil
    if #rows == 0 then return F.show(finder, "none", 0) end
    -- One item whole and nothing else was no list: it is found as any line is.
    if #rows == 1 and #missing == 0 and title == nil then return F.run(finder) end
    F.show(finder, "idle", 0)
    local ok, taken = pcall(finder._opts.onList, { title = title, guessed = guessed, rows = rows,
        missing = missing })
    -- A list refused (words on the surface's line) stays in the box.
    if ok and taken ~= false then finder:Clear() end
end

-- What the box holds as a list, where it is one: two entries or more, or one under a name for the list.
-- Answers whether it is; one item's whole name never is.
function F.takeList(finder, raw)
    if type(finder._opts.onList) ~= "function" or type(BBB.ListText) ~= "table" then return false end
    local list = BBB.ListText.read(raw)
    if list.count < (list.title ~= nil and 1 or 2) then return false end
    local only = list.title == nil and #list.rows == 1 and list.rows[1] or nil
    if only ~= nil and only.id == nil and F.lineOf(finder, only, true) then return false end
    if not finder._active then F.activate(finder) end
    -- What a line names by its number is read too: a link says its name, but a green's says a version's.
    for _, row in ipairs(list.rows) do
        for _, entry in ipairs(row.parts or { row }) do
            local id = X.validId(entry.id or entry.number)
            if id ~= nil then X.enqueue(id, X.kindOf(id) ~= "versions" and entry.name or nil) end
        end
    end
    finder._idQuery, finder._lastQuery, finder._matches = nil, nil, nil
    finder._list = { list = list, raw = raw }
    F.tryList(finder)
    X.drive()
    return true
end

-- ── In use, and idle ────────────────────────────────────────────────────────

-- A client without `IsVisible` counts as visible.
function F.visible(finder)
    local ok, visible = call(finder.box, "IsVisible")
    return not ok or visible == true
end

function F.inUse(finder)
    return F.visible(finder) and (finder:Focused() or finder:Typed())
end

function F.activate(finder)
    finder._active = true
    if X.ensureFrame() == nil then return end
    X.seed(finder)
    X.drive()
end

-- Whether held prices may supply item ids here. Only a function in `opts.heldPrices` that answers
-- false keeps them out: a plain `false` reads as not set.
function F.heldPrices(finder)
    local held = finder ~= nil and finder._opts.heldPrices or nil
    if type(held) == "function" then
        local ok, answer = pcall(held)
        return ok and answer ~= false
    end
    return held ~= false
end

function F.idle(finder)
    finder._active = false
    if not X.anyInUse() then X.dropAsks() end
    X.drive()
end

function F.notify(finder)
    local signature = finder._state .. (finder._capped and "c" or "") .. (X.loading() and "l" or "")
        .. (finder:Unmatched() and "n" or "")
    if finder._signature == signature then return end
    finder._signature = signature
    local onChange = finder._opts.onChange
    if type(onChange) == "function" then pcall(onChange) end
end

function F.emptyWords(finder)
    local state = finder._state
    if state == "loading" then
        return label("SHOP_WATCH_FIND_LOADING", "Reading item names…")
    end
    if state == "no_id" then return label("SHOP_WATCH_FIND_NO_ID", "No item has that number.") end
    return label("SHOP_WATCH_FIND_NONE", "No match.")
end

-- What to do when nothing matched; the other two sentences need no next step.
function F.emptyNext(finder)
    if finder._state == "loading" or finder._state == "no_id" then return nil end
    return label("SHOP_WATCH_FIND_NONE_NEXT", "Shift-click the item or type its item number.")
end

function F.boxHint()
    return label("SHOP_WATCH_FIND_HINT", "Type any part of a name, such as \"of the Bear\", or an"
        .. " item number, or shift-click or drag an item here.")
end

-- ── The finder ──────────────────────────────────────────────────────────────

local COLUMNS = {
    ITEM_COLUMN,
    { key = "verdict", cell = "badge", titleId = "STATUS", width = 48, sortable = false,
      sample = function(measure)
          local best, widest = "", -1
          for _, badge in pairs(BADGE) do
              local ok, word = pcall(badge[2])
              if ok and type(word) == "string" and measure(word) > widest then
                  best, widest = word, measure(word)
              end
          end
          return best
      end },
}

local ITEM_ONLY = { COLUMNS[1] }

local METHODS = {}

function METHODS:Showing() return self._state ~= "idle" end
function METHODS:State() return self._state end
function METHODS:Capped() return self._capped == true and self._state == "results" end
function METHODS:Loading() return X.loading() end
-- No item has the words typed: they stand alone in the results, to take as they are.
function METHODS:Unmatched() return self._state == "results" and self._rows.item[1] == nil end

function METHODS:Focused()
    local ok, focused = call(self.box, "HasFocus")
    return ok and focused == true
end

function METHODS:Typed()
    return match(self.box:GetContents(), "%S") ~= nil
end

-- `keep`: the keyboard stays in the emptied box.
function METHODS:Clear(keep)
    self._pinned, self._pinText, self._pinQty = nil, nil, nil
    self._list, self._entered, self._seen, self._qty, self._wanted = nil, nil, nil, nil, nil
    self.box:SetQuery("", true)
    if not keep then call(self.box, "ClearFocus") end
    self._idQuery, self._lastQuery, self._matches = nil, nil, nil
    F.show(self, "idle", 0)
    if not keep then F.idle(self) end
end

--- Green `id` as its versions, as its one row picked shows them; with its name not loaded yet they come with it.
function METHODS:ShowVersions(id)
    F.activate(self)
    self._idQuery, self._qty = nil, nil
    self.box:SetQuery("", true)
    F.pin(self, id)
end

-- A row's name with the amount typed beside it: what the pick will ask for.
function F.withQty(finder, name)
    if finder._qty == nil or name == nil then return name end
    return BBB.FormatLabel("CRAFT_BOM_SHORT_ENTRY", "%d × %s", finder._qty, name)
end

-- The room a version's name has on its own row: up to its price, and to the row's end where it has none.
function F.nameRoom(list, price)
    local gap, drawn = UI.LIST_COLUMN_GAP, UI.TextWidth(price, 0)
    return list:ColumnWidth("item") + gap + list:ColumnWidth("buyout")
        - (drawn > 0 and math.ceil(drawn) + 2 * gap or 0)
end

function F.provider(finder, columns)
    local rows = finder._rows
    columns = columns or finder._opts.badges == false and ITEM_ONLY or COLUMNS
    local provider = { columns = columns, cache = UI.RowCache(columns) }
    function provider:count() return finder._n or 0 end
    function provider:idFor(index) return rows.id[index] end
    function provider:bind(row, index)
        local cells = row.cells
        local key = rows.id[index]
        if type(cells) ~= "table" or key == nil then return end
        local id, s = rows.item[index], rows.suffix[index]
        if id == nil and cells.item ~= nil then
            cells.item:SetItem(nil, nil, BBB.FormatLabel("SHOP_WATCH_PHRASE", "Watch \"%s\"",
                rows.name[index]), true)
        elseif cells.item ~= nil and type(cells.item.BindItem) == "function" then
            if s ~= nil then
                local name, tail = X.versionName(id, s, key)
                cells.item:BindItem(id, F.withQty(finder, name), rows.quality[index],
                    suffixes("ItemVersionString", id, s), tail)
            else
                cells.item:BindItem(id, F.withQty(finder, rows.name[index]), rows.quality[index])
            end
        end
        if cells.buyout ~= nil then
            local copper = rows.figure[index]
            if copper ~= nil then
                call(cells.buyout, "BindCopper", copper)
            else
                call(cells.buyout, "Clear")
            end
            call(cells.item, "SetCellWidth", F.nameRoom(finder.list, cells.buyout))
        end
        -- A version nobody lists stands back; the other rows take the same cells.
        call(cells.item, "SetAlpha", (cells.buyout == nil or rows.figure[index] ~= nil) and 1 or 0.55)
        if cells.verdict ~= nil and type(cells.verdict.SetState) == "function" then
            local word = rows.word[index]
            if word == "variants" then
                cells.verdict:SetState("info", X.variantWord(rows.count[index] or 0))
            else
                local badge = BADGE[word] or BADGE.add
                cells.verdict:SetState(badge[1], badge[2])
            end
        end
    end
    return provider
end

--- Returns a finder, or nil. `opts.onPick(itemId, link, suffix, qty)` returns whether the item was
--- added and a refusal code; `suffix` is 0 for gear with one variant and nil for other items, `qty`
--- the amount typed beside the name. `hostPlaces`: the caller places and shows the list. `badges =
--- false`: no status word on a row. `recipes`: the recipe book's items are found too.
--- `releaseHidden`: names are dropped once no finder is on screen. `onList` takes a pasted or typed
--- list (F.tryList), or answers false. `onPhrase(text)` takes the words typed, for which
--- `phraseWord(text, itemIds)` answers a phrase and the word on its row.
function UI.WatchFinder(parent, opts)
    if type(opts) ~= "table" or type(UI.SearchBox) ~= "function" or type(UI.List) ~= "function"
        or type(UI.RowCache) ~= "function" then
        return nil
    end
    local finder = setmetatable({ _opts = opts, _state = "idle", _n = 0,
        _rows = { id = {}, item = {}, suffix = {}, name = {}, quality = {}, word = {},
            count = {}, figure = {} } }, { __index = METHODS })
    finder.box = UI.SearchBox(parent, {
        height = opts.height, takesDrops = true,
        placeholderKey = "SHOP_WATCH_FIND_PLACEHOLDER",
        placeholderFallback = "Find an item to watch",
        onChange = function() F.onQuery(finder) end,
        onEnter = function() return F.onEnter(finder) end,
        onLink = function(id, link, name)
            F.onLink(finder, id, link, name, F.amountTyped(finder))
        end,
    })
    if finder.box == nil then return nil end
    if type(opts.placeholder) == "function" and finder.box.placeholder ~= nil then
        call(finder.box.placeholder, "SetResolver", opts.placeholder)
    end
    if type(UI.AttachTooltip) == "function" then
        UI.AttachTooltip(finder.box, {
            bodyFn = type(opts.hint) == "function" and opts.hint or F.boxHint })
    end
    local listParent = opts.listParent or parent
    local rowPitch = tonumber(UI.SHOPPING_LIST_ROW_HEIGHT) or 20
    finder.list = UI.List(listParent, {
        emptyState = { becauseResolver = function() return F.emptyWords(finder) end,
            nextResolver = function() return F.emptyNext(finder) end },
        stateFill = true, headers = false, itemHover = "bare",
        width = tonumber(opts.listWidth) or tonumber(UI.DOCK_COMPACT_CONTENT_WIDTH) or 356,
        height = bound(BBB.WATCH_FINDER_RESULTS, 8) * rowPitch,
        point = { "TOPLEFT", listParent, "TOPLEFT", 0, 0 },
        onSelectionChanged = function(list) F.onRow(finder, list) end,
    })
    if finder.list ~= nil then
        call(finder.list, "SetProvider", F.provider(finder))
        call(finder.list, "Hide")
    end
    local box = finder.box
    call(box, "HookScript", "OnEditFocusGained", function() F.activate(finder) end)
    call(box, "HookScript", "OnEditFocusLost", function()
        if not finder:Typed() then F.idle(finder) end
    end)
    call(box, "HookScript", "OnHide", function()
        F.idle(finder)
        if opts.releaseHidden == true then X.releaseUnseen() end
    end)
    call(box, "HookScript", "OnShow", function()
        if finder:Typed() then F.activate(finder) end
        if finder._list ~= nil then F.takeList(finder, finder._list.raw) end
    end)
    call(box, "SetScript", "OnEscapePressed", function() finder:Clear() end)
    call(box, "HookScript", "OnArrowPressed", function(_, key)
        if key == "UP" then F.step(finder, -1) elseif key == "DOWN" then F.step(finder, 1) end
    end)
    X.finders[finder] = true
    finder._signature = "idle"
    return finder
end

-- Counts only: never let an id or a name out here.
if type(BBB._seams) == "table" then
    BBB._seams.WatchFinderState = function()
        local failed, waiting = 0, 0
        for _ in pairs(X.failed) do failed = failed + 1 end
        for _ in pairs(X.vwait) do waiting = waiting + 1 end
        return { indexed = #X.order, queued = X.size(X.reads) + X.size(X.waits),
            inFlight = X.inFlight,
            failed = failed, driving = X.driving == true, seeds = X.seeds,
            namesWaiting = waiting, rowsHeld = #C.id }
    end
end
