-- UI/WatchFinder.lua — Watch's item finder (WoW Forever): the box on the Watch tab that
-- finds an item to add by a link, its number or any part of its name, and the list of what
-- it found. Names come only from what the addon already holds: the player's own lines,
-- the bags, the saved name index, the ids it holds a price for (enumerated for their names
-- alone) and the items the shipped gear table gives a variant. A green ("of the Bear") is
-- found by its base name and by its variant's name, one row a variant. It asks the auction
-- house nothing, draws no figure, and a row's hover is the item's own tooltip with none
-- of the addon's price rows on it. Names are read in
-- bounded turns on a frame of its own, only while the box is in use, held for the
-- auction-house visit and never stored.
--
-- The Warehouse's rule box (Warehouse.lua) is a second finder over the same index, built
-- through the options UI.WatchFinder documents: no badges, one row an item, and its names
-- let go once no finder is on screen.

local _, BBB = ...

BBB.UI = BBB.UI or {}
local UI = BBB.UI

-- Resolved at call time: the UI files load before the locales.
local label = BBB.LocaleLabel

BBB.WATCH_FINDER_READS_PER_TURN = BBB.WATCH_FINDER_READS_PER_TURN or 400
BBB.WATCH_FINDER_REQUESTS_PER_TURN = BBB.WATCH_FINDER_REQUESTS_PER_TURN or 40
BBB.WATCH_FINDER_IN_FLIGHT = BBB.WATCH_FINDER_IN_FLIGHT or 200
BBB.WATCH_FINDER_TIMEOUT_SECONDS = BBB.WATCH_FINDER_TIMEOUT_SECONDS or 10
BBB.WATCH_FINDER_RESORT_SECONDS = BBB.WATCH_FINDER_RESORT_SECONDS or 1
-- The list's height in rows; it holds up to WATCH_FINDER_MATCHES and scrolls.
BBB.WATCH_FINDER_RESULTS = BBB.WATCH_FINDER_RESULTS or 8
BBB.WATCH_FINDER_MATCHES = BBB.WATCH_FINDER_MATCHES or 200
BBB.WATCH_FINDER_MIN_LETTERS = BBB.WATCH_FINDER_MIN_LETTERS or 2
BBB.WATCH_FINDER_NAME_RETRY_SECONDS = BBB.WATCH_FINDER_NAME_RETRY_SECONDS or 1
BBB.WATCH_FINDER_NAME_TRIES = BBB.WATCH_FINDER_NAME_TRIES or 3

local floor = math.floor
local find, byte, match = string.find, string.byte, string.match

local F = {}   -- one finder: its box, its query and its results
local X = {}   -- the visit's name index and the job that fills it
-- The rows a query keeps: at most the bound's, the best by F.before, in a heap whose root
-- is the worst kept (slot bound + 1 holds the row being weighed); `count` is every match.
local C = { id = {}, suf = {}, tier = {}, heap = {}, group = {}, order = {}, n = 0, count = 0,
    limit = 0 }

-- Read through StoredBound when used, so AppData.lua and a test can move a bound.
local function bound(value, shipped)
    if type(BBB.StoredBound) ~= "function" then return shipped end
    return BBB.StoredBound(value, shipped)
end

local function call(object, method, ...)
    if type(object) ~= "table" or type(object[method]) ~= "function" then return false end
    return pcall(object[method], object, ...)
end

-- One of the gear table's readers (ItemSuffixes.lua), or nil away from WoW Forever.
local function suffixes(name, ...)
    local fn = BBB[name]
    if type(fn) ~= "function" then return nil end
    local ok, a, b, c = pcall(fn, BBB, ...)
    if not ok then return nil end
    return a, b, c
end

-- ── Client reads (no request but the one load the job asks) ────────────────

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

-- The client's cached name for an item, or nil. Where the client can say an item is not
-- cached, an uncached item is not asked by name, which would load it unbounded.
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

