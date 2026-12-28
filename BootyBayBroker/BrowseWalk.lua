-- BrowseWalk.lua — Scan now read page by page, Retail and WoW Forever: while the account's
-- fifteen-minute whole-market allowance is spent, whoever spent it, the Scan tab's own press
-- reads the house's browse list one page at a time, behind the dock's other tabs too. A browse
-- row is one cheapest unit an item key with no listings behind it, so what a walk reads is
-- kept in a store of its own (`global.pageScan`) that only the item tooltip reads
-- (BBB:PageScanPrice): no quote, value, post price or limit, mark or verdict can see it.
-- Four invariants:
--   (1) it starts only from the Scan tab's press (ReplicateScan.lua StartReplicateScan),
--       never from a typed command, an event or a timer;
--   (2) one page in flight, sent only from a fresh read of every hold, and never while a
--       money press is on offer anywhere the addon draws one;
--   (3) a browse call it did not send, a list that moved under it or its first dropped page
--       ends it, and every ending keeps the pages read;
--   (4) never a scan: nothing of it reaches an export, the scan-fresh source, an upload, a
--       peer or the strip.
-- Its pages ride the coordinator's band W as browse requests, paced by its own count of
-- every sender's messages and never the coordinator's window.
local _, BBB = ...

-- ScanSeal.lua clears this after the file has loaded, so take it now.
local shared = BBB._scanShared or {}

-- ── Tunables ────────────────────────────────────────────────────────────────

BBB.AH_WALK_ENABLED = BBB.AH_WALK_ENABLED ~= false
-- Pages answered, seconds from the press, item pairs kept.
BBB.AH_WALK_MAX_PAGES = BBB.AH_WALK_MAX_PAGES or 1000
BBB.AH_WALK_MAX_SECONDS = BBB.AH_WALK_MAX_SECONDS or 1200
BBB.AH_WALK_MAX_KEYS = BBB.AH_WALK_MAX_KEYS or 200000
-- Seconds until an unanswered page is given up.
BBB.AH_WALK_PAGE_TIMEOUT = BBB.AH_WALK_PAGE_TIMEOUT or 30
-- Sends only while every sender's messages in the trailing window stay under the ceiling, and once
-- the game's gate has been open this long.
BBB.AH_WALK_CLIENT_SENT_CEILING = BBB.AH_WALK_CLIENT_SENT_CEILING or 60
BBB.AH_WALK_WINDOW = BBB.AH_WALK_WINDOW or 60
BBB.AH_WALK_GATE_OPEN_GAP = BBB.AH_WALK_GATE_OPEN_GAP or 0.1
-- Seconds to wait after an auction call from another sender.
BBB.AH_WALK_FOREIGN_HOLD = BBB.AH_WALK_FOREIGN_HOLD or 10
-- How often a walk that waits reads what it waits on: it may wait behind a tab for minutes.
BBB.AH_WALK_HOLD_READ_EVERY = BBB.AH_WALK_HOLD_READ_EVERY or 0.25
BBB.AH_WALK_ROWS_PER_TURN = BBB.AH_WALK_ROWS_PER_TURN or 500
BBB.AH_WALK_WORK_BUDGET_MS = BBB.AH_WALK_WORK_BUDGET_MS or 2

-- The store's own ceilings. AppData.lua can lower a tunable above but never raise it past these,
-- and support/savedvars_budget.lua reads these lines to size the saved file.
local PAGE_SCAN_KEEP = 2
local PAGE_SCAN_MAX_PAIRS = 200000
local PAGE_SCAN_PACK_PAIRS = 2000
local PAGE_SCAN_MAX_SECONDS = 1200
-- How old a reading may be for a walk cut short to keep what it did not reach of it. With
-- PAGE_SCAN_MAX_SECONDS it holds every pair's date to the four digits the budget bills.
local PAGE_SCAN_OLDER_SECONDS = 7200
local PAGE_SCAN_MAX_UNIT = 1000000000000
-- The width of an item id bucket, and how many decoded chunks of each kind the reader keeps.
local PACK_BUCKET = 1024
local READ_CHUNKS = 4

local STORE = "pageScan"
-- Before SavedVarsBudget.lua measures the file (90).
local LOGOUT_PRIORITY = 50
-- A battle pet sold as an item: its price depends on the species, not on this id.
local PET_CAGE = 82800
local INT_MAX = 2147483647

