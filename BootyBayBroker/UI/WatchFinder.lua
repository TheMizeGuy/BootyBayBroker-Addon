-- UI/WatchFinder.lua — Watch's item finder (WoW Forever): the box on the Watch tab that
-- finds an item to add by a link, its number or a part of its name, and the list of what
-- it found. Names come only from what the addon already holds: the player's own lines,
-- the bags, the saved name index, and the ids it holds a price for, enumerated for their
-- names alone. It asks the auction house nothing, draws no figure, and its rows open no
-- item tooltip. Names are read in bounded turns on a frame of its own, only while the box
-- is in use, held for the auction-house visit and never stored.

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
BBB.WATCH_FINDER_RESULTS = BBB.WATCH_FINDER_RESULTS or 8
BBB.WATCH_FINDER_MIN_LETTERS = BBB.WATCH_FINDER_MIN_LETTERS or 2

local floor = math.floor
local find, byte, match = string.find, string.byte, string.match

local F = {}   -- one finder: its box, its query and its results
local X = {}   -- the visit's name index and the job that fills it

-- Read through StoredBound when used, so AppData.lua and a test can move a bound.
local function bound(value, shipped)
    if type(BBB.StoredBound) ~= "function" then return shipped end
    return BBB.StoredBound(value, shipped)
end

local function call(object, method, ...)
    if type(object) ~= "table" or type(object[method]) ~= "function" then return false end
    return pcall(object[method], object, ...)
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

-- Weapons, armor and battle pets: the classes the search cannot tell one version of from
-- another, read from the client's instant item data.
function X.gearClass(classID)
    local n = tonumber(classID)
    if n == nil then return false end
    local enum = type(_G.Enum) == "table" and _G.Enum.ItemClass or nil
    if type(enum) ~= "table" then enum = {} end
    return n == (tonumber(enum.Weapon) or 2) or n == (tonumber(enum.Armor) or 4)
        or n == (tonumber(enum.Battlepet) or 17)
end

-- "cannot" for an item Watch is certain it cannot watch (its class, or an id the search
-- refuses outright, the pet cage), else "ok"; once per id per visit. The house's own
-- verdict, asked at the pick, is the authority.
function X.kindOf(id)
    local kind = X.kind[id]
    if kind ~= nil then return kind end
    kind = "ok"
    local instant = itemApi("GetItemInfoInstant") or _G.GetItemInfoInstant
    if type(instant) == "function" then
        local ok, _, _, _, _, _, classID = pcall(instant, id)
        if ok and X.gearClass(classID) then kind = "cannot" end
    end
    if kind == "ok" and type(BBB.AHSearchIdentityRefusal) == "function" then
        local ok, allowed = pcall(BBB.AHSearchIdentityRefusal, BBB, { itemId = id })
        if ok and allowed == false then kind = "cannot" end
    end
    X.kind[id] = kind
    return kind
end

-- ── The index ───────────────────────────────────────────────────────────────

function X.reset()
    X.name, X.fold, X.order, X.known = {}, {}, {}, {}
    X.reads, X.waits, X.queued = { head = 1, tail = 0 }, { head = 1, tail = 0 }, {}
    X.asked, X.tries, X.failed, X.kind, X.refused = {}, {}, {}, {}, {}
    X.inFlight, X.gen, X.seeds, X.pricedSeeded = 0, 0, 0, false
    X.ids = {}
end
X.reset()
X.finders = setmetatable({}, { __mode = "k" })

function X.foldText(text)
    if type(UI.FoldText) == "function" then return UI.FoldText(text) end
    return string.lower(text)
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
-- waiting or asked is not queued twice; one that failed comes back only with a name.
function X.enqueue(id, name)
    id = X.validId(id)
    if id == nil or X.name[id] ~= nil then return end
    if type(name) == "string" and name ~= "" and X.known[id] == nil then X.known[id] = name end
    if X.queued[id] or X.asked[id] ~= nil then return end
    if X.failed[id] and X.known[id] == nil then return end
    X.push(X.reads, id)
end

function X.loading()
    return X.size(X.reads) > 0 or X.size(X.waits) > 0 or X.inFlight > 0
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

-- Every source but the held prices on every activation, those once a visit. A source
-- that is absent or raises adds nothing.
function X.seed()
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
    if not X.pricedSeeded then
        X.pricedSeeded = true
        local ok, n = pcall(X.priced, X.ids)
        for i = 1, (ok and tonumber(n)) or 0 do X.enqueue(X.ids[i]) end
    end
    for i = #X.ids, 1, -1 do X.ids[i] = nil end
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
    local work = X.frame ~= nil and X.loading() and X.anyInUse()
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
-- bounds leave room, else left waiting. Answers whether it was asked.
function X.read(id, now, canAsk)
    if X.name[id] ~= nil then return false end
    local failed = X.failed[id]
    local name = X.known[id] or (not failed and X.cachedName(id)) or nil
    if name ~= nil then
        X.learn(id, name)
        return false
    end
    if failed then return false end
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
    X.settle(now)
    X.drive()
