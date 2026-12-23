-- BrowseWalk.lua — Scan now read page by page, Retail and WoW Forever: while the account's
-- fifteen-minute whole-market allowance is spent by something that refreshed nothing at this
-- market, the Scan tab's own press reads the house's browse list one page at a time. A browse
-- row is one cheapest unit an item key with no listings behind it, so what a walk reads is
-- kept in a store of its own (`global.pageScan`) that only the item tooltip reads
-- (BBB:PageScanPrice): no quote, value, post price or limit, mark or verdict can see it.
-- Four invariants:
--   (1) it starts only from the Scan tab's press (ReplicateScan.lua StartReplicateScan),
--       never from a typed command, an event or a timer;
--   (2) one page in flight, sent only from a fresh read of every hold, and never while a
--       money press is on offer anywhere the addon draws one;
--   (3) a browse call it did not send, a list that moved under it or its first dropped page
--       ends it, and it keeps nothing of that pass;
--   (4) never a scan: nothing of it reaches an export, the scan-fresh source, an upload, a
--       peer or the strip.
-- Its pages ride the coordinator's band W as browse requests, paced by its own count of
-- every sender's messages and never the coordinator's window.
local _, BBB = ...

-- The open house's kind and the Retail own scan's truth rule, from the scan files' hand-off
-- (ScanSeal.lua ends it after this file).
local shared = BBB._scanShared or {}

-- ── Tunables ────────────────────────────────────────────────────────────────

-- The walk's compiled kill switch.
BBB.AH_WALK_ENABLED = BBB.AH_WALK_ENABLED ~= false
-- A walk's bounds: pages answered, seconds from the press, item pairs kept.
BBB.AH_WALK_MAX_PAGES = BBB.AH_WALK_MAX_PAGES or 1000
BBB.AH_WALK_MAX_SECONDS = BBB.AH_WALK_MAX_SECONDS or 1200
BBB.AH_WALK_MAX_KEYS = BBB.AH_WALK_MAX_KEYS or 200000
-- An unanswered page is given up after this.
BBB.AH_WALK_PAGE_TIMEOUT = BBB.AH_WALK_PAGE_TIMEOUT or 30
-- The walk sends only while every sender's messages in the trailing window are under the
-- ceiling, and only once the game's gate has read open this long.
BBB.AH_WALK_CLIENT_SENT_CEILING = BBB.AH_WALK_CLIENT_SENT_CEILING or 20
BBB.AH_WALK_WINDOW = BBB.AH_WALK_WINDOW or 60
BBB.AH_WALK_GATE_OPEN_GAP = BBB.AH_WALK_GATE_OPEN_GAP or 0.1
-- How long the walk waits after an auction call another sender made.
BBB.AH_WALK_FOREIGN_HOLD = BBB.AH_WALK_FOREIGN_HOLD or 10
-- A page is read a frame budget at a time.
BBB.AH_WALK_ROWS_PER_TURN = BBB.AH_WALK_ROWS_PER_TURN or 500
BBB.AH_WALK_WORK_BUDGET_MS = BBB.AH_WALK_WORK_BUDGET_MS or 2

-- The store's own ceilings, file-locals so AppData.lua may lower a tunable above and never
-- raise the bill (support/savedvars_budget.lua reads these declarations).
local PAGE_SCAN_KEEP = 2
local PAGE_SCAN_MAX_PAIRS = 200000
local PAGE_SCAN_PACK_PAIRS = 2000
local PAGE_SCAN_MAX_SECONDS = 1200
local PAGE_SCAN_MAX_UNIT = 1000000000000
-- The pack files item ids in buckets this wide, and the reader keeps this many decoded chunks
-- of each kind.
local PACK_BUCKET = 1024
local READ_CHUNKS = 4

local STORE = "pageScan"
-- The pet cage: a battle pet sold as an item, priced by its species, not its id.
local PET_CAGE = 82800
local INT_MAX = 2147483647

local SENT = "AUCTION_HOUSE_THROTTLED_MESSAGE_SENT"
local READY = "AUCTION_HOUSE_THROTTLED_SYSTEM_READY"
local RESPONSE = "AUCTION_HOUSE_THROTTLED_MESSAGE_RESPONSE_RECEIVED"
local DROPPED = "AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED"
local BROWSE_UPDATED = "AUCTION_HOUSE_BROWSE_RESULTS_UPDATED"
local BROWSE_ADDED = "AUCTION_HOUSE_BROWSE_RESULTS_ADDED"
local BROWSE_FAILURE = "AUCTION_HOUSE_BROWSE_FAILURE"
local STANDING_EVENTS = { "AUCTION_HOUSE_SHOW", "AUCTION_HOUSE_CLOSED" }
local WALK_EVENTS = { RESPONSE, DROPPED, BROWSE_UPDATED, BROWSE_ADDED, BROWSE_FAILURE }

-- Every auction call another sender can make; a post-hook on each, ours told apart by
-- `K.issuing`. The browse family replaces the list a walk pages through.
local FOREIGN_CALLS = {
    "SendSearchQuery", "SendSellSearchQuery", "SendBrowseQuery",
    "RequestMoreItemSearchResults", "RequestMoreCommoditySearchResults",
    "RequestMoreBrowseResults", "RefreshItemSearchResults", "RefreshCommoditySearchResults",
    "SearchForItemKeys", "PlaceBid", "StartCommoditiesPurchase", "ConfirmCommoditiesPurchase",
    "PostItem", "PostCommodity", "ConfirmPostItem", "ConfirmPostCommodity", "CancelAuction",
    "QueryOwnedAuctions", "ReplicateItems", "SearchForFavorites", "QueryBids",
    "RequestOwnedAuctionBidderInfo", "CancelCommoditiesPurchase",
}
local BROWSE_FAMILY = { SendBrowseQuery = true, RequestMoreBrowseResults = true,
    SearchForItemKeys = true, SearchForFavorites = true }

-- The house's default filter set where the client names no quality filter: every quality.
local DEFAULT_QUALITIES = { 6, 7, 8, 9, 10, 11, 12 }