-- "versions" (a green the table gives variants), "plain" (gear with one), "pet" (a pet
-- or the cage: never watched) or "item"; once per id per visit.
function X.kindOf(id)
    local kind = X.kind[id]
    if kind ~= nil then return kind end
    kind = suffixes("ItemVersionKind", id)
    if kind ~= "versions" and kind ~= "plain" and kind ~= "pet" then kind = "item" end
    X.kind[id] = kind
    return kind
end

-- ── The index ───────────────────────────────────────────────────────────────

function X.reset()
    X.name, X.fold, X.order, X.known = {}, {}, {}, {}
    X.reads, X.waits, X.queued = { head = 1, tail = 0 }, { head = 1, tail = 0 }, {}
    X.asked, X.tries, X.failed, X.kind, X.refused = {}, {}, {}, {}, {}
    X.inFlight, X.gen, X.seeds, X.pricedSeeded = 0, 0, 0, false
    X.ids, X.scratch = {}, {}
    -- The gear table's items: learned where cached, asked only once a query reaches a
    -- variant's own words (F.reachesVariant), so an ordinary name costs the client no load
    -- of them.
    X.suffixSeeded, X.tableOnly, X.tableSkipped, X.tableAsk = false, {}, {}, false
    -- Each variant's folded name and its part of a full name, and every variant, once.
    X.sfold, X.suffixList = {}, nil
    -- A variant row's name: the game's (`vname`) once answered, else composed (`vcomp`).
    X.vname, X.vtail, X.vcomp, X.vctail = {}, {}, {}, {}
    X.vtries, X.vreadAt, X.vwait = {}, {}, {}
    X.variantWords = {}
end
X.reset()
X.finders = setmetatable({}, { __mode = "k" })

-- The game's typographic apostrophe reads as the one a player types.
local CURLY_APOSTROPHE = "\226\128\153"

function X.foldText(text)
    if type(BBB.WatchPhraseFold) == "function" then
        local ok, folded = pcall(BBB.WatchPhraseFold, BBB, text)
        if ok and type(folded) == "string" then return folded end
    end
    local folded
    if type(UI.FoldText) == "function" then folded = UI.FoldText(text) else folded = string.lower(text) end
    if find(folded, CURLY_APOSTROPHE, 1, true) then
        folded = folded:gsub(CURLY_APOSTROPHE, "'")
    end
    return folded
end

-- Where a variant's name stands in a full name (true: before the base name) and what
-- joins the two, as the gear table's reader says for the game's locale.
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

-- Every variant the table names, ascending, once a visit.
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
    X.name[id] = name
    X.fold[id] = X.foldText(name)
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

-- Two queues: ids not read yet, and ids read uncached that wait for room to be asked,
-- so a cached name behind an uncached one is never held up by the ask bounds.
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

-- An id waiting, with the name a source already knows for it. An id already learned,
-- waiting or asked is not queued twice; one that failed comes back only with a name. An
-- id only the gear table names is marked so (`fromTable`); any other source lifts it.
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

-- The job's work: names to read, or variant rows on screen waiting for the game's name.
function X.working()
    return X.loading() or next(X.vwait) ~= nil
end

function X.seedList(list)
    if type(list) ~= "table" or type(list.lines) ~= "table" then return end
    for _, line in ipairs(list.lines) do
        if type(line) == "table" then X.enqueue(line.itemId) end
    end
end

-- The enumerator binds its count alone: which sources are open is no business of a
-- list of names.
function X.priced(ids)
    local n = BBB:PricedItemIds(ids)
    return n
end