end

function X.onEvent(_, event, first, loaded)
    if event == "AUCTION_HOUSE_CLOSED" then return X.release() end
    local id = tonumber(first)
    if id == nil then return end
    if X.settleAsk(id) then
        local name = loaded ~= false and X.cachedName(id) or nil
        if name ~= nil then X.learn(id, name) else X.failed[id] = true end
    end
    for finder in pairs(X.finders) do
        if finder._idQuery == id then F.run(finder) end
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
            F.run(finder)
        elseif state ~= "idle" and finder._idQuery == nil
            and (finder._gen ~= X.gen or (state == "loading" and not loading)) then
            if not loading or now - (finder._ranAt or 0) >= resort then F.run(finder) end
        end
        F.notify(finder)
    end
end

-- The house closed: the visit's names go, and the next visit seeds again.
function X.release()
    X.listen(false)
    if X.driving then
        X.driving = false
        call(X.frame, "SetScript", "OnUpdate", nil)
    end
    X.reset()
    for finder in pairs(X.finders) do finder:Clear() end
end

-- ── Matching ────────────────────────────────────────────────────────────────

local function trim(text)
    return match(text, "^%s*(.-)%s*$") or ""
end

-- 1 the name is the query, 2 it begins with it, 3 a word in it does, 4 anywhere else.
function F.tier(fold, q)
    if fold == q then return 1 end
    local at = find(fold, q, 1, true)
    if at == 1 then return 2 end
    while at do
        local before = byte(fold, at - 1)
        if before == 32 or before == 45 or before == 39 or before == 40 then return 3 end
        at = find(fold, q, at + 1, true)
    end
    return 4
end

-- The order: the tier, then an item the finder would offer before one it would not, then
-- the name's bytes, then the id. Names and ids alone decide it.
function F.before(a, b, tiers)
    local ta, tb = tiers[a], tiers[b]
    if ta ~= tb then return ta < tb end
    local ka, kb = X.kindOf(a) == "cannot", X.kindOf(b) == "cannot"
    if ka ~= kb then return kb end
    local fa, fb = X.fold[a], X.fold[b]
    if fa ~= fb then return fa < fb end
    return a < b
end