local SENT = "AUCTION_HOUSE_THROTTLED_MESSAGE_SENT"
local READY = "AUCTION_HOUSE_THROTTLED_SYSTEM_READY"
local DROPPED = "AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED"
local BROWSE_UPDATED = "AUCTION_HOUSE_BROWSE_RESULTS_UPDATED"
local BROWSE_ADDED = "AUCTION_HOUSE_BROWSE_RESULTS_ADDED"
local BROWSE_FAILURE = "AUCTION_HOUSE_BROWSE_FAILURE"
local STANDING_EVENTS = { "AUCTION_HOUSE_SHOW", "AUCTION_HOUSE_CLOSED" }
local WALK_EVENTS = { DROPPED, BROWSE_UPDATED, BROWSE_ADDED, BROWSE_FAILURE }

-- Every auction call another sender can make. Each gets a post-hook, and `K.issuing` marks ours.
-- The browse family replaces the list a walk pages through.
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

-- Every quality, for a client that names no quality filter.
local DEFAULT_QUALITIES = { 6, 7, 8, 9, 10, 11, 12 }

-- The money presses that a page in flight would leave dead.
local PRESS_FAMILIES = { buy = true, post = true, cancel = true }

-- How a walk ends. Each keeps the pages read, and only "finished" read the whole list.
BBB.AH_WALK_ENDINGS = { "bound", "closed", "combat", "disabled", "failed", "finished", "free",
    "interleaved", "raced", "replaced", "timeout" }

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

local function ask(self, name, a, b)
    local fn = self[name]
    if not callable(fn) then return nil end
    local ok, value = pcall(fn, self, a, b)
    if not ok then return nil end
    return value
end

local function number(value, fallback)
    return tonumber(value) or fallback
end

-- A tunable may lower its ceiling, never raise it.
local function capped(value, ceiling)
    local n = tonumber(value)
    if n == nil or n ~= n or n > ceiling then return ceiling end
    return math.max(0, n)
end

-- Goes through `BBB.PlainValue`, so a secret is no value.
local function whole(value, low, high)
    value = BBB.PlainValue(value)
    if type(value) ~= "number" or value ~= math.floor(value) then return nil end
    if value < low or value > high then return nil end
    return value
end

-- The client may leave a key field out, which reads as 0.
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

-- Only a plain true is open: a secret, a raise or no answer is shut. A client without the call has
-- no gate.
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

-- "faction", "neutral", or nil.
local function houseKind()
    local read = shared.houseKind
    if not callable(read) then return nil end
    local ok, kind = pcall(read)
    return ok and kind or nil
end

-- Spelled as the scan stores spell it. Nil without a region or the player's own faction.
local function marketKey(self)
    local region = ask(self, "GetUploadRegionKey")
    if type(region) ~= "string" or region == "" then return nil end
    local faction = ask(self, "GetUploadFaction")
    if faction ~= "Alliance" and faction ~= "Horde" then return nil end
    -- `GetRealmKey` would answer a placeholder while the realm is unknown.
    local realm = ask(self, "KnownRealmKey")
    if type(realm) ~= "string" or realm == "" then return nil end
    return region .. "/" .. realm, region
end

local function notify(self)
    if callable(self.OnScanStateChanged) then pcall(self.OnScanStateChanged, self) end
end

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

-- The house's own empty search: every quality, by price then name, no category.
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

local function keyText(row)
    local key = type(row) == "table" and row.itemKey or nil
    if type(key) ~= "table" then return nil end
    local id = whole(key.itemID, 1, INT_MAX)
    if id == nil then return nil end
    return ("%d:%s:%s:%s:%s:%s"):format(id, tostring(cell(key.itemLevel)), tostring(cell(key.itemSuffix)),
        tostring(cell(key.battlePetSpeciesID)), tostring(cell(key.craftedSecondaryStat1)),
        tostring(cell(key.craftedSecondaryStat2)))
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

-- A missing accessor holds nothing; one that raises holds the walk.
local function laneState(self, name)
    local fn = self[name]
    if not callable(fn) then return false, nil end
    local ok, state = pcall(fn, self)
    if not ok then return true, nil end
    return false, state
end

local function laneBusy(self, name, busy)
    local broken, state = laneState(self, name)
    if broken then return true end
    return type(state) == "table" and busy(state) == true
end

-- What each lane's state says while it is busy. AHWatch.lua reads them the same way.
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