-- Every source but the held prices and the gear table on every activation, those once a
-- visit. A source that is absent or raises adds nothing. The held prices are a source
-- only for a finder whose `heldPrices` is not false (F.heldPrices).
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
    if not X.pricedSeeded and F.heldPrices(finder) then
        X.pricedSeeded = true
        local ok, n = pcall(X.priced, X.ids)
        for i = 1, (ok and tonumber(n)) or 0 do X.enqueue(X.ids[i]) end
    end
    if not X.suffixSeeded then
        X.suffixSeeded = true
        for i = 1, tonumber((suffixes("ItemSuffixItemIds", X.ids))) or 0 do
            X.enqueue(X.ids[i], nil, true)
        end
    end
    for i = #X.ids, 1, -1 do X.ids[i] = nil end
end

-- A query named a variant: the table's items the client had not cached are asked now,
-- in the job's bounded turns, once a visit.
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

-- The item events are heard only while an ask is out.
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

-- The frame's OnUpdate is set only while a box is in use and there is work.
function X.drive()
    local work = X.frame ~= nil and X.working() and X.anyInUse()
    if work == (X.driving == true) then return end
    X.driving = work
    call(X.frame, "SetScript", "OnUpdate", work and X.turn or nil)
end

-- An id already asked is not asked again: its answer, or X.expire, settles the one ask.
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

-- An ask unanswered past the timeout is asked once more, then failed for the visit.
function X.expire(now)
    local timeout = bound(BBB.WATCH_FINDER_TIMEOUT_SECONDS, 10)
    for id, at in pairs(X.asked) do
        if now - at >= timeout then
            X.settleAsk(id)
            if (X.tries[id] or 0) >= 2 then X.failed[id] = true else X.push(X.waits, id) end
        end
    end
end

-- Every ask let go, its id back in the queue for the next activation.
function X.dropAsks()
    for id in pairs(X.asked) do
        X.asked[id] = nil
        X.tries[id] = math.max(0, (X.tries[id] or 1) - 1)
        X.push(X.waits, id)
    end
    X.inFlight = 0
    X.listen(false)
end

-- One id: its name learned where a source or the cache holds it, else asked where the
-- bounds leave room, else left waiting. An id only the gear table names is not asked
-- until a query names a variant. Answers whether it was asked.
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

-- A query standing while names arrive runs again at most once a resort interval, and
-- once more when nothing is left to read.
function X.settle(now)
    local resort = bound(BBB.WATCH_FINDER_RESORT_SECONDS, 1)
    local loading = X.loading()
    for finder in pairs(X.finders) do
        local state = finder._state
        if state == "id_loading" and X.failed[finder._idQuery] then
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
function X.release(keepTyped)
    X.listen(false)
    if X.driving then
        X.driving = false
        call(X.frame, "SetScript", "OnUpdate", nil)
    end
    X.reset()
    for finder in pairs(X.finders) do
        if keepTyped and finder._opts.releaseHidden ~= true and finder:Typed() then
            finder._idQuery, finder._gen = nil, nil
            F.show(finder, "loading", 0)
        else
            finder:Clear()
        end
    end
    C.id, C.suf, C.tier, C.heap, C.group, C.order = {}, {}, {}, {}, {}, {}
    C.n, C.count, C.by, C.byQuery = 0, 0, nil, nil
end

-- A box built with `releaseHidden` and on screen: another surface's than the house's.
function X.keptOpen(finder)
    return finder._opts.releaseHidden == true and F.visible(finder)
end

-- The house closed: every finder but one on screen elsewhere is cleared, and the names go
-- unless such a finder still reads them (its own going from sight lets them go then).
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

-- A box built with `releaseHidden` gone from sight: with no finder left on screen, the
-- names go now rather than at the next close of a house it may never have been at. A
-- query typed at the house stays unless the house is known closed: its close clears it
-- (X.houseClosed), and the scanner's read, where it is wired, says so sooner.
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
    X.release(open ~= false)
end

-- ── A variant row's name: the game's, read only for a row on screen ─────────