-- The money presses a page in flight would leave dead (UI/Confirm.lua's families).
local PRESS_FAMILIES = { buy = true, post = true, cancel = true }

-- How each ending leaves the store: true keeps what was read (whole only for "finished"),
-- false keeps nothing of the pass.
local KEEPS = { finished = true, closed = true, timeout = true, bound = true,
    cancelled = true, combat = true, disabled = true, free = true,
    replaced = false, raced = false, interleaved = false, failed = false }
BBB.AH_WALK_ENDINGS = {}
for word in pairs(KEEPS) do BBB.AH_WALK_ENDINGS[#BBB.AH_WALK_ENDINGS + 1] = word end
table.sort(BBB.AH_WALK_ENDINGS)

-- ── State, one table ────────────────────────────────────────────────────────

local K = {
    walk = nil,         -- the walk in progress, or nil
    last = nil,         -- the last walk's ending, for the Scan tab; session memory
    frame = nil,        -- the driver and the event frame, one frame
    ring = {}, ringHead = 0, ringSize = 0,  -- every sender's sent stamps since the house opened
    hooked = setmetatable({}, { __mode = "k" }),
    issuing = false,    -- true only around the walk's own call
    lastForeignAt = nil,
    gateOpenSince = nil,
    reader = nil,       -- the reader's market: its chunks' first entries and a few decoded
    pack = nil,         -- a walk's readings on their way into the store
}

local SENT_RING = 64

-- ── Small helpers ───────────────────────────────────────────────────────────

local function callable(value)
    return type(value) == "function"
end

local function ask(self, name, a, b, c)
    local fn = self[name]
    if not callable(fn) then return nil end
    local ok, value, second, third = pcall(fn, self, a, b, c)
    if not ok then return nil end
    return value, second, third
end

local function number(value, fallback)
    return tonumber(value) or fallback
end

-- A tunable that may be lowered and never raised past its file-local ceiling.
local function capped(value, ceiling)
    local n = tonumber(value)
    if n == nil or n ~= n or n > ceiling then return ceiling end
    return math.max(0, n)
end

-- A whole number in [low, high] read through BBB.PlainValue: a secret is no value.
local function whole(value, low, high)
    value = BBB.PlainValue(value)
    if type(value) ~= "number" or value ~= math.floor(value) then return nil end
    if value < low or value > high then return nil end
    return value
end

-- A key cell the client may leave out: absent reads as 0.
local function cell(value)
    if type(value) == "nil" then return 0 end
    return whole(value, 0, INT_MAX)
end

local function clock()
    local precise = _G.GetTimePreciseSec
    if callable(precise) then
        local ok, value = pcall(precise)
        if ok and type(value) == "number" then return value end
    end
    local frame = _G.GetTime
    if callable(frame) then
        local ok, value = pcall(frame)
        if ok and type(value) == "number" then return value end
    end
    return 0
end

-- Milliseconds on the finest clock the client has, or nil.
local function millis()
    local profile = rawget(_G, "debugprofilestop")
    if callable(profile) then
        local ok, value = pcall(profile)
        if ok and type(value) == "number" then return value end
    end
    return nil
end

local function house()
    local ns = rawget(_G, "C_AuctionHouse")
    return type(ns) == "table" and ns or nil
end

-- The game's message gate: only a plain true reads open, and a secret, a raise or no answer
-- reads shut. A client with no such call has no gate to read.
local function gateOpen()
    local ns = house()
    if ns == nil or not callable(ns.IsThrottledMessageSystemReady) then return true end
    local ok, ready = pcall(ns.IsThrottledMessageSystemReady)
    return ok and BBB.PlainValue(ready) == true
end

local function version(self)
    local v = ask(self, "GetGameVersion")
    if v == "retail" or v == "forever" then return v end
    return nil
end

-- Scanner.lua's reading of the open house: "faction", "neutral", or nil.
local function houseKind()
    local read = shared.houseKind
    if not callable(read) then return nil end
    local ok, kind = pcall(read)
    return ok and kind or nil
end

-- This market's key, as the scan stores spell it, and its region; nil where either the
-- region or the player's own faction cannot be read.
local function marketKey(self)
    local region = ask(self, "GetUploadRegionKey")
    if type(region) ~= "string" or region == "" then return nil end
    local faction = ask(self, "GetUploadFaction")
    if faction ~= "Alliance" and faction ~= "Horde" then return nil end
    -- Where IdentityRepair.lua loads, no realm known keys no walk: GetRealmKey would answer
    -- the placeholder.
    local realm
    if callable(self.KnownRealmKey) then
        realm = ask(self, "KnownRealmKey")
    else
        realm = ask(self, "GetRealmKey")
    end
    if type(realm) ~= "string" or realm == "" then return nil end
    return region .. "/" .. realm, region
end

local function notify(self)
    if callable(self.OnScanStateChanged) then pcall(self.OnScanStateChanged, self) end
end

-- Every client call a walk makes, and the two sort orders its query names.
local function clientReady()
    local ns = house()
    if ns == nil then return false end
    for _, name in ipairs({ "SendBrowseQuery", "RequestMoreBrowseResults", "GetBrowseResults",
        "HasFullBrowseResults" }) do
        if not callable(ns[name]) then return false end
    end
    local enum = rawget(_G, "Enum")
    local sorts = type(enum) == "table" and enum.AuctionHouseSortOrder or nil
    return type(sorts) == "table" and sorts.Price ~= nil and sorts.Name ~= nil
end

-- The house's empty search: every quality, price then name, no category.
local function browseQuery()
    local enum = rawget(_G, "Enum")
    local named = type(enum) == "table" and enum.AuctionHouseFilter or nil
    local filters = {}
    if type(named) == "table" then
        for name, value in pairs(named) do
            if type(name) == "string" and name:sub(-7) == "Quality" and type(value) == "number" then
                filters[#filters + 1] = value
            end
        end
    end
    if #filters == 0 then
        for i, value in ipairs(DEFAULT_QUALITIES) do filters[i] = value end
    end
    table.sort(filters)
    local order = enum.AuctionHouseSortOrder
    return { searchString = "", filters = filters, itemClassFilters = {},
        sorts = { { sortOrder = order.Price, reverseSort = false },
            { sortOrder = order.Name, reverseSort = false } } }
end

-- An item key as one string: the identity the list's first row is held to.
local function keyText(row)
    local key = type(row) == "table" and row.itemKey or nil
    if type(key) ~= "table" then return nil end
    local id = whole(key.itemID, 1, INT_MAX)
    if id == nil then return nil end
    return ("%d:%s:%s:%s"):format(id, tostring(cell(key.itemLevel)), tostring(cell(key.itemSuffix)),
        tostring(cell(key.battlePetSpeciesID)))
end

local function browseList()
    local ns = house()
    if ns == nil then return nil end
    local ok, rows = pcall(ns.GetBrowseResults)
    if not ok or type(rows) ~= "table" then return nil end
    return rows
end

local function hasFull()
    local ns = house()
    if ns == nil then return false end
    local ok, full = pcall(ns.HasFullBrowseResults)
    return ok and BBB.PlainValue(full) == true
end

-- ── Pacing ──────────────────────────────────────────────────────────────────

local function stampSent(now)
    local head = K.ringHead % SENT_RING + 1
    K.ring[head] = now
    K.ringHead = head
    if K.ringSize < SENT_RING then K.ringSize = K.ringSize + 1 end
end

-- Every sender's messages in the trailing window.
local function sentInWindow(now)
    local edge = now - number(BBB.AH_WALK_WINDOW, 60)
    local count, index = 0, K.ringHead
    for _ = 1, K.ringSize do
        local at = K.ring[index]
        if at == nil or at <= edge then break end
        count = count + 1
        index = index > 1 and index - 1 or SENT_RING
    end
    return count
end

local function clearPace()
    K.ring, K.ringHead, K.ringSize = {}, 0, 0
    K.lastForeignAt = nil
end

-- ── The holds, read fresh at every send ─────────────────────────────────────

local function pressOnOffer()
    local shell = BBB.UI
    local read = type(shell) == "table" and shell.ConfirmPressOnOffer or nil
    if not callable(read) then return false end
    local ok, offered = pcall(read, PRESS_FAMILIES)
    return not ok or offered == true
end

-- One lane accessor: an absent one holds nothing, an unreadable one holds.
local function laneState(self, name)
    local fn = self[name]
    if not callable(fn) then return false, nil end
    local ok, state = pcall(fn, self)
    if not ok then return true, nil end
    return false, state
end

-- Whether a lane's state answers `busy`; unreadable holds.
local function laneBusy(self, name, busy)
    local broken, state = laneState(self, name)
    if broken then return true end
    return type(state) == "table" and busy(state) == true
end

-- What each lane's state says while it is under way, as Watch reads them (AHWatch.lua).
local BUSY = {
    coordinator = function(s) return (s.gateWaiting or s.gateParked) and true or false end,
    search = function(s) return s.active == true end,
    run = function(s) return s.running == true end,
    buy = function(s) return s.observing == true or s.purchase ~= nil end,
    post = function(s)
        return s.observing == true or s.building == true or (tonumber(s.pricing) or 0) > 0
    end,
    cancel = function(s) return s.running == true or s.pending == true or s.searchWait ~= nil end,
    owned = function(s)
        return (s.outstanding or s.parked or s.deferred or s.settling or s.confirming) and true
            or false
    end,
}

-- Blizzard's own pages other than Browse act on a search's results while shown; a mode that
-- reads nil is a frame whose pages another tab hid. An unreadable frame holds, and so does a
-- secret mode, which raises at any comparison: `issecretvalue` is asked first.
local function displayModeHeld()
    local frame, modes = rawget(_G, "AuctionHouseFrame"), rawget(_G, "AuctionHouseFrameDisplayMode")
    if type(frame) ~= "table" or type(modes) ~= "table" or modes.Buy == nil
        or not callable(frame.GetDisplayMode) then
        return true
    end
    local ok, mode = pcall(frame.GetDisplayMode, frame)
    if not ok then return true end
    local isSecret = rawget(_G, "issecretvalue")
    if callable(isSecret) then
        local okSecret, secret = pcall(isSecret, mode)
        if not okSecret or secret then return true end
    end
    return mode ~= nil and mode ~= modes.Buy
end

-- The Scan tab's own reading (UI/AHDock.lua): in sight, and no other addon's auction tab in
-- front. Nil where it may send, else the word.
local function viewHold(self)
    local okView, view = pcall(self.ScanSectionView, self)
    if not okView or type(view) ~= "table" or BBB.PlainValue(view.shown) ~= true then
        return "hidden"
    end
    if view.foreignTab ~= nil and BBB.PlainValue(view.foreignTab) ~= false then return "tab" end
    return nil
end

-- The coordinator's lanes: a request out, a refusal it is waiting out, a search lane or a
-- list run under way.
local function oursBusy(self)
    local broken, state = laneState(self, "AHActiveRequest")
    if broken or state ~= nil then return true end
    if laneBusy(self, "AHCoordinatorState", BUSY.coordinator) then return true end
    if laneBusy(self, "AHSearchState", BUSY.search) then return true end
    return laneBusy(self, "ShoppingRunState", BUSY.run)
end

-- Watch holds the walk while a search of its own is out or its hit stands, and a Deals
-- session for as long as it runs: it pages a category's browse list a page of ours replaces.
local function watchBusy(self)
    local broken, state = laneState(self, "WatchState")
    if broken then return true end
    if type(state) ~= "table" then return false end
    if state.running == true and state.mode == "deals" then return true end
    return state.phase == "inflight" or state.phase == "hit"
end

-- The one function that decides a hold, in its order; the first that applies is the word.
local function holdWord(self, now)
    local word = viewHold(self)
    if word ~= nil then return word end
    if pressOnOffer() then return "press" end
    local kit = BBB.ActionKit
    if type(kit) == "table" and callable(kit.inCombat) and kit.inCombat("closed") then
        return "combat"
    end
    if oursBusy(self) then return "ours" end
    if laneBusy(self, "AHBuyState", BUSY.buy) then return "buy" end
    if laneBusy(self, "AHPostQueueState", BUSY.post)
        or laneBusy(self, "AHCancelScanState", BUSY.cancel) then
        return "post"
    end
    if displayModeHeld() then return "page" end
    if watchBusy(self) then return "watch" end
    local broken, state = laneState(self, "ReplicateScanState")
    if broken or state ~= nil then return "scan" end
    if laneBusy(self, "OwnedAuctionsState", BUSY.owned) then return "owned" end
    if K.lastForeignAt ~= nil and now - K.lastForeignAt < number(BBB.AH_WALK_FOREIGN_HOLD, 10) then
        return "foreign"
    end
    if K.gateOpenSince == nil or now - K.gateOpenSince < number(BBB.AH_WALK_GATE_OPEN_GAP, 0.1) then
        return "gate"
    end
    if sentInWindow(now) >= number(BBB.AH_WALK_CLIENT_SENT_CEILING, 20) then return "pace" end
    return nil
end
BBB.AH_WALK_HOLD_WORDS = { "hidden", "tab", "press", "combat", "ours", "buy", "post", "page",
    "watch", "scan", "owned", "foreign", "gate", "pace" }

-- ── The store ───────────────────────────────────────────────────────────────

local function storeTable(self)
    if not callable(self.GlobalTable) then return nil end
    local ok, store = pcall(self.GlobalTable, self, STORE)
    if not ok or type(store) ~= "table" then return nil end
    return store
end

-- Whether any market's walk is stored: the whole cost of a hover where none is.
local function anyStored(self)
    local db = self.db
    local global = type(db) == "table" and db.global or nil
    local store = type(global) == "table" and rawget(global, STORE) or nil
    return type(store) == "table" and next(store) ~= nil
end

-- ── The pack ────────────────────────────────────────────────────────────────
-- A walk's readings go into the store's grammar over frames, never in one: as rows are read
-- each item keeps its figure (its cheapest key's last reading) and every new item or variant
-- is filed under the bucket its item id falls in; once the walk ends, the buckets are taken
-- in id order, each sorted when reached, and their pairs formatted into chunks a frame
-- budget at a time. The store is written once, whole, when the last pair is packed.
local PACK = {}

function PACK.file(buckets, id, entry)
    local bucket = math.floor(id / PACK_BUCKET)
    local list = buckets[bucket]
    if list == nil then
        list = {}
        buckets[bucket] = list
    end
    list[#list + 1] = entry
end

-- The item's figure after a reading of its key `name` (`fresh` where the key is new).
function PACK.item(w, id, name, fresh)
    local keys = w.itemKeys[id]
    if keys == nil then
        w.itemKeys[id] = name
        w.items[id], w.itemDt[id] = w.keyUnit[name], w.keyDt[name]
        PACK.file(w.itemBuckets, id, id)
        return
    end
    if fresh then
        if type(keys) ~= "table" then
            keys = { keys }
            w.itemKeys[id] = keys
        end
        keys[#keys + 1] = name
    end
    if type(keys) ~= "table" then
        w.items[id], w.itemDt[id] = w.keyUnit[keys], w.keyDt[keys]
        return
    end
    local best, dt = nil, nil
    for _, key in ipairs(keys) do
        local unit = w.keyUnit[key]
        if best == nil or unit < best then best, dt = unit, w.keyDt[key] end
    end
    w.items[id], w.itemDt[id] = best, dt
end

function PACK.variant(w, name, id, bonus, unit, dt)
    if w.variantUnit[name] == nil then PACK.file(w.variantBuckets, id, { id, bonus, name }) end
    w.variantUnit[name], w.variantDt[name] = unit, dt
end

function PACK.order(buckets)
    local order = {}
    for bucket in pairs(buckets) do order[#order + 1] = bucket end
    table.sort(order)
    return order
end

function PACK.before(a, b)
    if a[1] ~= b[1] then return a[1] < b[1] end
    return a[2] < b[2]
end

function PACK.flush(pack)
    if #pack.buffer == 0 then return end
    local chunks = pack.chunks[pack.kind]
    chunks[#chunks + 1] = table.concat(pack.buffer, ",")
    pack.buffer = {}
end

-- At most `limit` pairs or the frame budget: true once every pair is packed. "%.0f" for a
-- figure: the client's "%d" takes a number through a 32-bit long.
function PACK.turn(pack, limit, budget)
    local w = pack.w
    local from, count = millis(), 0
    while count < limit do
        if pack.list == nil then
            local order = pack.orders[pack.kind]
            if order == nil then return true end
            if pack.at > #order then
                PACK.flush(pack)
                pack.kind, pack.at = pack.kind + 1, 1
            else
                local list = pack.buckets[pack.kind][order[pack.at]]
                pack.at = pack.at + 1
                if pack.kind == 1 then table.sort(list) else table.sort(list, PACK.before) end
                pack.list, pack.index = list, 1
            end
        else
            local entry, buffer = pack.list[pack.index], pack.buffer
            if pack.kind == 1 then
                buffer[#buffer + 1] = ("%d:%.0f:%d"):format(entry, w.items[entry], w.itemDt[entry])
            else
                buffer[#buffer + 1] = ("%d:%d:%.0f:%d"):format(entry[1], entry[2],
                    w.variantUnit[entry[3]], w.variantDt[entry[3]])
            end
            if #buffer >= PAGE_SCAN_PACK_PAIRS then PACK.flush(pack) end
            pack.index = pack.index + 1
            if pack.index > #pack.list then pack.list = nil end
        end
        count = count + 1
        if from ~= nil and count % 25 == 0 and millis() - from >= budget then break end
    end
    return false
end

-- The packed walk into the store; at most PAGE_SCAN_KEEP markets, the oldest first out.
function PACK.assign(pack)
    local self, w = pack.self, pack.w
    if w.revoked or ask(self, "ScanSweepAllowed", w.region) ~= true
        or ask(self, "RulesetAgrees", w.region) == false
    then
        return false
    end
    local store = storeTable(self)
    if store == nil then return false end
    store[pack.key] = { at = w.firstAnswerAt, endedAt = pack.endedAt,
        complete = pack.reason == "finished", reason = pack.reason, keys = w.keyCount,
        gameVersion = w.version, pairsPacked = pack.chunks[1], variantPairsPacked = pack.chunks[2] }
    local held = {}
    for key, envelope in pairs(store) do
        local at = type(envelope) == "table" and tonumber(envelope.at) or nil
        held[#held + 1] = { key = key, at = at or 0 }
    end
    table.sort(held, function(a, b)
        if a.at ~= b.at then return a.at > b.at end
        return tostring(a.key) < tostring(b.key)
    end)
    for i = PAGE_SCAN_KEEP + 1, #held do
        if held[i].key ~= pack.key then store[held[i].key] = nil end
    end
    K.reader = nil
    return true
end

-- A pack that could not finish keeps nothing, and the Scan tab says so.
function PACK.lost(self)
    K.pack = nil
    local last = K.last
    if last ~= nil then last.kept, last.complete = false, false end
    notify(self)
end

-- One frame of the pack in hand: true while it goes on.
function PACK.step()
    local pack = K.pack
    if pack == nil then return false end
    local limit = math.max(1, math.floor(number(BBB.AH_WALK_ROWS_PER_TURN, 500)))
    if not PACK.turn(pack, limit, number(BBB.AH_WALK_WORK_BUDGET_MS, 2)) then return true end
    K.pack = nil
    if not PACK.assign(pack) then PACK.lost(pack.self) end
    return false
end

-- Start packing a walk that keeps what it read: its first turn now, the rest on frames.
function PACK.start(self, w, reason)
    if storeTable(self) == nil then return false end
    K.pack = { self = self, w = w, key = w.key, reason = reason,
        endedAt = ask(self, "ServerNow") or w.firstAnswerAt,
        buckets = { w.itemBuckets, w.variantBuckets },
        orders = { PACK.order(w.itemBuckets), PACK.order(w.variantBuckets) },
        kind = 1, at = 1, list = nil, index = 1, buffer = {}, chunks = { {}, {} } }
    local frame = K.frame
    if PACK.step() and frame ~= nil then
        pcall(frame.SetScript, frame, "OnUpdate", function()
            local ok, going = pcall(PACK.step)
            if ok and going then return end
            if ok then notify(self) else PACK.lost(self) end
            if K.walk == nil then pcall(frame.SetScript, frame, "OnUpdate", nil) end
        end)
    end
    return true
end

-- ── The walk ────────────────────────────────────────────────────────────────

local function stopDriver()
    local frame = K.frame
    if frame == nil then return end
    pcall(frame.SetScript, frame, "OnUpdate", nil)
    for _, event in ipairs(WALK_EVENTS) do pcall(frame.UnregisterEvent, frame, event) end
end

-- Every end of a walk comes through here, once.
local function finish(self, reason)
    local w = K.walk
    if w == nil then return end
    K.walk = nil
    stopDriver()
    local record = w.pending
    w.pending = nil
    if record ~= nil and record.requestId ~= nil then
        pcall(self.AHCancel, self, record.requestId, "cancelled")
    end
    local kept = false
    -- Nothing is kept of a walk the lane has shut under, or one the live ruleset no longer
    -- reads as the market it began in (a Hardcore character keyed as normal at login).
    if KEEPS[reason] and w.keyCount > 0 and w.firstAnswerAt ~= nil and not w.revoked
        and ask(self, "ScanSweepAllowed", w.region) == true
        and ask(self, "RulesetAgrees", w.region) ~= false
    then
        local ok, began = pcall(PACK.start, self, w, reason)
        if not ok then K.pack = nil end
        kept = ok and began == true
    end
    K.last = { reason = reason, keys = w.keyCount, pages = w.pages,
        at = ask(self, "ServerNow"), key = w.key, kept = kept,
        complete = kept and reason == "finished" }
    notify(self)
end

-- Whether the desktop app's policy in force revokes the market lane.
local function marketRevoked(self)
    local p = rawget(self, "appInfo")
    return type(p) == "table" and p.marketCollectionEnabled == false
end

--- A policy the desktop app wrote was accepted (Bridge.lua appInfoAccepted). A revocation that
--- lands on a walk under way or a reading still being packed keeps nothing of it, whatever a
--- later policy grants before their next step; one in force since the walk began is the lane
--- it was shaped for.
function BBB:BrowseWalkLaneMoved()
    local revoked = marketRevoked(self)
    for _, w in ipairs({ K.walk or false, K.pack and K.pack.w or false }) do
        if w and not revoked then
            w.underRevocation = nil
        elseif w and not w.underRevocation then
            w.revoked = true
        end
    end
end

-- A page of ours the walk will not read: its request is let go, and the walk ends with
-- `word` (through the request's own end where the coordinator still holds it).
local function endPage(self, record, word)
    record.ending, record.rows = word, nil
    if record.requestId ~= nil then pcall(self.AHCancel, self, record.requestId, "cancelled") end
    if K.walk ~= nil then finish(self, word) end
end

-- The coordinator's end of a page: its rows are the walk's to read, or the walk ends.
local function pageDone(self, record, ok, reason)
    local w = K.walk
    if w == nil or w.pending ~= record then return end
    w.pending = nil
    if ok and record.rows ~= nil then
        w.pages = w.pages + 1
        w.rows, w.next, w.rowDt = record.rows, 1, record.dt
        w.full = record.full == true
        notify(self)
        return
    end
    if record.ending ~= nil then return finish(self, record.ending) end
    if not record.issued then return finish(self, "failed") end
    if reason == "timeout" then return finish(self, "timeout") end
    if reason == "ah_closed" or reason == "invalidated_generation" then
        return finish(self, "closed")
    end
    if reason == "combat" then return finish(self, "combat") end
    return finish(self, "cancelled")
end

-- The id of the coordinator's request in flight, for an answer inside our own call.
local function activeId(self)
    local active = ask(self, "AHActiveRequest")
    return type(active) == "table" and active.id or nil
end

-- A browse event is the walk's page only on a clean cycle: one message sent since its call
-- (its own), its response heard, nothing of the browse family called by anyone else, and
-- the event its call asks for. The list is then held to the walk's own reading of it.
local function onBrowse(self, event, payload)
    local w = K.walk
    if w == nil then return end
    local record = w.pending
    if event == BROWSE_FAILURE then
        if record ~= nil and record.sentSeen then return endPage(self, record, "failed") end
        w.dirty = true
        return
    end
    if record == nil or not record.sentSeen then
        w.dirty = true
        return
    end
    local id = record.requestId or (K.issuing and activeId(self)) or nil
    if id == nil then return endPage(self, record, "raced") end
    if w.replaced then return endPage(self, record, "replaced") end
    if record.cycleSent ~= 1 or record.responseAt == nil
        or (event == BROWSE_ADDED) ~= (record.more == true) then
        return endPage(self, record, "raced")
    end
    local list = browseList()
    if list == nil then return endPage(self, record, "raced") end
    local rows
    if record.more then
        if type(payload) ~= "table" or #list ~= w.cursor + #payload
            or keyText(list[1]) ~= w.firstKey then
            return endPage(self, record, "raced")
        end
        rows = payload
    else
        rows = list
        w.firstKey = keyText(list[1])
    end
    w.cursor = #list
    local now = whole(ask(self, "ServerNow"), 0, 2 ^ 53) or 0
    if w.firstAnswerAt == nil then w.firstAnswerAt = now end
    record.rows, record.full = rows, hasFull()
    record.dt = math.max(0, math.min(PAGE_SCAN_MAX_SECONDS, now - w.firstAnswerAt))
    if ask(self, "AHRequestAnswered", id, event, nil) ~= true and K.walk == w
        and w.pending == record then
        endPage(self, record, "raced")
    end
end

-- Whether the list still reads as the walk left it: as long, under the same first key.
local function listIntact(w)
    local list = browseList()
    return list ~= nil and #list == w.cursor and keyText(list[1]) == w.firstKey
end

local function sendPage(self, w, now)
    local ns = house()
    local more = w.pages > 0
    local record = { more = more, issuedAt = now, cycleSent = 0, sentSeen = false }
    local query = (not more) and browseQuery() or nil
    w.pending = record
    K.issuing = true
    local okCall, id = pcall(self.AHRequest, self, {
        band = "W", browse = true, timeout = number(BBB.AH_WALK_PAGE_TIMEOUT, 30),
        issue = function()
            record.called = true
            if more then ns.RequestMoreBrowseResults() else ns.SendBrowseQuery(query) end
            record.issued = true
        end,
        read = function() return {} end,
        onDone = function(ok, _, reason) return pageDone(self, record, ok, reason) end,
    })
    K.issuing = false
    if K.walk ~= w then
        -- The page ended inside the call that asked for it, before its id was held: its
        -- request is let go here rather than left to its timeout.
        if okCall and id ~= nil and activeId(self) == id then
            pcall(self.AHCancel, self, id, "cancelled")
        end
        return
    end
    if not okCall or id == nil then
        if w.pending == record then w.pending = nil end
        if record.called and not record.issued then return finish(self, "failed") end
        return
    end
    if w.pending == record then record.requestId = id end
    notify(self)
end

-- One browse row into the walk's readings: false where it would take the pairs past the
-- bound. A key read twice keeps its later reading.
local function takeRow(self, w, row, ctx)
    if type(row) ~= "table" or type(row.itemKey) ~= "table" then return true end
    local key = row.itemKey
    local itemId = whole(key.itemID, 1, INT_MAX)
    local suffix, pet = cell(key.itemSuffix), cell(key.battlePetSpeciesID)
    local unit = whole(row.minPrice, 1, PAGE_SCAN_MAX_UNIT)
    if itemId == nil or suffix == nil or pet == nil or unit == nil then return true end
    if pet ~= 0 or itemId == PET_CAGE then return true end
    if ctx.priceable ~= nil and not ctx.priceable(itemId, ctx.reader) then return true end
    local variant, bonus
    if ctx.forever and suffix ~= 0 then
        bonus = whole(ask(self, "ItemSuffixBonus", itemId, suffix), 1, INT_MAX)
        if bonus ~= nil then variant = itemId .. ":" .. bonus end
    end
    local name = itemId .. ":" .. suffix
    local fresh = w.keyUnit[name] == nil
    local adds = (w.itemKeys[itemId] == nil and 1 or 0)
        + ((variant ~= nil and w.variantUnit[variant] == nil) and 1 or 0)
    if w.pairs + adds > ctx.cap or (fresh and w.keyCount >= ctx.cap) then
        return false
    end
    w.pairs = w.pairs + adds
    if fresh then w.keyCount = w.keyCount + 1 end
    w.keyUnit[name], w.keyDt[name] = unit, ctx.dt
    PACK.item(w, itemId, name, fresh)
    if variant ~= nil then PACK.variant(w, variant, itemId, bonus, unit, ctx.dt) end
    return true
end

-- Read the page in hand, a frame budget at a time; nothing is sent until it is read.
local function readTurn(self, w)
    local rows = w.rows
    local retail = w.version == "retail"
    local ctx = { forever = w.version == "forever", dt = w.rowDt or 0,
        cap = capped(BBB.AH_WALK_MAX_KEYS, PAGE_SCAN_MAX_PAIRS),
        priceable = retail and shared.ownScanPriceable or nil,
        reader = retail and callable(shared.itemClassReader) and shared.itemClassReader() or nil }
    if retail and not callable(ctx.priceable) then ctx.priceable = function() return false end end
    local limit = math.max(1, math.floor(number(BBB.AH_WALK_ROWS_PER_TURN, 500)))
    local budget = number(BBB.AH_WALK_WORK_BUDGET_MS, 2)
    local from, count = millis(), 0
    while w.next <= #rows and count < limit do
        local row = rows[w.next]
        rows[w.next] = false
        w.next = w.next + 1
        count = count + 1
        if not takeRow(self, w, row, ctx) then return finish(self, "bound") end
        if from ~= nil and count % 25 == 0 and millis() - from >= budget then break end
    end
    if w.next > #rows then
        w.rows, w.next = nil, 1
        notify(self)
    end
end

-- The stops that need no message: the switch, the lane, the house, the bounds, a list
-- replaced, the allowance free again.
local function endWord(self, w, now)
    if BBB.AH_WALK_ENABLED == false then return "disabled" end
    -- The lane the walk began under, read again each step: a revocation keeps nothing.
    if w.revoked or ask(self, "ScanSweepAllowed", w.region) ~= true then return "failed" end
    if ask(self, "IsAuctionHouseOpen") == false then return "closed" end
    if w.replaced then return "replaced" end
    if now - w.startedAt >= capped(BBB.AH_WALK_MAX_SECONDS, PAGE_SCAN_MAX_SECONDS) then
        return "bound"
    end
    -- The walk stands in for a spent allowance alone (BrowseWalkOffered's "free"): once it
    -- refills, the whole-market scan is the press's again. A list read whole has nothing
    -- left to ask, so it finishes as itself.
    if w.full then return nil end
    local wait = ask(self, "ReplicateThrottleWait")
    if type(wait) ~= "number" or wait <= 0 then return "free" end
    return nil
end

-- One frame of the walk: at most one read turn or one message.
local function step(self)
    local w = K.walk
    if w == nil then return end
    local now = clock()
    if not gateOpen() then
        K.gateOpenSince = nil
    elseif K.gateOpenSince == nil then
        K.gateOpenSince = now
    end
    local word = endWord(self, w, now)
    if word ~= nil then return finish(self, word) end
    if w.pending ~= nil then return end
    if w.rows ~= nil then return readTurn(self, w) end
    if w.full then return finish(self, "finished") end
    if w.pages >= math.floor(number(BBB.AH_WALK_MAX_PAGES, 1000)) then
        return finish(self, "bound")
    end
    local hold = holdWord(self, now)
    if hold ~= w.hold then
        w.hold = hold
        notify(self)
    end
    if hold ~= nil then return end
    -- A message or a list event while the walk waited: the list must still read as it was.
    if w.pages > 0 and w.dirty then
        if not listIntact(w) then return finish(self, "interleaved") end
        w.dirty = false
    end
    return sendPage(self, w, now)
end

-- ── Events ──────────────────────────────────────────────────────────────────

-- From the house's opening to its closing, every sender's sent messages are counted.
local function listenToVisit(on)
    local frame = K.frame
    if frame == nil then return end
    if on then
        pcall(frame.RegisterEvent, frame, SENT)
        pcall(frame.RegisterEvent, frame, READY)
    else
        pcall(frame.UnregisterEvent, frame, SENT)
        pcall(frame.UnregisterEvent, frame, READY)
    end
end

local function noteCall(name)
    if K.issuing then return end
    local w = K.walk
    if w ~= nil and BROWSE_FAMILY[name] then w.replaced = true end
    -- The addon's own lanes call inside the coordinator's span, and have holds of their own.
    if (tonumber(BBB.AH_SELF_QUERY_DEPTH) or 0) == 0 then K.lastForeignAt = clock() end
end

local function installHooks()
    local ns, hook = house(), rawget(_G, "hooksecurefunc")
    if ns == nil or K.hooked[ns] or not callable(hook) then return end
    K.hooked[ns] = true
    for _, name in ipairs(FOREIGN_CALLS) do
        if callable(ns[name]) then
            pcall(hook, ns, name, function() pcall(noteCall, name) end)
        end
    end
end

local function onEvent(self, event, first)
    if event == SENT then
        stampSent(clock())
        K.gateOpenSince = nil
        local w = K.walk
        if w ~= nil then
            local record = w.pending
            if record ~= nil then
                record.cycleSent = record.cycleSent + 1
                record.sentSeen = true
            else
                w.dirty = true
            end
        end
        return
    end
    if event == READY then
        if gateOpen() and K.gateOpenSince == nil then K.gateOpenSince = clock() end
        return
    end
    if event == "AUCTION_HOUSE_SHOW" then
        if BBB.AH_WALK_ENABLED == false or version(self) == nil then return end
        clearPace()
        K.last = nil
        K.gateOpenSince = gateOpen() and clock() or nil
        listenToVisit(true)
        return
    end
    if event == "AUCTION_HOUSE_CLOSED" then
        finish(self, "closed")
        listenToVisit(false)
        clearPace()
        return
    end
    local w = K.walk
    if w == nil then return end
    local record = w.pending
    if event == RESPONSE then
        if record ~= nil and record.sentSeen and record.cycleSent == 1 and record.responseAt == nil then
            record.responseAt = clock()
        end
    elseif event == DROPPED then
        -- The first drop while a page of ours is out: no page is asked again.
        if record ~= nil and record.sentSeen then endPage(self, record, "failed") end
    else
        onBrowse(self, event, first)
    end
end

local function ensureFrame(self)
    if K.frame ~= nil then return K.frame end
    if not callable(_G.CreateFrame) then return nil end
    local ok, frame = pcall(_G.CreateFrame, "Frame")
    if not ok or type(frame) ~= "table" or not callable(frame.SetScript)
        or not callable(frame.RegisterEvent) then
        return nil
    end
    frame:SetScript("OnEvent", function(_, event, first)
        if not pcall(onEvent, self, event, first) then pcall(finish, self, "failed") end
    end)
    for _, event in ipairs(STANDING_EVENTS) do pcall(frame.RegisterEvent, frame, event) end
    K.frame = frame
    return frame
end

-- ── The reader ──────────────────────────────────────────────────────────────

-- This market's reading, re-asked for its envelope on every read: a revocation, an eviction
-- or a new walk closes it. A chunk is decoded only when a read falls in it, and only the last
-- READ_CHUNKS of each kind stay decoded.
local function reading(self, key)
    local store = storeTable(self)
    local envelope = store and store[key] or nil
    if type(envelope) ~= "table" then return nil end
    local at = whole(envelope.at, 1, 2 ^ 53)
    if at == nil or envelope.gameVersion ~= version(self) then return nil end
    local reader = K.reader
    if reader ~= nil and reader.key == key and rawequal(reader.envelope, envelope) then
        return reader
    end
    reader = { key = key, envelope = envelope, at = at,
        item = { chunks = envelope.pairsPacked, first = {}, held = {} },
        variant = { chunks = envelope.variantPairsPacked, first = {}, held = {}, variant = true } }
    K.reader = reader
    return reader
end

-- The first entry of chunk `i`: its item id, and a variant's bonus (an item's figure else).
local function firstOf(side, i)
    local first = side.first[i]
    if first == nil then
        local chunk = side.chunks[i]
        local a, b
        if type(chunk) == "string" then a, b = chunk:match("^(%d+):(%d+):") end
        first = { tonumber(a) or -1, tonumber(b) or -1 }
        side.first[i] = first
    end
    return first[1], first[2]
end

-- The one chunk that can hold `id` (and a variant's `bonus`): the chunks are in id order,
-- a variant's then in bonus order.
local function chunkFor(side, id, bonus)
    local chunks = side.chunks
    if type(chunks) ~= "table" then return nil end
    local low, high, found = 1, #chunks, nil
    while low <= high do
        local mid = math.floor((low + high) / 2)
        local a, b = firstOf(side, mid)
        if a < id or (a == id and (bonus == nil or b <= bonus)) then
            found, low = mid, mid + 1
        else
            high = mid - 1
        end
    end
    return found
end

-- Chunk `i` decoded: units and dates by item id, or by "<item>:<bonus>" for a variant's.
local function decoded(side, i)
    local held = side.held
    for n = 1, #held do
        local entry = held[n]
        if entry.i == i then
            if n > 1 then
                table.remove(held, n)
                table.insert(held, 1, entry)
            end
            return entry
        end
    end
    local entry = { i = i, units = {}, dts = {} }
    local chunk = side.chunks[i]
    if type(chunk) == "string" then
        if side.variant then
            for a, b, c, d in chunk:gmatch("(%d+):(%d+):(%d+):(%d+)") do
                local name = a .. ":" .. b
                entry.units[name], entry.dts[name] = tonumber(c), tonumber(d)
            end
        else
            for a, b, c in chunk:gmatch("(%d+):(%d+):(%d+)") do
                local id = tonumber(a)
                entry.units[id], entry.dts[id] = tonumber(b), tonumber(c)
            end
        end
    end
    table.insert(held, 1, entry)
    if #held > READ_CHUNKS then held[#held] = nil end
    return entry
end

-- ── Public ──────────────────────────────────────────────────────────────────

--- Whether the Scan tab's Scan now reads the house page by page here and now: true, or
--- false and the word. Retail and WoW Forever at the player's own faction house, a lane the
--- install may sweep, and the account's allowance spent by an answer that refreshed nothing
--- at this market.
function BBB:BrowseWalkOffered()
    if BBB.AH_WALK_ENABLED == false then return false, "disabled" end
    if version(self) == nil or ask(self, "ReplicateLaneSupported") ~= true then
        return false, "edition"
    end
    if not callable(self.ScanSectionView) then return false, "surface" end
    if not clientReady() then return false, "client" end
    if ask(self, "IsAuctionHouseOpen") ~= true then return false, "closed" end
    -- Retail's house is one cross-faction market a realm; WoW Forever's is the player's own
    -- faction's, on its positive reading.
    if ask(self, "IsNeutralAuctionHouse") == true
        or (version(self) == "forever" and houseKind() ~= "faction") then
        return false, "house"
    end
    local key, region = marketKey(self)
    if key == nil then return false, "region" end
    if ask(self, "HasSweepLane", region) ~= true or ask(self, "ScanSweepAllowed", region) ~= true then
        return false, "lane"
    end
    if K.walk ~= nil or K.pack ~= nil then return false, "running" end
    if ask(self, "ReplicateScanState") ~= nil then return false, "visit" end
    local wait = ask(self, "ReplicateThrottleWait")
    local answered = ask(self, "ReplicateLastAnsweredAt")
    if type(wait) ~= "number" or wait <= 0 or type(answered) ~= "number" then
        return false, "free"
    end
    local last = ask(self, "GetLastScanAt")
    if type(last) == "number" and last >= answered then return false, "fresh" end
    return true
end

--- Start a walk on the Scan tab's press (ReplicateScan.lua StartReplicateScan): true, or
--- false and BrowseWalkOffered's word.
function BBB:StartBrowseWalk()
    local offered, word = self:BrowseWalkOffered()
    if offered ~= true then return false, word end
    local frame = ensureFrame(self)
    if frame == nil then return false, "client" end
    local key, region = marketKey(self)
    K.walk = { key = key, region = region, version = version(self), startedAt = clock(), pages = 0,
        cursor = 0, underRevocation = marketRevoked(self) or nil,
        firstKey = nil, firstAnswerAt = nil, keyUnit = {}, keyDt = {}, keyCount = 0,
        itemKeys = {}, items = {}, itemDt = {}, itemBuckets = {}, variantUnit = {},
        variantDt = {}, variantBuckets = {}, pairs = 0, pending = nil, rows = nil,
        next = 1, full = false, dirty = false, replaced = false, hold = nil }
    K.last = nil
    installHooks()
    listenToVisit(true)
    for _, event in ipairs(WALK_EVENTS) do pcall(frame.RegisterEvent, frame, event) end
    frame:SetScript("OnUpdate", function()
        if not pcall(step, self) then pcall(finish, self, "failed") end
    end)
    notify(self)
    if not pcall(step, self) then finish(self, "failed") end
    return true
end

--- The walk in progress as a copy: `phase` "asked" (a page out), "reading" or "held", the
--- hold's word, the keys and pages read, and when it started. Nil with none running.
function BBB:BrowseWalkState()
    local w = K.walk
    if w == nil then return nil end
    local phase = "held"
    if w.pending ~= nil then
        phase = "asked"
    elseif w.rows ~= nil then
        phase = "reading"
    end
    return { phase = phase, hold = w.hold, keys = w.keyCount, pages = w.pages,
        startedAt = w.startedAt }
end

--- How the last walk this session ended: `reason` (BBB.AH_WALK_ENDINGS), the keys and pages
--- read, when, the market, whether its readings were kept and whether it read to the end.
function BBB:BrowseWalkLastVerdict()
    local last = K.last
    if last == nil then return nil end
    local out = {}
    for field, value in pairs(last) do out[field] = value end
    return out
end

--- What this market's last kept walk read for `itemId` (with `variant`, that variant's own
--- figure, never the item's) and when its page answered: the item tooltip's row alone.
--- Display only: no quote, total, mark, sort or decision reads it.
function BBB:PageScanPrice(itemId, variant)
    if BBB.AH_WALK_ENABLED == false or not BBB.IN_GAME_PRICE_DELIVERY_ENABLED then return nil end
    if not anyStored(self) then return nil end
    if version(self) == nil then return nil end
    local id = whole(itemId, 1, INT_MAX)
    if id == nil then return nil end
    local key, region = marketKey(self)
    if key == nil then return nil end
    if ask(self, "HasSweepLane", region) ~= true or ask(self, "ScanSweepAllowed", region) ~= true then
        return nil
    end
    local reader = reading(self, key)
    if reader == nil then return nil end
    local unit, dt
    if variant ~= nil then
        local bonus = whole(variant, 1, INT_MAX)
        if bonus == nil then return nil end
        local i = chunkFor(reader.variant, id, bonus)
        if i == nil then return nil end
        local entry, name = decoded(reader.variant, i), id .. ":" .. bonus
        unit, dt = entry.units[name], entry.dts[name]
    else
        local i = chunkFor(reader.item, id)
        if i == nil then return nil end
        local entry = decoded(reader.item, i)
        unit, dt = entry.units[id], entry.dts[id]
    end
    if type(unit) ~= "number" or type(dt) ~= "number" then return nil end
    return unit, reader.at + dt
end

ensureFrame(BBB)