-- The game's other pages act on search results while shown, so anything but Browse holds. A nil
-- mode means that another tab hid the pages. A secret mode raises at any comparison, so
-- `issecretvalue` comes first.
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

-- The dock's own reading (UI/AHDock.lua ScanSectionView): one of our tabs at the house in
-- sight, and no other addon's auction tab in front. Nil where it may send, else the word; the
-- second answer says whether the tab in sight is Scan.
local function viewHold(self)
    local okView, view = pcall(self.ScanSectionView, self)
    if not okView or type(view) ~= "table" then return "hidden", false end
    local onScan = BBB.PlainValue(view.shown) == true
    if not onScan and BBB.PlainValue(view.dock) ~= true then return "hidden", false end
    if view.foreignTab ~= nil and BBB.PlainValue(view.foreignTab) ~= false then
        return "tab", onScan
    end
    return nil, onScan
end

local function oursBusy(self)
    local broken, state = laneState(self, "AHActiveRequest")
    if broken or state ~= nil then return true end
    if laneBusy(self, "AHCoordinatorState", BUSY.coordinator) then return true end
    if laneBusy(self, "AHSearchState", BUSY.search) then return true end
    return laneBusy(self, "ShoppingRunState", BUSY.run)
end

-- Watch holds the walk while a search of its own is out or its hit stands, and a Deals
-- session for as long as it runs: it pages a category's browse list a page of ours replaces.
-- With another tab than Scan in sight, any session does that waits for nothing but its next
-- search: the player is on the Watch tab, and a page between two searches would hold up each.
local function watchBusy(self, onScan)
    local broken, state = laneState(self, "WatchState")
    if broken then return true end
    if type(state) ~= "table" then return false end
    if state.running == true and (state.mode == "deals"
        or (not onScan and state.hold ~= "hidden")) then
        return true
    end
    return state.phase == "inflight" or state.phase == "hit"
end

-- The gate and the pace, the two waits between a walk's own pages: the word, or nil.
local function paceWord(now)
    if K.gateOpenSince == nil or now - K.gateOpenSince < number(BBB.AH_WALK_GATE_OPEN_GAP, 0.1) then
        return "gate"
    end
    if sentInWindow(now) >= number(BBB.AH_WALK_CLIENT_SENT_CEILING, 60) then return "pace" end
    return nil
end

-- Whether a surface draws this hold as a wait: the walk's own two read as reading.
local function drawnHold(word)
    return word ~= nil and word ~= "gate" and word ~= "pace"
end

-- The order matters: the first hold that applies is the word shown.
local function holdWord(self, now)
    local word, onScan = viewHold(self)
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
    if watchBusy(self, onScan) then return "watch" end
    local broken, state = laneState(self, "ReplicateScanState")
    if broken or state ~= nil then return "scan" end
    if laneBusy(self, "OwnedAuctionsState", BUSY.owned) then return "owned" end
    if K.lastForeignAt ~= nil and now - K.lastForeignAt < number(BBB.AH_WALK_FOREIGN_HOLD, 10) then
        return "foreign"
    end
    return paceWord(now)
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

-- A hover with nothing stored costs only this check.
local function anyStored(self)
    local db = self.db
    local global = type(db) == "table" and db.global or nil
    local store = type(global) == "table" and rawget(global, STORE) or nil
    return type(store) == "table" and next(store) ~= nil
end

-- ── The pack ────────────────────────────────────────────────────────────────
--
-- A walk is packed for the store over several frames, or at once by a logout: readings are filed in
-- item id buckets as rows are read, then sorted and formatted, and stored in one write at the end.
-- The list is sorted by price, so a walk cut short read only the cheapest items: from the price it
-- reached up, this market's last reading stays, under its own dates; below that, what the walk did
-- not meet is no longer listed.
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

-- An item's figure is that of its cheapest key. `fresh`: this key is new.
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

-- The older reading a walk cut short keeps the rest of, or nil: this market's stored one, no
-- pair of it dated before `floor`.
function PACK.olderOf(store, w, key, reason)
    local held = reason ~= "finished" and store[key] or nil
    if type(held) ~= "table" or held.gameVersion ~= w.version then return nil end
    local at = whole(held.at, 1, 2 ^ 53)
    if at == nil or at > w.firstAnswerAt then return nil end
    return { at = at, floor = w.firstAnswerAt - PAGE_SCAN_OLDER_SECONDS, kind = 1, chunk = 1, pos = 1,
        chunks = { held.pairsPacked, held.variantPairsPacked },
        cap = capped(BBB.AH_WALK_MAX_KEYS, PAGE_SCAN_MAX_PAIRS) }