-- The game's full name for the variant, kept once it answers. A read that answers nothing
-- or the base name is never taken as "no such item": the row waits and is read again.
function X.readVersion(id, s, key)
    local name, fromGame, tail = suffixes("ItemVersionName", id, s)
    if fromGame ~= true or type(name) ~= "string" or name == "" then return false end
    X.vname[key], X.vtail[key], X.vwait[key] = name, tail, nil
    return true
end

-- The name a variant row draws, and its tail kept whole: the game's where it answered,
-- else the base name and the variant's shipped name, while the game is asked again.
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

-- On the job's turn: each variant row on screen still waiting is read again once its last
-- read is a retry interval old, up to its tries; a row out of sight is not read.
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
    -- What no screen shows any more waits for nothing: scrolling it back reads it again.
    for key in pairs(X.vwait) do
        if not F.onScreen(key) then X.vwait[key], X.vtries[key] = nil, nil end
    end
end

-- ── Matching ────────────────────────────────────────────────────────────────

local function trim(text)
    return match(text, "^%s*(.-)%s*$") or ""
end

-- A byte a word starts after: a space, a hyphen, an apostrophe or a parenthesis.
local function boundary(b) return b == 32 or b == 45 or b == 39 or b == 40 end

-- 1 the name is the query, 2 it begins with it, 3 a word in it does, 4 anywhere else.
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

-- Whether `text` ends with `tail` (no string is made).
local function endsWith(text, tail)
    local n = #tail
    return n <= #text and find(text, tail, #text - n + 1, true) ~= nil
end

-- The query's own pieces, made once per query: the query less a closing space, its count
-- of letters, and where the join of base name and variant could fall in it, the part
-- before and the part after: at each space where a space joins them, else (Chinese, with
-- nothing between) at each character.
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

-- How the query matches inside a variant's name alone, by its tier in the full name, or
-- false: computed once per query for each variant.
function F.inSuffix(Q, s)
    local tier = Q.stamp[s]
    if tier ~= nil then return tier end
    tier = false
    local sf = X.suffixFold(s)
    if sf then
        local q = Q.q
        if Q.first then
            -- The variant leads the name: a match at its start begins the name.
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

-- The splits of the query whose variant half fits variant `s` (its end where the variant
-- leads, else its start), or false: once per query for each variant.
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

-- How the query spans the join of base name `f` and variant `s` (rule 3), by tier, or
-- nil: the part before the join ends the first half, the part after begins the second.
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

-- A variant's tier by its own name or across the join, or nil (rules 2 and 3).
function F.ownTier(Q, f, s)
    local tier = F.inSuffix(Q, s) or nil
    local span = F.spans(Q, f, s)
    if span ~= nil and (tier == nil or span < tier) then tier = span end
    return tier
end

-- Whether the query reaches a variant's own words: three letters or more at the start of
-- a word of a variant's name, or a span across the join. Two letters inside a variant's
-- name ("li" in "of healing") do not: an ordinary name asks for no load of the table's.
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

-- Kept rows in the heap: a parent orders after its children.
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

-- A new gathering of at most `limit` rows.
function F.gather(limit)
    C.n, C.count, C.limit = 0, 0, math.max(1, limit)
end

-- One match: item `id`, variant `s` (0: the item itself, -1: the item as one row of its
-- variants), at `tier`. Counted always; kept while the bound has room, else in place of
-- the worst kept row where it orders before it.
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

-- The order: the tier, then a pet after everything else, then the base name's bytes, then
-- the variant's (the item's own row first), then the id, then the variant. Names and ids
-- alone decide it, so rows do not move while names load.
function F.before(a, b)
    local ta, tb = C.tier[a], C.tier[b]
    if ta ~= tb then return ta < tb end
    local ia, ib = C.id[a], C.id[b]
    local pa, pb = X.kindOf(ia) == "pet", X.kindOf(ib) == "pet"
    if pa ~= pb then return pb end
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

-- Every variant of `id` as a row at `tier`.
local function addVariants(id, tier)
    local list = X.scratch
    for j = 1, tonumber((suffixes("ItemSuffixList", id, list))) or 0 do add(id, list[j], tier) end