function F.runName(finder, q)
    local source = X.order
    local last = finder._lastQuery
    if last ~= nil and finder._lastGen == X.gen and #q > #last and q:sub(1, #last) == last then
        source = finder._matches
    end
    local matches, tiers, top = {}, {}, {}
    local keep = bound(BBB.WATCH_FINDER_RESULTS, 8)
    local fold = X.fold
    for i = 1, #source do
        local id = source[i]
        local f = fold[id]
        if f ~= nil and find(f, q, 1, true) then
            matches[#matches + 1] = id
            tiers[id] = F.tier(f, q)
            local at = #top + 1
            while at > 1 and F.before(id, top[at - 1], tiers) do at = at - 1 end
            if at <= keep then
                table.insert(top, at, id)
                if #top > keep then top[#top] = nil end
            end
        end
    end
    finder._lastQuery, finder._lastGen, finder._matches = q, X.gen, matches
    finder._capped = #matches > keep
    return top
end

-- The item number a query names: digits alone, or an item site's address or an item
-- string pasted in.
function F.queryId(q, raw)
    local digits = match(q, "^%d+$") or match(raw, "item=(%d+)") or match(raw, "item:(%d+)")
    return X.validId(digits)
end

function F.run(finder)
    finder._ranAt, finder._gen = X.now(), X.gen
    local raw = finder.box:GetContents()
    local q = trim(finder.box:Query())
    local inner = match(q, '^"(.*)"$') or match(q, "^\194\171(.*)\194\187$")
    if inner ~= nil then q = trim(inner) end
    finder._capped = false
    local id = F.queryId(q, raw)
    if id ~= nil then
        finder._lastQuery, finder._matches = nil, nil
        return F.runId(finder, id)
    end
    finder._idQuery = nil
    local _, letters = q:gsub("[^\128-\191]", "")
    if letters < bound(BBB.WATCH_FINDER_MIN_LETTERS, 2) then
        finder._lastQuery, finder._matches = nil, nil
        return F.show(finder, "idle", nil)
    end
    local top = F.runName(finder, X.foldText(q))
    if #top > 0 then return F.show(finder, "results", top) end
    return F.show(finder, X.loading() and "loading" or "none", nil)
end

function F.runId(finder, id)
    finder._idQuery = id
    local name = X.name[id] or X.cachedName(id)
    if name ~= nil then
        X.learn(id, name)
        return F.show(finder, "results", { id })
    end
    local exists = itemApi("DoesItemExistByID")
    if exists ~= nil then
        local ok, real = pcall(exists, id)
        if ok and real == false then return F.show(finder, "no_id", nil) end
    end
    if X.failed[id] then return F.show(finder, "no_id", nil) end
    if X.asked[id] == nil and X.ensureFrame() ~= nil then X.ask(id, X.now()) end
    if X.failed[id] then return F.show(finder, "no_id", nil) end
    X.drive()
    return F.show(finder, "id_loading", { id })
end

-- ── The results ─────────────────────────────────────────────────────────────

local BADGE = {
    listed = { "muted", function() return label("SHOP_WATCH_FIND_LISTED", "On the list") end },
    cannot = { "warn", function() return label("SHOP_STATUS_WATCH_CANNOT", "Can't watch") end },
    full = { "muted", function() return label("SHOP_WATCH_FIND_FULL", "List full") end },
    add = { "info", function() return label("SHOP_WATCH_FIND_ADD", "Add") end },
}

-- The watch list's item ids and how many lines it holds, read once per refill.
function F.watchList()
    local ids, lines = {}, 0
    if type(BBB.ShoppingLocalWatchList) ~= "function" then return ids, lines end
    local ok, list = pcall(BBB.ShoppingLocalWatchList, BBB)
    if not ok or type(list) ~= "table" or type(list.lines) ~= "table" then return ids, lines end
    for _, line in ipairs(list.lines) do
        if type(line) == "table" then
            lines = lines + 1
            local id = tonumber(line.itemId)
            if id ~= nil then ids[id] = true end
        end
    end
    return ids, lines
end

function F.word(id, listed, full)
    if listed[id] then return "listed" end
    if X.kindOf(id) == "cannot" or X.refused[id] then return "cannot" end
    if full then return "full" end
    return "add"
end

-- The state, and the rows it carries (`ids`, or none). Names arriving re-sort the rows
-- with no input, so the highlight stays on its item while that item is still shown; it
-- starts on the first row after a keystroke (F.onQuery lets it go).
function F.show(finder, state, ids)
    finder._state = state
    local rows, n = finder._rows, ids and #ids or 0
    local held = finder._highlight ~= nil and rows.id[finder._highlight] or nil
    local listed, lines = {}, 0
    if n > 0 then listed, lines = F.watchList() end
    local full = lines >= bound(BBB.AHW_MAX_LINES, 10)
    for i = 1, n do
        local id = ids[i]
        rows.id[i], rows.name[i], rows.quality[i] = id, X.name[id], X.quality(id)
        rows.word[i] = F.word(id, listed, full)
    end
    for i = n + 1, #rows.id do
        rows.id[i], rows.name[i], rows.quality[i], rows.word[i] = nil, nil, nil, nil
    end
    finder._n = n
    local list = finder.list
    if list ~= nil then
        -- A host that places the list shows and hides it in the layout that places it;
        -- shown here it would stand for a frame where it was built.
        if not finder._opts.hostPlaces then call(list, state == "idle" and "Hide" or "Show") end
        call(list, "Refresh")
        local at = n > 0 and 1 or nil
        for i = 1, n do
            if rows.id[i] == held then at = i end
        end
        F.highlight(finder, at)
    end
    F.notify(finder)
end

-- The highlighted row (Enter picks it), shown as the list's selection.
function F.highlight(finder, index)
    finder._highlight = index
    local list = finder.list
    if list == nil then return end
    finder._mirror = true
    call(list, "SetSelection", index and { finder._rows.id[index] } or {})
    finder._mirror = false
    if index == nil then return end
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
    local id = ok and type(selection) == "table" and selection[1] or nil
    if id == nil and finder._highlight ~= nil then id = finder._rows.id[finder._highlight] end
    if id ~= nil then F.pick(finder, id) end
end

-- The pick goes to the surface, whose add is the authority: on an add, or a refusal
-- because the list is fixed while Watch runs (its box then out of sight), the finder
-- clears itself and answers true; a refusal that the search cannot tell versions apart
-- is remembered.
function F.pick(finder, id, link)
    local onPick = finder._opts.onPick
    if type(onPick) ~= "function" then return false end
    local ok, added, code = pcall(onPick, id, link)
    if ok and (added or code == "fixed") then
        finder:Clear()
        return true
    end
    if ok and code == "ambiguous" then X.refused[id] = true end
    if finder._state ~= "idle" then
        local at = finder._highlight
        for i = 1, finder._n or 0 do
            if finder._rows.id[i] == id then at = i end
        end
        F.run(finder)
        if at ~= nil and at <= (finder._n or 0) then F.highlight(finder, at) end
    end
    return false
end

function F.onEnter(finder)
    local at = finder._highlight
    if at == nil or finder._state == "idle" then return end
    local id = finder._rows.id[at]
    if id ~= nil then F.pick(finder, id) end
end

local function linkName(link)
    local name = type(link) == "string" and match(link, "|h%[(.-)%]|h") or nil
    if name == nil then return nil end
    return trim((name:gsub("|A.-|a", ""):gsub("|T.-|t", "")))
end

-- A shift-clicked or dragged link (the box already shows its name), or one pasted in. A
-- drag released over the watch list reaches the box out of sight too: the surface still
-- answers for the item, and nothing stays in a box the player cannot clear.
function F.onLink(finder, id, link, name)
    id = X.validId(id)
    if id == nil then return end
    if not F.visible(finder) then
        if not F.pick(finder, id, link) then finder:Clear() end
        return
    end
    if not finder._active then F.activate(finder) end
    name = name or linkName(link)
    if type(name) == "string" and name ~= "" then X.learn(id, name) end
    if F.pick(finder, id, link) then return end
    if type(name) == "string" and name ~= "" and finder.box:GetContents() ~= name then
        finder.box:SetContents(name)
    end
    finder._highlight = nil
    F.run(finder)
end

function F.onQuery(finder)
    finder._highlight = nil
    local raw = finder.box:GetContents()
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
    X.seed()
    X.drive()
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

-- The ways an item goes in the box and how many Watch takes, on the box's hover.
function F.boxHint()
    return label("SHOP_WATCH_FIND_HINT", "Type a name or an item number, or shift-click or drag"
        .. " an item here. Up to 10 items.")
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
    self.box:SetContents("")
    call(self.box, "ClearFocus")
    self._idQuery, self._lastQuery, self._matches = nil, nil, nil
    F.show(self, "idle", nil)
    F.idle(self)
end

function F.provider(finder)
    local rows = finder._rows
    local provider = { columns = COLUMNS, cache = UI.RowCache(COLUMNS) }
    function provider:count() return finder._n or 0 end
    function provider:idFor(index) return rows.id[index] end
    function provider:bind(row, index)
        local cells = row.cells
        local id = rows.id[index]
        if type(cells) ~= "table" or id == nil then return end
        if cells.item ~= nil and type(cells.item.BindItem) == "function" then
            cells.item:BindItem(id, rows.name[index], rows.quality[index])
        end
        if cells.verdict ~= nil and type(cells.verdict.SetState) == "function" then
            local badge = BADGE[rows.word[index]] or BADGE.add
            cells.verdict:SetState(badge[1], badge[2])
        end
    end
    return provider
end

--- UI.WatchFinder(parent, opts) -> finder | nil. opts: height (the box's), listParent
--- (where the results list is built), listWidth, hostPlaces (the caller places, shows and
--- hides the results list as Showing() says), onPick(itemId, link) -> added, code,
--- onChange() when Showing(), State(), Capped() or Loading() changed.
function UI.WatchFinder(parent, opts)
    if type(opts) ~= "table" or type(UI.SearchBox) ~= "function" or type(UI.List) ~= "function"
        or type(UI.RowCache) ~= "function" then
        return nil
    end
    local finder = setmetatable({ _opts = opts, _state = "idle", _n = 0,
        _rows = { id = {}, name = {}, quality = {}, word = {} } }, { __index = METHODS })
    finder.box = UI.SearchBox(parent, {
        height = opts.height, takesDrops = true,
        placeholderKey = "SHOP_WATCH_FIND_PLACEHOLDER",
        placeholderFallback = "Find an item to watch",
        onChange = function() F.onQuery(finder) end,
        onEnter = function() F.onEnter(finder) end,
        onLink = function(id, link, name) F.onLink(finder, id, link, name) end,
    })
    if finder.box == nil then return nil end
    if type(UI.AttachTooltip) == "function" then
        UI.AttachTooltip(finder.box, { bodyFn = F.boxHint })
    end
    local listParent = opts.listParent or parent
    local rowPitch = tonumber(UI.SHOPPING_LIST_ROW_HEIGHT) or 20
    finder.list = UI.List(listParent, {
        emptyState = { becauseResolver = function() return F.emptyWords(finder) end,
            nextResolver = function() return F.emptyNext(finder) end },
        stateFill = true, headers = false, itemHover = false,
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
    call(box, "HookScript", "OnHide", function() F.idle(finder) end)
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
        local failed = 0
        for _ in pairs(X.failed) do failed = failed + 1 end
        return { indexed = #X.order, queued = X.size(X.reads) + X.size(X.waits),
            inFlight = X.inFlight,
            failed = failed, driving = X.driving == true, seeds = X.seeds }
    end
end