end

-- Its next pair, filed beside the walk's own where the walk has none for it; false at its end.
-- A date is kept as an offset from the walk's first answer, so an older one is negative.
PACK.OLDER = { "^(%d+):(%d+):(%d+),?", "^(%d+):(%d+):(%d+):(%d+),?" }
function PACK.older(pack)
    local old, w = pack.old, pack.w
    local chunks = old.chunks[old.kind]
    local chunk = type(chunks) == "table" and chunks[old.chunk] or nil
    if type(chunk) ~= "string" then
        if old.kind == 2 then return false end
        old.kind, old.chunk, old.pos = 2, 1, 1
        return true
    end
    local _, stop, a, b, c, d = chunk:find(PACK.OLDER[old.kind], old.pos)
    if stop == nil then
        old.chunk, old.pos = old.chunk + 1, 1
        return true
    end
    old.pos = stop + 1
    local id, unit, at = tonumber(a), tonumber(d and c or b), old.at + tonumber(d or c)
    if unit < w.reach or at < old.floor or w.pairs >= old.cap then return true end
    local dt = at - w.firstAnswerAt
    if old.kind == 1 and w.items[id] == nil then
        w.items[id], w.itemDt[id] = unit, dt
        PACK.file(w.itemBuckets, id, id)
    elseif old.kind == 2 and w.variantUnit[a .. ":" .. b] == nil then
        PACK.variant(w, a .. ":" .. b, id, tonumber(b), unit, dt)
    else
        return true
    end
    w.pairs = w.pairs + 1
    pack.shift = math.max(pack.shift, -dt)
    return true
end