end

-- The matches of a name query, the best up to the bound kept and ordered, and how many
-- matched in all; the ids that matched anything (`finder._matches`) narrow the next,
-- longer query. The same query over the same names is not walked again.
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
    -- A finder of one row an item reads a green as any other item.
    local variants = finder._opts.byItem ~= true
    -- First the greens their base name matches: one of them lists every variant, two or
    -- more one row an item (a variant only where the query reaches its own name).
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
    F.gather(bound(BBB.WATCH_FINDER_MATCHES, 200))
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

-- The kept rows ordered; answers how many matched in all.
function F.ordered()
    local order = C.order
    for i = 1, C.n do order[i] = C.heap[i] end
    for i = #order, C.n + 1, -1 do order[i] = nil end
    table.sort(order, F.before)
    C.by, C.byQuery = nil, nil
    return C.count
end

-- The item number a query names: digits alone, or an item site's address or an item
-- string pasted in.
function F.queryId(q, raw)
    local digits = match(q, "^%d+$") or match(raw, "item=(%d+)") or match(raw, "item:(%d+)")
    return X.validId(digits)
end

-- A run no input caused (names arriving, an item's data, a refused pick): the list stays
-- where the player scrolled it.
function F.rerun(finder)
    finder._still = true
    local ok, err = pcall(F.run, finder)
    finder._still = nil
    if not ok then error(err, 0) end
end

function F.run(finder)
    finder._ranAt, finder._gen = X.now(), X.gen
    finder._capped = false
    if finder._pinned ~= nil then return F.runPinned(finder) end
    local raw = finder.box:GetContents()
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

-- One item's whole set of rows: its variants for a green, else the item itself.
function F.itemRows(id, finder)
    F.gather(bound(BBB.WATCH_FINDER_MATCHES, 200))
    if F.kind(finder, id) == "versions" then addVariants(id, 1) else add(id, 0, 1) end
    return F.ordered()
end

-- An item's kind for this finder: one of one row an item (`byItem`) reads every piece of
-- gear as an item.
function F.kind(finder, id)
    local kind = X.kindOf(id)
    if finder._opts.byItem == true and (kind == "versions" or kind == "plain") then return "item" end
    return kind
end

-- A green the player picked as one row, or named by a link of no variant: its variants.
function F.runPinned(finder)
    local id = finder._pinned
    if X.name[id] == nil then return F.show(finder, "none", 0) end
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
    F.gather(1)
    add(id, 0, 1)
    return F.show(finder, "id_loading", F.ordered())
end

-- ── The results ─────────────────────────────────────────────────────────────

local BADGE = {
    listed = { "muted", function() return label("SHOP_WATCH_FIND_LISTED", "On the list") end },
    cannot = { "warn", function() return label("SHOP_STATUS_WATCH_CANNOT", "Can't watch") end },
    full = { "muted", function() return label("SHOP_WATCH_FIND_FULL", "List full") end },
    add = { "info", function() return label("SHOP_WATCH_FIND_ADD", "Add") end },
    -- Measured at the most variants an item rolls.
    variants = { "info", function()
        return BBB.FormatLabel("SHOP_WATCH_FIND_VARIANTS", "%d variants", 41)
    end },
}

-- A group row's word for `n` variants, one resolver per count a visit.
function X.variantWord(n)
    local fn = X.variantWords[n]
    if fn == nil then
        fn = function() return BBB.FormatLabel("SHOP_WATCH_FIND_VARIANTS", "%d variants", n) end
        X.variantWords[n] = fn
    end
    return fn
end

-- A row's key: the item id for an item or a piece of gear with one variant, "<id>:<s>"
-- for a variant, "g:<id>" for a green shown as one row.
function F.key(id, s)
    if s == nil or s == 0 then return id end
    if s < 0 then return "g:" .. id end
    return id .. ":" .. s
end

-- A key's item, its variant (nil for an item row) and whether it is a group row.
function F.parseKey(key)
    if type(key) == "number" then return key, nil, false end
    if type(key) ~= "string" then return nil end
    local group = match(key, "^g:(%d+)$")
    if group ~= nil then return tonumber(group), nil, true end
    local id, s = match(key, "^(%d+):(%d+)$")
    return tonumber(id), tonumber(s), false
end

-- The watch list's identities ("<id>" for a line naming no variant, "<id>:<s>" for one
-- that does) and how many lines it holds, read once per refill.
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

-- A row's word: the group's count of variants, else on the list, can't watch, list full
-- or add. A plain piece of gear is listed under its one variant, 0.
function F.word(key, id, s, listed, full)
    if s ~= nil and s < 0 then return "variants" end
    local identity = key
    if s == nil and X.kindOf(id) == "plain" then identity = id .. ":0" end
    if listed[identity] then return "listed" end
    if X.kindOf(id) == "pet" or X.refused[key] then return "cannot" end
    if full then return "full" end
    return "add"
end

-- The state, and the first `n` ordered matches it shows, up to the bound. Names arriving
-- re-sort the rows with no input, so the highlight stays on its row while that row is
-- still shown, and the row first in sight stays first where it is still held; only input
-- scrolls. The highlight starts on the first row after a keystroke (F.onQuery lets it go).
function F.show(finder, state, n)
    finder._state = state
    n = math.min(n or 0, bound(BBB.WATCH_FINDER_MATCHES, 200), C.n)
    local rows = finder._rows
    local held = finder._highlight ~= nil and rows.id[finder._highlight] or nil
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
    end
    for i = n + 1, #rows.id do
        rows.id[i], rows.item[i], rows.suffix[i], rows.name[i] = nil, nil, nil, nil
        rows.quality[i], rows.word[i], rows.count[i] = nil, nil, nil
    end
    finder._n = n
    local view = finder.list
    if view ~= nil then
        -- A host that places the list shows and hides it in the layout that places it;
        -- shown here it would stand for a frame where it was built.
        if not finder._opts.hostPlaces then call(view, state == "idle" and "Hide" or "Show") end
        local at, topAt = n > 0 and 1 or nil, nil
        for i = 1, n do
            if rows.id[i] == held then at = i end
            if top ~= nil and rows.id[i] == top then topAt = i end
        end
        -- Refreshed first: the list bounds a scroll by the count it last read.
        call(view, "Refresh")
        if topAt ~= nil then
            local ok, first = call(view, "VisibleRange")
            if not ok or first ~= topAt then call(view, "ScrollTo", topAt) end
        end
        F.highlight(finder, at, still)
    end
    F.notify(finder)
end

-- Whether any finder shows the row `key` on screen.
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

-- The highlighted row (Enter picks it), shown as the list's selection, and scrolled into
-- sight unless `still`.
function F.highlight(finder, index, still)
    finder._highlight = index
    local list = finder.list
    if list == nil then return end
    finder._mirror = true
    call(list, "SetSelection", index and { finder._rows.id[index] } or {})
    finder._mirror = false
    if index == nil or still then return end
    local ok, first, last = call(list, "VisibleRange")
    if ok and type(first) == "number" and type(last) == "number"
        and (index < first or index > last) then
        call(list, "ScrollTo", index)
    end
end

function F.step(finder, delta)
    local n = finder._n or 0
    if n == 0 then return end
    F.highlight(finder, math.max(1, math.min(n, (finder._highlight or 0) + delta)))
end

-- The row the player clicked: the new selection, or the highlighted row the click let go.
function F.onRow(finder, list)
    if finder._mirror then return end
    local ok, selection = call(list, "Selection")
    local key = ok and type(selection) == "table" and selection[1] or nil
    if key == nil and finder._highlight ~= nil then key = finder._rows.id[finder._highlight] end
    if key ~= nil then F.pick(finder, key) end