function PACK.flush(pack)
    if #pack.buffer == 0 then return end
    local chunks = pack.chunks[pack.kind]
    chunks[#chunks + 1] = table.concat(pack.buffer, ",")
    pack.buffer = {}
end

-- True once every pair is packed. `%.0f` for the copper, because the client's `%d` passes a number
-- through 32 bits.
function PACK.turn(pack, limit, budget)
    local w = pack.w
    local from, count = millis(), 0
    while count < limit do
        if pack.old ~= nil then
            if not PACK.older(pack) then pack.old = nil end
        elseif pack.list == nil then
            if pack.orders == nil then
                pack.orders = { PACK.order(w.itemBuckets), PACK.order(w.variantBuckets) }
            end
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
                buffer[#buffer + 1] = ("%d:%.0f:%d"):format(entry, w.items[entry],
                    pack.shift + w.itemDt[entry])
            else
                buffer[#buffer + 1] = ("%d:%d:%.0f:%d"):format(entry[1], entry[2],
                    w.variantUnit[entry[3]], pack.shift + w.variantDt[entry[3]])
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

-- Keeps `PAGE_SCAN_KEEP` markets; the oldest go first.
function PACK.assign(pack)
    local self, w = pack.self, pack.w
    if w.revoked or ask(self, "ScanSweepAllowed", w.region) ~= true
        or ask(self, "RulesetAgrees", w.region) == false
    then
        return false
    end
    local store = storeTable(self)
    if store == nil then return false end
    store[pack.key] = { at = w.firstAnswerAt - pack.shift, endedAt = pack.endedAt,
        complete = pack.reason == "finished", reason = pack.reason, keys = w.keyCount,
        gameVersion = w.version, pairsPacked = pack.chunks[1], variantPairsPacked = pack.chunks[2] }
    local held = {}
    for key, envelope in pairs(store) do
        local at = type(envelope) == "table" and tonumber(envelope.endedAt) or nil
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

-- True while more is left to pack; with `atOnce` nothing is.
function PACK.step(atOnce)
    local pack = K.pack
    if pack == nil then return false end
    local limit = atOnce and math.huge
        or math.max(1, math.floor(number(BBB.AH_WALK_ROWS_PER_TURN, 500)))
    local budget = atOnce and math.huge or number(BBB.AH_WALK_WORK_BUDGET_MS, 2)
    if not PACK.turn(pack, limit, budget) then return true end
    K.pack = nil
    if not PACK.assign(pack) then PACK.lost(pack.self) end
    return false
end

-- Start packing a walk that keeps what it read: its first turn now, the rest on frames.
-- `shift` is how far the oldest pair stands before the walk's first answer, in seconds: the
-- stored reading is dated by that pair, and every offset counts from it.
function PACK.start(self, w, reason)
    local store = storeTable(self)
    if store == nil then return false end
    K.pack = { self = self, w = w, key = w.key, reason = reason,
        endedAt = ask(self, "ServerNow") or w.firstAnswerAt,
        buckets = { w.itemBuckets, w.variantBuckets }, orders = nil,
        old = PACK.olderOf(store, w, w.key, reason), shift = 0,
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
    -- Keeps nothing if scanning was switched off meanwhile, or if the ruleset now reads as another
    -- market (a Hardcore character can look normal at login).
    if w.keyCount > 0 and w.firstAnswerAt ~= nil and not w.revoked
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

--- A /reload fires PLAYER_LOGOUT too, and draws no frame after it.
function BBB:OnBrowseWalkLogout()
    finish(self, "closed")
    PACK.step(true)
end

-- Whether the desktop app's policy turns market collection off.
local function marketRevoked(self)
    local p = rawget(self, "appInfo")
    return type(p) == "table" and p.marketCollectionEnabled == false
end

--- The desktop app's policy changed. Switching collection off drops the walk under way and any
--- pack, even if a later policy switches it on again. One that was already off when the walk began
--- does not.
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

-- Ends the walk over a page it will not read, and lets that request go.
local function endPage(self, record, word)
    record.ending, record.rows = word, nil
    if record.requestId ~= nil then pcall(self.AHCancel, self, record.requestId, "cancelled") end
    if K.walk ~= nil then finish(self, word) end
end

-- The coordinator's end of a page: its rows are the walk's to read, or the walk ends. A page
-- whose request a player's search took the place of, or another lane's cancel took down, is out
-- all the same: it stays the walk's (`loose`), its rows heard from the list's own event.
local function pageDone(self, record, ok, reason)
    local w = K.walk
    if w == nil or w.pending ~= record then return end
    w.pending = nil
    if ok and record.rows ~= nil then
        w.pages = w.pages + 1
        w.rows, w.next, w.rowDt = record.rows, 1, record.dt
        w.full = record.full == true
        return
    end
    if record.ending ~= nil then return finish(self, record.ending) end
    if not record.issued then return finish(self, "failed") end
    if reason == "timeout" then return finish(self, "timeout") end
    if reason == "ah_closed" or reason == "invalidated_generation" then
        return finish(self, "closed")
    end
    if reason == "combat" then return finish(self, "combat") end
    w.pending, record.requestId, record.loose = record, nil, true
end

-- For an answer that arrives inside our own call, before its id is known.
local function activeId(self)
    local active = ask(self, "AHActiveRequest")
    return type(active) == "table" and active.id or nil
end

-- A browse event is the walk's page once the page's own message has gone out, where nobody
-- else called the browse family and it is the event the call asks for. The client may fire it
-- before or after its answer event, which is not waited for. A further page is the rows its
-- event carries: the list itself is built whole at every read, so it is read once.
local function onBrowse(self, event, payload)
    local w = K.walk
    if w == nil then return end
    local record = w.pending
    if record == nil or not record.sentSeen then
        w.dirty = true
        return
    end
    if event == BROWSE_FAILURE then return endPage(self, record, "failed") end
    local id = record.requestId or (K.issuing and activeId(self)) or nil
    if id == nil and not record.loose then return endPage(self, record, "raced") end
    if w.replaced then return endPage(self, record, "replaced") end
    if (event == BROWSE_ADDED) ~= (record.more == true) then
        return endPage(self, record, "raced")
    end
    local rows = payload
    if not record.more then rows = browseList() end
    if type(rows) ~= "table" then return endPage(self, record, "raced") end
    record.full = hasFull()
    -- A page with nothing on it, of a list the house calls unfinished, would be asked for ever.
    if #rows == 0 and not record.full then return endPage(self, record, "failed") end
    if not record.more then w.firstKey = keyText(rows[1]) end
    w.cursor = w.cursor + #rows
    local now = whole(ask(self, "ServerNow"), 0, 2 ^ 53) or 0
    if w.firstAnswerAt == nil then w.firstAnswerAt = now end
    record.rows = rows
    record.dt = math.max(0, math.min(PAGE_SCAN_MAX_SECONDS, now - w.firstAnswerAt))
    if record.loose then return pageDone(self, record, true) end
    if ask(self, "AHRequestAnswered", id, event) ~= true and K.walk == w
        and w.pending == record then
        endPage(self, record, "raced")
    end
end

-- Whether the list is still the walk's, after a browse event heard between two of its pages.
-- The client refreshes its rows under that event after any item search, so where the calls the
-- hooks heard account for every message gone out meanwhile it is; else the list is read, whole:
-- as long as the walk left it, under the same first key.
local function listStands(w)
    if w.sent <= w.called then return true end
    local list = browseList()
    return list ~= nil and #list == w.cursor and keyText(list[1]) == w.firstKey
end

local function sendPage(self, w)
    local ns = house()
    local more = w.pages > 0
    local record = { more = more, sentSeen = false, askedAt = clock() }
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
        -- The walk ended inside the call, before the id was stored, so the request is let go here.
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
end

-- Answers false where the row would pass the bound. A key read twice keeps its later reading.
local function takeRow(self, w, row, ctx)
    if type(row) ~= "table" or type(row.itemKey) ~= "table" then return true end
    local key = row.itemKey
    local itemId = whole(key.itemID, 1, INT_MAX)
    local suffix, pet = cell(key.itemSuffix), cell(key.battlePetSpeciesID)
    local unit = whole(row.minPrice, 1, PAGE_SCAN_MAX_UNIT)
    if itemId == nil or suffix == nil or pet == nil or unit == nil then return true end
    w.reach = math.max(w.reach, unit)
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

-- Nothing is sent until the page is read.
local function readTurn(self, w)
    local rows = w.rows
    local retail = w.version == "retail"
    local ctx = { forever = w.version == "forever", dt = w.rowDt or 0,
        cap = capped(BBB.AH_WALK_MAX_KEYS, PAGE_SCAN_MAX_PAIRS),
        priceable = retail and shared.ownScanPriceable or nil,
        reader = retail and shared.itemClassReader() or nil }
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

-- The stops that need no message, asked while pages are still to ask: the switch, the lane, the
-- house, the bounds, a list replaced, the allowance free again.
local function endWord(self, w, now)
    if BBB.AH_WALK_ENABLED == false then return "disabled" end
    -- Permission can be withdrawn during a walk, and then nothing is kept.
    if w.revoked or ask(self, "ScanSweepAllowed", w.region) ~= true then return "failed" end
    if ask(self, "IsAuctionHouseOpen") == false then return "closed" end
    if w.replaced then return "replaced" end
    if now - w.startedAt >= capped(BBB.AH_WALK_MAX_SECONDS, PAGE_SCAN_MAX_SECONDS) then
        return "bound"
    end
    -- The walk stands in for a spent allowance alone (BrowseWalkOffered's "free"): once it
    -- refills, the whole-market scan is the press's again.
    local wait = ask(self, "ReplicateThrottleWait")
    if type(wait) ~= "number" or wait <= 0 then return "free" end
    return nil
end

-- One frame of the walk: at most one read turn or one message. A walk that waits, for its page,
-- the gate, the pace or a hold, reads what it waits on a few times a second; what lets it send
-- is always read in the frame that sends.
local function step(self)
    local w = K.walk
    if w == nil then return end
    local now = clock()
    if not gateOpen() then
        K.gateOpenSince = nil
    elseif K.gateOpenSince == nil then
        K.gateOpenSince = now
    end
    if w.rows ~= nil then return readTurn(self, w) end
    if w.full then return finish(self, "finished") end
    local waits = w.pending ~= nil or drawnHold(w.hold) or paceWord(now) ~= nil
    if waits and w.lookedAt ~= nil
        and now - w.lookedAt < number(BBB.AH_WALK_HOLD_READ_EVERY, 0.25) then
        return
    end
    w.lookedAt = now
    local word = endWord(self, w, now)
    if word ~= nil then return finish(self, word) end
    if w.pending ~= nil then
        -- The coordinator keeps no deadline for a page it let go.
        if w.pending.loose and now - w.pending.askedAt >= number(BBB.AH_WALK_PAGE_TIMEOUT, 30) then
            return finish(self, "timeout")
        end
        return
    end
    if w.pages >= math.floor(number(BBB.AH_WALK_MAX_PAGES, 1000)) then
        return finish(self, "bound")
    end
    local hold = holdWord(self, now)
    if hold ~= w.hold then
        local drawn = drawnHold(hold) or drawnHold(w.hold)
        w.hold = hold
        if drawn then notify(self) end
    end
    if hold ~= nil then return end
    if w.pages > 0 and w.dirty then
        if not listStands(w) then return finish(self, "interleaved") end
        w.dirty = false
    end
    w.sent, w.called = 0, 0
    return sendPage(self, w)
end

-- ── Events ──────────────────────────────────────────────────────────────────

-- Every sender's messages are counted while the house is open.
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
    if w ~= nil then
        w.called = w.called + 1
        if BROWSE_FAMILY[name] then w.replaced = true end
    end
    -- Our own lanes call inside the coordinator's span, and `holdWord` covers them.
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
            if w.pending ~= nil and not w.pending.sentSeen then
                w.pending.sentSeen = true
            else
                w.sent = w.sent + 1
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
    if event == DROPPED then
        -- A page is never asked for again after a drop.
        local record = K.walk ~= nil and K.walk.pending or nil
        if record ~= nil and record.sentSeen then endPage(self, record, "failed") end
        return
    end
    onBrowse(self, event, first)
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

-- The stored walk is looked up on every read, so a removed or newer one closes this reader. Chunks
-- are decoded on demand and only the last few kept.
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

-- The first entry's item id, and its bonus for a variant.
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

-- Binary search: chunks are in item id order, a variant's then in bonus order.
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

-- Keyed by item id, or by "item:bonus" for a variant.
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
--- false and the word ("running" while a walk reads or is being saved). Retail and WoW Forever
--- at the player's own faction house, a lane the install may sweep, and the account's
--- allowance spent, whoever spent it and whatever it refreshed here.
function BBB:BrowseWalkOffered()
    if BBB.AH_WALK_ENABLED == false then return false, "disabled" end
    if version(self) == nil or ask(self, "ReplicateLaneSupported") ~= true then
        return false, "edition"
    end
    if not callable(self.ScanSectionView) then return false, "surface" end
    if not clientReady() then return false, "client" end
    if ask(self, "IsAuctionHouseOpen") ~= true then return false, "closed" end
    -- Retail's house is one market for both factions; WoW Forever's belongs to a faction, which
    -- must be read as such.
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
    if type(wait) ~= "number" or wait <= 0 then return false, "free" end
    return true
end

function BBB:StartBrowseWalk()
    local offered, word = self:BrowseWalkOffered()
    if offered ~= true then return false, word end
    local frame = ensureFrame(self)
    if frame == nil then return false, "client" end
    local key, region = marketKey(self)
    -- `reach`: the highest price read; `dirty`: a browse event heard between two pages; `sent`
    -- and `called`: messages gone out and calls heard since the last page was asked, the walk's
    -- own aside.
    K.walk = { key = key, region = region, version = version(self), startedAt = clock(), pages = 0,
        cursor = 0, underRevocation = marketRevoked(self) or nil,
        firstKey = nil, firstAnswerAt = nil, keyUnit = {}, keyDt = {}, keyCount = 0,
        itemKeys = {}, items = {}, itemDt = {}, itemBuckets = {}, variantUnit = {},
        variantDt = {}, variantBuckets = {}, pairs = 0, pending = nil, rows = nil,
        next = 1, full = false, reach = 0, dirty = false, sent = 0, called = 0, replaced = false,
        hold = nil, lookedAt = nil }
    K.last = nil
    installHooks()
    if callable(self.AddEventListener) then
        pcall(self.AddEventListener, self, "PLAYER_LOGOUT", "OnBrowseWalkLogout", LOGOUT_PRIORITY)
    end
    listenToVisit(true)
    for _, event in ipairs(WALK_EVENTS) do pcall(frame.RegisterEvent, frame, event) end
    frame:SetScript("OnUpdate", function()
        if not pcall(step, self) then pcall(finish, self, "failed") end
    end)
    notify(self)
    if not pcall(step, self) then finish(self, "failed") end
    return true
end

--- Nil with no walk running. `phase` is "asked", "reading" or "held", and `hold` the reason for the
--- last.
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

--- How the last walk of this session ended, as a copy.
function BBB:BrowseWalkLastVerdict()
    local last = K.last
    if last == nil then return nil end
    local out = {}
    for field, value in pairs(last) do out[field] = value end
    return out
end

--- The price and its time from this market's last kept walk, for the item tooltip only. With
--- `variant` the answer is that variant's own figure, never the item's.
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