end

-- A green as its variants: its base name in the box, the rows its variants, the first
-- highlighted. The next keystroke goes back to matching the box's text.
function F.pin(finder, id)
    finder._pinned = id
    local name = X.name[id]
    if name ~= nil then
        finder._pinText = name
        if finder.box:GetContents() ~= name then finder.box:SetContents(name) end
    end
    finder._highlight = nil
    F.run(finder)
end

-- The pick goes to the surface, whose add is the authority: on an add, or a refusal
-- because the list is fixed while Watch runs (its box then out of sight), the finder
-- clears itself and answers true; a refusal that Watch cannot take the row is remembered.
-- A group row adds nothing: it lists that item's variants.
function F.pick(finder, key, link)
    local onPick = finder._opts.onPick
    if type(onPick) ~= "function" then return false end
    local id, s, group = F.parseKey(key)
    if id == nil then return false end
    if group then
        F.pin(finder, id)
        return false
    end
    if s == nil and F.kind(finder, id) == "plain" then s = 0 end
    local ok, added, code = pcall(onPick, id, link, s)
    if ok and (added or code == "fixed") then
        finder:Clear()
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
    local at = finder._highlight
    if at == nil or finder._state == "idle" then return end
    local key = finder._rows.id[at]
    if key ~= nil then F.pick(finder, key) end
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
-- answers for the item, and nothing stays in a box the player cannot clear.
function F.onLink(finder, id, link, name)
    id = X.validId(id)
    if id == nil then return end
    -- A finder of one row an item takes any link of the item as the item.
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
    if F.pick(finder, key, link) then return end
    -- Refused (words on the surface's line): a green shows its variants, anything else
    -- its own row under its name.
    if green and variants and X.name[id] ~= nil then return F.pin(finder, id) end
    if name ~= nil and finder.box:GetContents() ~= name then finder.box:SetContents(name) end
    finder._highlight = nil
    F.run(finder)
end

function F.onQuery(finder)
    finder._highlight = nil
    local raw = finder.box:GetContents()
    if finder._pinned ~= nil and raw ~= finder._pinText then finder._pinned = nil end
    local linked = tonumber(match(raw, "|Hitem:(%d+)"))
    if linked ~= nil then return F.onLink(finder, linked, raw, nil) end
    if not finder._active and finder:Typed() then F.activate(finder) end
    F.run(finder)
    if not F.inUse(finder) then F.idle(finder) end
end

-- ── In use, and idle ────────────────────────────────────────────────────────

-- A client without the read counts the box as seen.
function F.visible(finder)
    local ok, visible = call(finder.box, "IsVisible")
    return not ok or visible == true
end

-- A box the player cannot see is not in use, whatever it holds.
function F.inUse(finder)
    return F.visible(finder) and (finder:Focused() or finder:Typed())
end

function F.activate(finder)
    finder._active = true
    if X.ensureFrame() == nil then return end
    X.seed(finder)
    X.drive()
end

-- Whether the held prices' ids are a source of names for this finder: `heldPrices`
-- false, or a function answering false, keeps them out (and the index to its other
-- sources). Asked at each seed.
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

-- Under F.emptyWords' sentence that nothing matched, what to do instead, in the view's
-- next-step row; nothing under its other two.
function F.emptyNext(finder)
    if finder._state == "loading" or finder._state == "no_id" then return nil end
    return label("SHOP_WATCH_FIND_NONE_NEXT", "Shift-click the item or type its item number.")
end

-- The ways an item goes in the box, on the box's hover.
function F.boxHint()
    return label("SHOP_WATCH_FIND_HINT", "Type any part of a name, such as \"of the Bear\", or an"
        .. " item number, or shift-click or drag an item here.")
end

-- ── The finder ──────────────────────────────────────────────────────────────

local COLUMNS = {
    { key = "item", cell = "item", titleId = "ITEM", flex = true, min = 104, sortable = false },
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

-- A finder with no badges (`badges = false`): the item alone.
local ITEM_ONLY = { COLUMNS[1] }

local METHODS = {}

function METHODS:Showing() return self._state ~= "idle" end
function METHODS:State() return self._state end
function METHODS:Capped() return self._capped == true and self._state == "results" end
function METHODS:Loading() return X.loading() end

function METHODS:Focused()
    local ok, focused = call(self.box, "HasFocus")
    return ok and focused == true
end

function METHODS:Typed()
    return match(self.box:GetContents(), "%S") ~= nil
end

function METHODS:Clear()
    self._pinned, self._pinText = nil, nil
    self.box:SetContents("")
    call(self.box, "ClearFocus")
    self._idQuery, self._lastQuery, self._matches = nil, nil, nil
    F.show(self, "idle", 0)
    F.idle(self)
end

function F.provider(finder)
    local rows = finder._rows
    local columns = finder._opts.badges == false and ITEM_ONLY or COLUMNS
    local provider = { columns = columns, cache = UI.RowCache(columns) }
    function provider:count() return finder._n or 0 end
    function provider:idFor(index) return rows.id[index] end
    function provider:bind(row, index)
        local cells = row.cells
        local key = rows.id[index]
        if type(cells) ~= "table" or key == nil then return end
        local id, s = rows.item[index], rows.suffix[index]
        if cells.item ~= nil and type(cells.item.BindItem) == "function" then
            if s ~= nil then
                local name, tail = X.versionName(id, s, key)
                cells.item:BindItem(id, name, rows.quality[index],
                    suffixes("ItemVersionString", id, s), tail)
            else
                cells.item:BindItem(id, rows.name[index], rows.quality[index])
            end
        end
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

--- UI.WatchFinder(parent, opts) -> finder | nil. opts: height (the box's), listParent
--- (where the results list is built), listWidth, hostPlaces (the caller places, shows and
--- hides the results list as Showing() says), onPick(itemId, link, suffix) -> added, code
--- (`suffix`: a variant row's, 0 for a piece of gear with one, nil for anything else),
--- onChange() when Showing(), State(), Capped() or Loading() changed. For another surface
--- than Watch's: placeholder (the box's words, a resolver) and hint (its hover's), badges
--- = false (no word on a row, and no watch list read for one), byItem = true (a piece of
--- gear is one row, picked with no suffix), heldPrices (false, or a function answering
--- false: the held prices' ids are not a source of names) and releaseHidden = true (the
--- box gone from sight with no finder on screen lets every name go).
function UI.WatchFinder(parent, opts)
    if type(opts) ~= "table" or type(UI.SearchBox) ~= "function" or type(UI.List) ~= "function"
        or type(UI.RowCache) ~= "function" then
        return nil
    end
    local finder = setmetatable({ _opts = opts, _state = "idle", _n = 0,
        _rows = { id = {}, item = {}, suffix = {}, name = {}, quality = {}, word = {},
            count = {} } }, { __index = METHODS })
    finder.box = UI.SearchBox(parent, {
        height = opts.height, takesDrops = true,
        placeholderKey = "SHOP_WATCH_FIND_PLACEHOLDER",
        placeholderFallback = "Find an item to watch",
        onChange = function() F.onQuery(finder) end,
        onEnter = function() F.onEnter(finder) end,
        onLink = function(id, link, name) F.onLink(finder, id, link, name) end,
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
    end)
    call(box, "SetScript", "OnEscapePressed", function() finder:Clear() end)
    call(box, "HookScript", "OnArrowPressed", function(_, key)
        if key == "UP" then F.step(finder, -1) elseif key == "DOWN" then F.step(finder, 1) end
    end)
    X.finders[finder] = true
    finder._signature = "idle"
    return finder
end

-- Counts and switches only: no id and no name leaves through it.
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
