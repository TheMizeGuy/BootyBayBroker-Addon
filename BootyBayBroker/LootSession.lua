-- LootSession.lua — what the character looted this session and what it is worth: the
-- capture (what loot windows and won rolls put in the carried bags, and the coin picked
-- up), the per-character store, the session's clock and the reading the session frame
-- paints. Retail and WoW Forever only: `_Mainline.toc` alone lists this file.
--
-- Reads only. It takes no loot, rolls on nothing, moves no item or money, searches
-- nothing, prints nothing and sends nothing anywhere; no chat text is read. Prices are
-- read only through BBB:StackSaleFigures and BBB:DisenchantFigures (the player's own
-- sources), as each reading asks. How a looted item counts is one rule, L.worth, which the
-- farm page's This session asks too (BBB:LootedWorth): goods at auction, gear and greys at
-- what a vendor pays, and what the player chose for an item before either.
-- What reached the bags is proven by the carried count of what a window named, never more
-- than the slots the player took held; a gain at a counter, just after one, or from a
-- container opened from the bags is never loot. A value the client marks secret costs
-- that datum, never an error. The figure-carrying reads are on BBB._lootSessionShared,
-- which the frame takes at load; BBB:LootSessionReset and BBB:LootSessionListen carry no
-- figure.

local _, BBB = ...

-- The check on the size of the saved data reads both numbers from these lines.
local LOOT_SESSION_MAX_KEYS = 200
local LOOT_SESSION_LINK_BYTES = 255
local LOOT_WINDOW_MAX_PICKS = 200

-- AppData.lua loads after this file and may switch the session off.
if BBB.LOOT_SESSION_ENABLED == nil then BBB.LOOT_SESSION_ENABLED = true end

local L = {
    PER_HOUR_FLOOR_SECONDS = 300,
    -- The item classes that count at what a vendor pays: Enum.ItemClass Weapon and Armor.
    GEAR = { [2] = true, [4] = true },
    -- The letters the ways an item can count are kept under.
    WAYS = { a = "auction", v = "vendor", x = "out" },
    LETTERS = { auction = "a", vendor = "v", out = "x" },
    -- A login this soon after the character was left goes on with its session.
    RESUME_SECONDS = 1800,
    -- A wait between two gains longer than this is left out of the time; no limit makes one of the
    -- shorter kind too long.
    WAIT_SECONDS = 900, WAIT_LEAST = 300,
    -- Undo after a Reset: offered from a moment after it, so that a double click never takes itself
    -- back, and for this long.
    UNDO_SETTLE = 1, UNDO_SECONDS = 120,
    -- The share of all a run brought that has to come from one zone for the farms there to call it theirs, and
    -- the parts a saved share is counted in.
    ONE_ZONE = 0.95, SHARE_PARTS = 10000,
    -- What stops the clock where the client says yes to it, or will not say.
    HALTS = { "UnitIsDeadOrGhost", "UnitOnTaxi" },
    ZONE_BYTES = 80, MAX_MAP = 65535,
    -- How long a closed window's bag updates still count.
    SETTLE_SECONDS = 5,
    COUNTER_GRACE_SECONDS = 2,
    COIN_SIGNAL_SECONDS = 2,
    ROLL_GRACE_SECONDS = 30,
    ROLL_DEFAULT_SECONDS = 60,
    SALVAGE_SECONDS = 10,
    MAX_LOOT_SLOTS = 64,
    MAX_SLOTS = 4096,
    MAX_QTY = 1000000,
    MAX_COUNT = 10000000,
    MAX_WHOLE = 2 ^ 31 - 1,
    MAX_COPPER = 2 ^ 53 - 1,
    MAX_ID = 2 ^ 31 - 1,
    PLACE_MAX = 4096,
    -- How wide the window was at the least while it hung by its left corner (L.adopt).
    ADOPTED_WIDTH = 240,
    MAX_HELD = 16,
    -- Bounds on entries in flight, so a burst of windows or rolls does not make every settle walk
    -- them all.
    MAX_PENDING = 8,
    MAX_ROLLS = 40,
    MAX_LINKS = 1000,
    -- Enum.LootSlotType.
    SLOT_ITEM = 1,
    SLOT_MONEY = 2,
    -- Disenchant, mill, prospect: each turns goods already held into others.
    SALVAGE_SPELLS = { [13262] = true, [51005] = true, [31252] = true },
    -- Windows where a gain in the bags or the purse is never loot.
    COUNTERS = {
        MERCHANT_SHOW = { "merchant", true }, MERCHANT_CLOSED = { "merchant", false },
        MAIL_SHOW = { "mail", true }, MAIL_CLOSED = { "mail", false },
        TRADE_SHOW = { "trade", true }, TRADE_CLOSED = { "trade", false },
        BANKFRAME_OPENED = { "bank", true }, BANKFRAME_CLOSED = { "bank", false },
        GUILDBANKFRAME_OPENED = { "guildBank", true },
        GUILDBANKFRAME_CLOSED = { "guildBank", false },
        AUCTION_HOUSE_SHOW = { "auction", true }, AUCTION_HOUSE_CLOSED = { "auction", false },
    },
    window = nil,
    pending = {},
    -- Every carried key's count from the last walk, and whether the bags changed since.
    tally = nil,
    dirty = true,
    explained = {},
    counters = {},
    held = {},
    signals = {},
    entered = false,
    inWorld = false,
    away = false,
    frac = 0,
    zones = {},
    listeners = {},
    -- The link each key was last looted with, by which the farm page's keys are valued: what is looted
    -- while the session is paused is in no store.
    links = {}, linked = 0,
    kinds = {},
}

-- ── Client reads ────────────────────────────────────────────────────────────

function L.callable(value) return type(value) == "function" end

function L.plain(value) return BBB.PlainValue(value) end

function L.int(value, lo, hi)
    value = BBB.PlainValue(value)
    if type(value) ~= "number" or value ~= value or value < lo or value > hi
        or value ~= math.floor(value) then
        return nil
    end
    return value
end

local function pack(...) return { n = select("#", ...), ... } end

-- A pcall'd client call: its returns packed with their count `n`, or nil.
function L.call(fn, ...)
    if not L.callable(fn) then return nil end
    local results = pack(pcall(fn, ...))
    if not results[1] then return nil end
    local out = { n = results.n - 1 }
    for i = 2, results.n do out[i - 1] = results[i] end
    return out
end

function L.first(fn, ...)
    local results = L.call(fn, ...)
    return results and BBB.PlainValue(results[1])
end

function L.now()
    local now = BBB.PlainValue(BBB.ClientCall(rawget(_G, "GetTime")))
    if type(now) ~= "number" or now ~= now or now == math.huge then return 0 end
    return now
end

function L.serverNow()
    local ok, now = pcall(BBB.ServerNow, BBB)
    if not ok then return nil end
    return L.int(now, 1, L.MAX_WHOLE)
end

function L.money()
    return L.int(BBB.ClientCall(rawget(_G, "GetMoney")), 0, L.MAX_COPPER)
end

-- The balance can read 0 at login before the server delivers it, so 0 is no baseline.
function L.baseline()
    local copper = L.money()
    if copper == 0 then return nil end
    return copper
end

function L.readAway()
    return L.plain(L.first(rawget(_G, "UnitIsAFK"), "player")) == true
end

-- ── Keys ────────────────────────────────────────────────────────────────────

function L.linkId(link)
    local containers = BBB.Containers
    local parse = type(containers) == "table" and containers.ParseItemLink or nil
    if type(link) ~= "string" or not L.callable(parse) then return nil end
    local ok, id = pcall(parse, link)
    if not ok then return nil end
    return L.int(id, 1, L.MAX_ID)
end

function L.variantOf(id, link)
    local containers = BBB.Containers
    local read = type(containers) == "table" and containers.PriceVariantOf or nil
    if type(link) ~= "string" or not L.callable(read) then return nil end
    -- Asked first because it is cheaper than parsing the link.
    local rolls = BBB.ItemRollsSuffixes
    if L.callable(rolls) then
        local listed, never = pcall(rolls, BBB, id)
        if listed and never == false then return nil end
    end
    local ok, variant, linkId = pcall(read, link)
    if not ok or linkId ~= id then return nil end
    return L.int(variant, 1, L.MAX_ID)
end

-- The item id, or "<id>:<variant>" for the WoW Forever version the link names.
function L.key(id, link)
    local variant = L.variantOf(id, link)
    if variant == nil then return id end
    return id .. ":" .. variant
end

function L.keyParts(key)
    if type(key) == "number" then return L.int(key, 1, L.MAX_ID), nil end
    if type(key) ~= "string" then return nil end
    local id, variant = key:match("^(%d+):(%d+)$")
    id, variant = tonumber(id), tonumber(variant)
    if id == nil or variant == nil then return nil end
    return L.int(id, 1, L.MAX_ID), L.int(variant, 1, L.MAX_ID)
end

-- ── The carried bags ────────────────────────────────────────────────────────

function L.walk(containers, api, tally)
    local walked, record = 0, {}
    for _, bag in ipairs(containers.carriedBags()) do
        local slots = containers.slotCountOf(api, bag, L.MAX_SLOTS)
        for slot = 1, slots do
            walked = walked + 1
            if walked > L.MAX_SLOTS then return end
            local held = containers.readSlot(api, bag, slot, record)
            local id = held and L.int(held.itemId, 1, L.MAX_ID)
            if id ~= nil and held.count > 0 then
                local key = L.key(id, held.link)
                tally[key] = (tally[key] or 0) + held.count
            end
        end
    end
end

-- Read once per entry into the world.
function L.carriedSet()
    if L.carried ~= nil then return L.carried end
    local containers = BBB.Containers
    local read = type(containers) == "table" and containers.carriedBags or nil
    if not L.callable(read) then return nil end
    local ok, list = pcall(read)
    if not ok or type(list) ~= "table" then return nil end
    local set = {}
    for _, bag in ipairs(list) do set[bag] = true end
    L.carried = set
    return set
end

-- `BAG_UPDATE` also fires for bank bags and the keyring, which need no new walk. A bag that cannot
-- be read is taken as carried.
function L.onBagUpdate(bag)
    local id = L.int(bag, -1000, 1000)
    local carried = L.carriedSet()
    if id == nil or carried == nil or carried[id] then L.dirty = true end
end

-- Every carried key's count, or nil where the bags cannot be read. They are walked again only after
-- a change. Callers share this table and must not write to it.
function L.counts()
    if not L.dirty and L.tally ~= nil then return L.tally end
    local containers = BBB.Containers
    if type(containers) ~= "table" or not L.callable(containers.readApi) then return nil end
    local ok, api = pcall(containers.readApi)
    if not ok or api == nil then return nil end
    local tally = {}
    if not pcall(L.walk, containers, api, tally) then return nil end
    L.tally, L.dirty = tally, false
    return tally
end

-- The free slots of the bags any item goes in, or nil where the client does not say.
function L.freeSlots()
    local containers, space = BBB.Containers, rawget(_G, "C_Container")
    local read = type(space) == "table" and space.GetContainerNumFreeSlots or nil
    if not L.callable(read) or type(containers) ~= "table" then return nil end
    local bags = L.first(containers.carriedBags)
    if type(bags) ~= "table" then return nil end
    local reagent, free = L.first(containers.reagentBagIndex), 0
    for _, bag in ipairs(bags) do
        if bag ~= reagent then
            local answer = L.call(read, bag)
            local n = answer and L.int(answer[1], 0, L.MAX_SLOTS)
            if n == nil then return nil end
            -- A bag of a special kind (herbs, arrows) has room for that kind alone.
            if (L.int(answer[2], 0, L.MAX_ID) or 0) == 0 then free = free + n end
        end
    end
    return free
end

-- ── The store ───────────────────────────────────────────────────────────────

function L.db(create)
    if not L.callable(BBB.CharacterDb) then return nil end
    local ok, db = pcall(BBB.CharacterDb, create)
    if not ok or type(db) ~= "table" then return nil end
    return db
end

-- A new session's store; `prior`'s, where given, keeps the window on screen.
function L.fresh(prior)
    local store = { v = 1, clock = 0, coin = 0, items = {}, keys = 0, refused = 0 }
    if type(prior) == "table" and prior.open == true then store.open = true end
    return store
end

-- Nil also for a store of another version, which is never written over.
function L.store(create)
    local db = L.db(false)
    local store = db and rawget(db, "lootSession")
    if store ~= nil then
        if type(store) ~= "table" or rawget(store, "v") ~= 1 then return nil end
        if type(store.items) ~= "table" then store.items, store.keys = {}, 0 end
        return store
    end
    if not create then return nil end
    db = L.db(true)
    if db == nil then return nil end
    store = L.fresh(nil)
    db.lootSession = store
    return store
end

-- The store replaced by a new session's, where one this build wrote is held; `kept` leaves the
-- window on screen.
function L.replace(kept)
    local db = L.db(false)
    local prior = db and rawget(db, "lootSession")
    if type(prior) == "table" and rawget(prior, "v") == 1 then
        db.lootSession = L.fresh(kept and prior or nil)
    end
end

-- ── What holds for every character ─────────────────────────────────────────

-- The window's own section of the profile every character shares: whether it is on, its fold, its
-- place and the ways the player chose. nil where there is none, or none may be made.
function L.account(create)
    local ok, section = pcall(function()
        local profile = BBB.db.profile
        local held = profile.lootWindow
        if held == nil and create then
            held = {}
            profile.lootWindow = held
        end
        return held
    end)
    return ok and type(section) == "table" and section or nil
end

-- The ways the player chose, by the key a stack is counted under, decoded once.
function L.picks()
    local account = L.account(false)
    local text = account and rawget(account, "picks") or nil
    if type(text) ~= "string" then text = "" end
    if L.picked == nil or L.pickedText ~= text then
        L.picked, L.pickedText = {}, text
        for key, letter in text:gmatch("([%d:]+)(%a)") do
            local way = L.WAYS[letter]
            key = tonumber(key) or key
            if way ~= nil and L.keyParts(key) ~= nil then L.picked[key] = way end
        end
    end
    return L.picked
end

-- `key` counted `way` from now on ("auction", "vendor" or "out"), or by itself again (nil). The
-- newest stands last. Past the cap the oldest goes whose item is not in this session, though the player
-- made it: a choice is taken back only on the row of an item looted again, so a refusal would leave no
-- way to make room.
function L.setPick(key, way)
    if L.keyParts(key) == nil or (way ~= nil and L.LETTERS[way] == nil) then return false end
    local account = L.account(way ~= nil)
    if account == nil then return way == nil end
    local kept = {}
    for held in L.picksText(account):gmatch("[^,]+") do
        if held:match("^([%d:]+)%a$") ~= tostring(key) then kept[#kept + 1] = held end
    end
    if way ~= nil then kept[#kept + 1] = tostring(key) .. L.LETTERS[way] end
    local store = L.store(false)
    while #kept > LOOT_WINDOW_MAX_PICKS do
        local out = 1
        for i, held in ipairs(kept) do
            local own = held:match("^([%d:]+)%a$")
            if store == nil or store.items[tonumber(own) or own] == nil then
                out = i
                break
            end
        end
        table.remove(kept, out)
    end
    account.picks = #kept > 0 and table.concat(kept, ",") or nil
    L.tell("worth")
    L.notify()
    return true
end

function L.picksText(account)
    local text = rawget(account, "picks")
    return type(text) == "string" and text or ""
end

function L.countKeys(items)
    local n = 0
    for _ in pairs(items) do n = n + 1 end
    return n
end

function L.tell(...)
    for _, fn in ipairs(L.listeners) do pcall(fn, ...) end
end

-- The link `key` was looted with, for as long as the client runs.
function L.keepLink(key, link)
    if type(link) ~= "string" or #link > LOOT_SESSION_LINK_BYTES then return end
    if L.links[key] == nil then
        if L.linked >= L.MAX_LINKS then L.links, L.linked = {}, 0 end
        L.linked = L.linked + 1
    end
    L.links[key] = link
end

-- `n` more of `key` in `store`; a kind past the cap is refused and counted.
function L.put(store, key, link, n)
    local entry = store.items[key]
    if type(entry) ~= "table" then
        local keys = L.int(store.keys, 0, LOOT_SESSION_MAX_KEYS) or L.countKeys(store.items)
        if keys >= LOOT_SESSION_MAX_KEYS then
            store.refused = math.min(L.MAX_WHOLE, (L.int(store.refused, 0, L.MAX_WHOLE) or 0) + n)
            return
        end
        entry = { n = 0 }
        if type(link) == "string" and #link <= LOOT_SESSION_LINK_BYTES then entry.link = link end
        store.items[key] = entry
        store.keys = keys + 1
    end
    entry.n = math.min(L.MAX_COUNT, (L.int(entry.n, 0, L.MAX_COUNT) or 0) + n)
end

-- `credit` more of `key`. What was looted while the session was paused (`idle`) is told to the
-- listeners, for the record of what goods cost and where gold came from, and left out of this count.
function L.add(key, link, credit, idle)
    L.keepLink(key, link)
    if not idle then
        local store = L.store(true)
        if store == nil then return false end
        L.put(store, key, link, credit)
    end
    L.tell("item", key, credit)
    return true
end

function L.addCoin(copper, idle)
    L.tell("coin", copper)
    if idle then return end
    local store = L.store(true)
    if store == nil then return end
    store.coin = math.min(L.MAX_COPPER, (L.int(store.coin, 0, L.MAX_COPPER) or 0) + copper)
    L.gained({ coin = copper })
    L.notify()
end

-- ── The clock ───────────────────────────────────────────────────────────────

-- The time is kept in two parts: `clock`, what counts up to the last gain, and `wait`, the stretch
-- since, which joins it at the next gain. A wait longer than the limit is left out, and the clock
-- then stands `still` at the last gain until the next one. `walk` marks the wait the player's Start
-- began, which no gain came before.

function L.paused()
    local store = L.store(false)
    return store ~= nil and store.paused == true
end

-- Whether the player is dead or on a flight: a plain false, nothing or no such call says no.
function L.halted()
    for _, name in ipairs(L.HALTS) do
        local read = rawget(_G, name)
        if L.callable(read) then
            local ok, answer = pcall(read, "player")
            if not ok or (type(answer) ~= "nil" and L.plain(answer) ~= false) then return true end
        end
    end
    return false
end

-- Whether the player stands in an instance, or nil where the client does not say.
function L.inInstance()
    local read = rawget(_G, "IsInInstance")
    if not L.callable(read) then return false end
    local ok, inside = pcall(read)
    if not ok then return nil end
    if type(inside) == "nil" then return false end
    inside = L.plain(inside)
    if type(inside) == "boolean" then return inside end
    return nil
end

-- Whether a wait this long is no farming where the player stands: never in an instance, past
-- WAIT_SECONDS anywhere else, and between two gains (no `walk`) past the farm page's own limit beside a
-- kill area its list holds (WoW Forever).
function L.tooLong(wait, walk)
    if wait <= L.WAIT_LEAST or L.inInstance() ~= false then return false end
    if wait > L.WAIT_SECONDS then return true end
    if walk then return false end
    local limit = L.int(L.first(BBB.FarmWaitLimit, BBB), 1, L.WAIT_SECONDS)
    return limit ~= nil and wait > limit
end

function L.running()
    local store = L.store(false)
    return store ~= nil and store.started == true and store.paused ~= true and store.still ~= true
        and L.inWorld and not L.away and next(L.counters) == nil and not L.halted()
end

-- The stretch since the last gain, in whole seconds.
function L.waited(store)
    local wait = L.int(store.wait, 0, L.MAX_WHOLE) or 0
    if L.runningSince ~= nil then
        wait = wait + math.floor(math.max(0, L.now() - L.runningSince + L.frac))
    end
    return wait
end

function L.bank()
    if L.runningSince == nil then return end
    local span = L.now() - L.runningSince + L.frac
    L.runningSince = nil
    if span < 0 then span = 0 end
    local whole = math.floor(span)
    L.frac = span - whole
    local store = L.store(false)
    if store then
        store.wait = math.min(L.MAX_WHOLE, (L.int(store.wait, 0, L.MAX_WHOLE) or 0) + whole)
    end
end

-- A wait found too long: left out, the clock standing until the next gain.
function L.lull(store)
    if store.started ~= true or store.still == true
        or not L.tooLong(L.waited(store), store.walk == true) then
        return
    end
    store.wait, store.still = nil, true
    L.runningSince, L.frac = nil, 0
end

function L.syncClock()
    local running = L.running()
    if running and L.runningSince == nil then
        L.runningSince = L.now()
    elseif not running and L.runningSince ~= nil then
        L.bank()
    end
end

-- Something that can stop the clock, or the zone, moved. The window hears of it where the time goes on,
-- which it would draw only with the next loot, and of a new zone before the first loot, while its rows
-- are the runs made there.
function L.onMoved(event)
    local ran, store = L.runningSince ~= nil, L.store(false)
    L.syncClock()
    if (L.runningSince ~= nil and not ran) or (L.inWorld and event == "ZONE_CHANGED_NEW_AREA"
        and (store == nil or store.started ~= true)) then
        L.notify()
    end
end

-- The seconds of `store` that count so far.
function L.seconds(store)
    return math.min(L.MAX_WHOLE, (L.int(store.clock, 0, L.MAX_WHOLE) or 0) + L.waited(store))
end

-- A gain of the session's, `part` of it as L.vote takes one: the wait before it joins the clock, and the
-- next one begins.
function L.gained(part)
    local store = L.store(false)
    if store == nil then return end
    if store.started == true then
        L.bank()
        L.lull(store)
        store.clock = L.seconds(store)
    end
    store.started, store.wait, store.still, store.walk = true, nil, nil, nil
    local zone, map = L.here()
    L.vote(store, zone, map, 1, part)
    L.syncClock()
end

-- The session's seconds, or nil before its first counted gain or the player's Start. What stops the
-- clock is read again here: the client can say so later than the event that tells of it.
function L.clockNow()
    local store = L.store(false)
    if store == nil or store.started ~= true then return nil end
    L.syncClock()
    L.lull(store)
    return L.seconds(store)
end

-- The zone the client says the player stands in and its map, each nil where it says none.
function L.here()
    local zone = L.plain(L.first(rawget(_G, "GetRealZoneText")))
    if type(zone) ~= "string" or zone == "" or #zone > L.ZONE_BYTES then zone = nil end
    local maps = rawget(_G, "C_Map")
    local map = type(maps) == "table" and L.first(maps.GetBestMapForUnit, "player") or nil
    return zone, L.int(map, 1, L.MAX_MAP)
end

-- `n` more of `store`'s gains came from `zone`: the `coin` of `part` and its `items` by key. The zone that gave
-- the most is saved with its count, and at a logout with its share of all that was looted (L.share); the others'
-- are session memory alone, so a /reload keeps the leader (L.lead) and starts the rest over.
function L.vote(store, zone, map, n, part)
    if zone == nil then return end
    local zones, leader = L.zones, store.zone
    local held = zones[zone] or { n = 0, coin = 0, items = {} }
    zones[zone] = held
    held.n, held.map, held.coin = math.min(L.MAX_WHOLE, held.n + n), held.map or map, held.coin + (part.coin or 0)
    for key, units in pairs(part.items or {}) do held.items[key] = (held.items[key] or 0) + units end
    local led = leader ~= nil and zones[leader] or nil
    if led == nil or led == held or held.n > led.n then
        store.zone, store.map, store.votes = zone, held.map, held.n
    end
end

-- The zone a session of the saved file is named by counts on: it gave its saved share of each item and of the
-- coin held then, so that prices which moved since value it and all the rest alike.
function L.lead(store)
    if store.zone == nil then return end
    local part, items = (L.int(store.share, 0, L.SHARE_PARTS) or 0) / L.SHARE_PARTS, {}
    for key, entry in pairs(store.items) do
        items[key] = part * (type(entry) == "table" and L.int(entry.n, 1, L.MAX_COUNT) or 0)
    end
    L.zones[store.zone] = { n = L.int(store.votes, 0, L.MAX_WHOLE) or 0, map = store.map,
        coin = part * (L.int(store.coin, 0, L.MAX_COPPER) or 0), items = items }
end

-- The share of what the session brought that came from the zone it is named by, both as `reading` values them;
-- nil where that is not known, or nothing it holds is worth anything.
function L.share(store, reading)
    local held, all = store.zone ~= nil and L.zones[store.zone] or nil, reading.items + reading.coin
    if held == nil or all <= 0 then return nil end
    local sum = held.coin
    for _, row in ipairs(reading.rows) do
        sum = sum + (row.value or 0) * math.min(1, (held.items[row.key] or 0) / row.n)
    end
    return math.min(1, sum / all)
end

-- The player's own press on the clock: started before the first loot, paused, or on again.
function L.pressClock()
    local store = L.store(true)
    if store == nil then return false end
    if store.started ~= true then
        store.started, store.walk, store.paused = true, true, nil
    elseif store.paused == true then
        store.paused, store.still = nil, nil
    else
        -- What has reached the bags by now was looted before the press.
        L.settle()
        L.bank()
        store.paused = true
    end
    L.syncClock()
    L.tell("clock")
    L.notify()
    return true
end

--- Whether the player paused the session: the farm page's count rests with it.
function BBB:LootSessionPaused() return L.paused() end

--- Whether the session that goes on now looted on `map` (a uiMap id), as far as it still knows its zones: what
--- it brings there is no finished run yet.
function BBB:LootSessionOn(map)
    local store = L.store(false)
    if map == nil or store == nil or store.started ~= true then return false end
    if store.map == map then return true end
    for _, held in pairs(L.zones) do if held.map == map then return true end end
    return false
end

-- The time and the zones of a session that is over.
function L.forgetTime()
    L.runningSince, L.frac, L.zones = nil, 0, {}
end

function L.forget()
    L.window, L.pending, L.explained = nil, {}, {}
    L.held, L.signals = {}, {}
    L.coinWindow, L.itemWindowClosedAt = nil, nil
    L.forgetTime()
end

-- ── Counters ────────────────────────────────────────────────────────────────

-- Whether a gain now belongs to a counter or a quest turned in, not to loot.
function L.busy(now)
    if next(L.counters) ~= nil then return true end
    local closed, quest = L.counterClosedAt, L.questAt
    return (closed ~= nil and now - closed <= L.COUNTER_GRACE_SECONDS)
        or (quest ~= nil and now - quest <= L.COUNTER_GRACE_SECONDS)
end

function L.onCounter(event)
    local entry = L.COUNTERS[event]
    if entry[2] then
        L.counters[entry[1]] = true
        L.held = {}
    else
        L.counters[entry[1]] = nil
        L.counterClosedAt = L.now()
    end
    L.onMoved(event)
    L.tell("counter", next(L.counters) ~= nil)
end

function L.onQuestTurnedIn()
    L.questAt = L.now()
    L.held = {}
end

-- ── Loot windows ────────────────────────────────────────────────────────────

function L.lootCount()
    local n = L.int(L.first(rawget(_G, "GetNumLootItems")), 0, L.MAX_WHOLE) or 0
    if n > L.MAX_LOOT_SLOTS then n = L.MAX_LOOT_SLOTS end
    return n
end

function L.slotType(slot)
    return L.int(L.first(rawget(_G, "GetLootSlotType"), slot), 0, 255)
end

-- Whether a drop the game marks as a quest's (one an open quest asks for among them) is goods all
-- the same: its bind type reads as none that binds it, and a vendor or a held price pays for it.
function L.questGoods(id, link)
    local info = L.call(L.itemCall("GetItemInfo"), link)
    if info == nil or L.int(info[14], 0, 100) == nil or L.neverListable(id) then return false end
    local switched = BBB.IN_GAME_PRICE_DELIVERY_ENABLED and true or false
    local vendor, figures = L.saleFigures(id, link, 1, not switched and "none" or nil)
    return (vendor ~= nil and vendor > 0) or figures ~= nil
end

-- One item slot as the window shows it, or nil for one the session does not count: no
-- link, id or count, or a quest's item that is no goods.
function L.readItem(slot)
    local link = L.plain(L.first(rawget(_G, "GetLootSlotLink"), slot))
    if type(link) ~= "string" or link == "" then return nil end
    local info = L.call(rawget(_G, "GetLootSlotInfo"), slot)
    if info == nil then return nil end
    local qty = L.int(info[3], 1, L.MAX_QTY)
    local id = L.linkId(link)
    if id == nil or qty == nil then return nil end
    if (L.plain(info[7]) == true or L.int(info[8], 1, L.MAX_ID) ~= nil)
        and not L.questGoods(id, link) then
        return nil
    end
    return { key = L.key(id, link), link = link, qty = qty }
end

-- Whether any source of the slot is an item (an opened container, or what a salvage consumed), and
-- the quantity the sources name, nil where any is unreadable. A secret GUID says nothing.
function L.readSources(slot)
    local read = L.call(rawget(_G, "GetLootSourceInfo"), slot)
    if read == nil then return false, nil end
    local item, total = false, 0
    for i = 1, read.n, 2 do
        local guid = L.plain(read[i])
        if type(guid) == "string" and guid:find("^Item%-") then item = true end
        local qty = L.int(read[i + 1], 1, L.MAX_COPPER)
        if total ~= nil then total = qty and total + qty or nil end
    end
    if read.n == 0 then total = nil end
    return item, total
end

-- Whether a captured slot now shows another window's loot.
function L.otherWindow(w, n)
    for slot, held in pairs(w.slots) do
        local kind = slot <= n and L.slotType(slot) or nil
        if kind == L.SLOT_ITEM or kind == L.SLOT_MONEY then
            if kind ~= held.kind then return true end
            if kind == L.SLOT_ITEM and held.key ~= nil then
                local read = L.readItem(slot)
                if read and read.key ~= held.key then return true end
            end
        end
    end
    return false
end

-- `absorb` marks an opened container's or a salvage's window, whose items and coin are never loot. A
-- salvage's is the first window after its cast.
function L.openWindow(now)
    local w = { kind = "window", open = true, slots = {}, before = {}, explainedAt = {},
        links = {}, credited = {}, coin = false, coinCap = 0, coinUnread = false,
        coinCredited = 0, coinCleared = 0, coinRises = 0, lines = {}, owed = 0, held = {},
        absorb = false, idle = L.paused(), deadline = math.huge }
    if L.salvageAt ~= nil and now - L.salvageAt <= L.SALVAGE_SECONDS then w.absorb = true end
    L.salvageAt = nil
    w.fishing = L.plain(L.first(rawget(_G, "IsFishingLoot"))) == true
    L.window = w
    L.admit(w)
    return w
end

-- Past its kind's bound a new entry replaces the oldest closed entry of the same kind, so a roll
-- never gives way to a window. Settle before every call: it lets go of entries that are owed
-- nothing or out of time.
function L.admit(entry)
    local pending, roll = L.pending, entry.kind == "roll"
    local same, oldest = 0, nil
    for i, e in ipairs(pending) do
        if (e.kind == "roll") == roll then
            same = same + 1
            if oldest == nil and not e.open then oldest = i end
        end
    end
    if same >= (roll and L.MAX_ROLLS or L.MAX_PENDING) and oldest ~= nil then
        table.remove(pending, oldest)
    end
    pending[#pending + 1] = entry
end

function L.closeWindow()
    local w = L.window
    if w == nil then return end
    L.window = nil
    local now = L.now()
    w.open = false
    w.deadline = now + L.SETTLE_SECONDS
    w.cap = L.capOf(w)
    if w.absorb then
        L.itemWindowClosedAt = now
    elseif w.coin then
        w.closedAt = now
        L.coinWindow = w
    end
end

-- How many of each key the slots the player took held.
function L.capOf(w)
    if w.cap then return w.cap end
    local cap = {}
    for _, held in pairs(w.slots) do
        if held.key ~= nil and held.cleared then cap[held.key] = (cap[held.key] or 0) + held.qty end
    end
    return cap
end

-- Runs on `LOOT_READY` and again on `LOOT_OPENED`, because the client may not name an item at the
-- first event. Settles before a new window reads the bags, so earlier entries get their credit
-- first.
function L.onLoot(ready)
    local n = L.lootCount()
    local now = L.now()
    local w = L.window
    -- Before anything is taken, and long after the balance came: a 0 is one now.
    if ready and L.lastMoney == nil then L.lastMoney = L.money() end
    if ready and w ~= nil and L.otherWindow(w, n) then
        L.closeWindow()
        w = nil
    end
    local fresh, countable, late = {}, false, {}
    for slot = 1, n do
        local held = w and w.slots[slot]
        if held == nil then
            local kind = L.slotType(slot)
            if kind == L.SLOT_ITEM then
                local read = L.readItem(slot)
                fresh[#fresh + 1] = { slot = slot, kind = kind, read = read }
                countable = countable or read ~= nil
            elseif kind == L.SLOT_MONEY then
                fresh[#fresh + 1] = { slot = slot, kind = kind }
                countable = true
            end
        elseif held.kind == L.SLOT_ITEM and held.key == nil and not held.cleared
            and L.slotType(slot) == L.SLOT_ITEM then
            local read = L.readItem(slot)
            if read ~= nil then late[#late + 1] = { held = held, read = read } end
        end
    end
    if (#fresh == 0 and #late == 0) or (w == nil and not countable) then return end
    if w == nil then
        L.settle()
        w = L.openWindow(now)
    end
    local newKeys = {}
    for _, entry in ipairs(fresh) do
        local item, total = L.readSources(entry.slot)
        if item then w.absorb = true end
        local held = { kind = entry.kind, cleared = false }
        if entry.kind == L.SLOT_MONEY then
            w.coin = true
            if total == nil then w.coinUnread = true else w.coinCap = w.coinCap + total end
        elseif entry.read ~= nil then
            held.key, held.qty = entry.read.key, entry.read.qty
            if w.before[held.key] == nil and not newKeys[held.key] then
                newKeys[held.key] = true
                w.links[held.key] = entry.read.link
            end
        end
        w.slots[entry.slot] = held
    end
    for _, entry in ipairs(late) do
        entry.held.key, entry.held.qty = entry.read.key, entry.read.qty
        if w.before[entry.read.key] == nil and not newKeys[entry.read.key] then
            newKeys[entry.read.key] = true
            w.links[entry.read.key] = entry.read.link
        end
    end
    if w.fishing then w.absorb = false end
    if next(newKeys) ~= nil then
        local counts = L.counts()
        for key in pairs(newKeys) do
            if counts ~= nil then
                w.before[key] = counts[key] or 0
                w.explainedAt[key] = L.explained[key] or 0
            end
        end
    end
end

function L.onCleared(slot)
    local w = L.window
    local held = w and w.slots[L.int(slot, 1, L.MAX_LOOT_SLOTS) or 0]
    if held == nil or held.cleared then return end
    held.cleared = true
    if held.kind == L.SLOT_MONEY then w.coinCleared = w.coinCleared + 1 end
end

-- ── Rolls ───────────────────────────────────────────────────────────────────

-- A won roll is proven by the bags like a looted slot, up to the roll's own count, until the roll's
-- time and its grace have passed.
function L.onRoll(rollID, rollTime)
    local id = L.int(rollID, 1, L.MAX_WHOLE)
    if id == nil then return end
    local link = L.plain(L.first(rawget(_G, "GetLootRollItemLink"), id))
    local info = L.call(rawget(_G, "GetLootRollItemInfo"), id)
    local count = info and L.int(info[3], 1, L.MAX_QTY)
    local itemId = type(link) == "string" and L.linkId(link) or nil
    if itemId == nil or count == nil then return end
    L.settle()
    local key = L.key(itemId, link)
    local counts = L.counts()
    if counts == nil then return end
    local ms = L.int(rollTime, 1, 600000)
    local seconds = ms and ms / 1000 or L.ROLL_DEFAULT_SECONDS
    L.admit({ kind = "roll", open = false, before = { [key] = counts[key] or 0 },
        explainedAt = { [key] = L.explained[key] or 0 }, links = { [key] = link },
        credited = {}, cap = { [key] = count }, idle = L.paused(),
        deadline = L.now() + seconds + L.ROLL_GRACE_SECONDS })
end

-- ── The settle ──────────────────────────────────────────────────────────────

-- Credits each entry in flight with a key's gain in the bags since the entry's own reading, less
-- what any entry was credited for that key since, and never past what its slots or roll held. A
-- gain at a counter, just after one, or of a key an opened container names moves the entry's
-- reading up instead.
function L.settle()
    local now = L.now()
    local kept, keys = {}, {}
    for _, e in ipairs(L.pending) do
        if e.open or e.deadline >= now then
            kept[#kept + 1] = e
            for key in pairs(e.before) do keys[key] = true end
        end
    end
    L.pending = kept
    local after = next(keys) ~= nil and L.counts() or nil
    if after == nil then
        L.pending = L.owed(kept)
        return
    end
    local busy, absorbing = L.busy(now), {}
    for _, e in ipairs(kept) do
        if e.absorb then
            for key in pairs(e.before) do absorbing[key] = true end
        end
    end
    local credited, items = false, {}
    for _, e in ipairs(kept) do
        local cap = L.capOf(e)
        for key, before in pairs(e.before) do
            local gain = (after[key] or 0) - before
                - ((L.explained[key] or 0) - (e.explainedAt[key] or 0))
            if gain > 0 then
                if busy or absorbing[key] then
                    e.before[key] = before + gain
                else
                    local credit = math.min(gain, (cap[key] or 0) - (e.credited[key] or 0))
                    if credit > 0 and L.add(key, e.links[key], credit, e.idle) then
                        L.explained[key] = (L.explained[key] or 0) + credit
                        e.credited[key] = (e.credited[key] or 0) + credit
                        if not e.idle then credited, items[key] = true, (items[key] or 0) + credit end
                    end
                end
            end
        end
    end
    L.pending = L.owed(L.pending)
    if credited then
        L.gained({ items = items })
        L.notify()
    end
end

-- The entries still open, absorbing, or owed something.
function L.owed(list)
    local out = {}
    for _, e in ipairs(list) do
        if e.open or e.absorb or not L.owedNothing(e) then out[#out + 1] = e end
    end
    return out
end

function L.owedNothing(e)
    for key, room in pairs(e.cap or {}) do
        if (e.credited[key] or 0) < room then return false end
    end
    return true
end

-- ── Coin ────────────────────────────────────────────────────────────────────

-- The window a rise in coin now belongs to: the open one, or one closed moments ago.
function L.coinWindowAt(now)
    local w = L.window
    if w ~= nil and w.coin and not w.absorb then return w end
    local closed = L.coinWindow
    if closed ~= nil and now - closed.closedAt <= L.COIN_SIGNAL_SECONDS then return closed end
    return nil
end

-- Whether coin now comes from a counter, a quest or an opened container. A corpse's coin window that
-- stood after the container's shut takes its own.
function L.coinBlocked(now)
    if L.busy(now) then return true end
    local w = L.window
    if w ~= nil and w.absorb then return true end
    local closed = L.itemWindowClosedAt
    if closed == nil or now - closed > L.COIN_SIGNAL_SECONDS then return false end
    local coin = L.coinWindowAt(now)
    return coin == nil or (coin.closedAt ~= nil and coin.closedAt <= closed)
end

function L.recent(list, now)
    local kept = {}
    for _, entry in ipairs(list) do
        if now - entry.at <= L.COIN_SIGNAL_SECONDS then kept[#kept + 1] = entry end
    end
    return kept
end

function L.onMoney()
    local copper = L.money()
    if copper == nil then
        L.lastMoney = nil
        return
    end
    local last = L.lastMoney
    L.lastMoney = copper
    if last == nil or copper <= last then return end
    local rise, now = copper - last, L.now()
    if L.coinBlocked(now) then return end
    local w = L.coinWindowAt(now)
    if w ~= nil then
        w.held, w.lines = L.recent(w.held, now), L.recent(w.lines, now)
        local credit = math.min(rise, w.coinCap - w.coinCredited)
        -- The client will not state this window's coin, so each cleared coin slot vouches for the
        -- one rise after it.
        if w.coinUnread then
            credit = 0
            if w.coinRises < w.coinCleared then
                w.coinRises = w.coinRises + 1
                credit = rise
            end
        end
        if credit > 0 then
            w.coinCredited = w.coinCredited + credit
            if #w.lines > 0 then table.remove(w.lines, 1) else w.owed = w.owed + 1 end
            L.addCoin(credit, w.idle)
        elseif #w.lines > 0 then
            table.remove(w.lines, 1)
            L.pairShare(w, rise)
        elseif #w.held < L.MAX_HELD then
            w.held[#w.held + 1] = { at = now, copper = rise }
        end
        return
    end
    L.signals = L.recent(L.signals, now)
    if #L.signals > 0 then
        table.remove(L.signals, 1)
        L.addCoin(rise, L.paused())
        return
    end
    L.held = L.recent(L.held, now)
    if #L.held < L.MAX_HELD then L.held[#L.held + 1] = { at = now, copper = rise } end
end

-- Counts a rise the window's own coin does not cover, vouched for by a loot-money chat line: a
-- group's share. Where the window's coin is unread it also spends a cleared slot's voucher, so the
-- slot vouches for no later rise.
function L.pairShare(w, rise)
    if w.coinUnread then w.coinRises = w.coinRises + 1 end
    L.addCoin(rise, w.idle)
end

-- `CHAT_MSG_MONEY`: only its arrival counts, no argument is read. In a coin window it first answers
-- a rise already credited. Otherwise it vouches for the one rise held; of two or more it cannot
-- tell which was loot, so it drops them all.
function L.onMoneyLine()
    local now = L.now()
    if L.coinBlocked(now) then return end
    local w = L.coinWindowAt(now)
    if w ~= nil then
        w.held, w.lines = L.recent(w.held, now), L.recent(w.lines, now)
        if w.owed > 0 then
            w.owed = w.owed - 1
        elseif #w.held == 1 then
            L.pairShare(w, table.remove(w.held, 1).copper)
        elseif #w.held > 1 then
            -- One of them was loot, so an unread slot's voucher is spent with it.
            if w.coinUnread then w.coinRises = w.coinRises + 1 end
            w.held = {}
        elseif #w.lines < L.MAX_HELD then
            w.lines[#w.lines + 1] = { at = now }
        end
        return
    end
    L.held = L.recent(L.held, now)
    if #L.held == 1 then
        L.addCoin(table.remove(L.held, 1).copper, L.paused())
        return
    elseif #L.held > 1 then
        L.held = {}
        return
    end
    L.signals = L.recent(L.signals, now)
    if #L.signals < L.MAX_HELD then L.signals[#L.signals + 1] = { at = now } end
end

-- ── The session ─────────────────────────────────────────────────────────────

-- The session filed with the last runs (LootRuns.lua), ended at `at` with its items worth
-- `items` then, `market` where market value leads, and `share` of it all from the zone it is named by; its time
-- is the clock's, up to the last gain. Only a run that nearly all came from there has that zone's map.
-- Answers that file's name for it, or nil where it is no run, and the line that made room for it.
function L.file(store, at, items, market, share)
    if store == nil or store.started ~= true or at == nil or items == nil then return nil end
    local whole = share ~= nil and share >= L.ONE_ZONE
    local filed = L.call(L.shared.fileRun, { at = at, seconds = L.int(store.clock, 0, L.MAX_WHOLE),
        items = items, market = market, coin = L.int(store.coin, 0, L.MAX_COPPER) or 0, zone = store.zone,
        map = whole and L.int(store.map, 1, L.MAX_MAP) or nil }) or {}
    return filed[1], filed[2]
end

function L.newSession()
    local left = L.store(false)
    if left ~= nil then
        L.file(left, L.int(left.left, 1, L.MAX_WHOLE), L.int(left.worth, 0, L.MAX_COPPER),
            L.int(left.market, 0, L.MAX_COPPER), (L.int(left.share, 0, L.SHARE_PARTS) or 0) / L.SHARE_PARTS)
    end
    L.forget()
    L.replace()
end

function L.resume()
    local store = L.store(false)
    if store then
        local keys = L.countKeys(store.items)
        if store.keys ~= keys then store.keys = keys end
        store.worth, store.market = nil, nil
        L.lead(store)
    end
end

-- A window left open on this character before its switch held for all of them turns it on for all. Its
-- place was its left corner's, and is its right one's now.
function L.adopt()
    local store = L.store(false)
    if store == nil then return end
    if store.open == true and L.account(false) == nil then
        local account = L.account(true)
        if account ~= nil then
            local x = L.int(store.x, 0, L.PLACE_MAX - L.ADOPTED_WIDTH)
            account.open = true
            account.x, account.y = x and x + L.ADOPTED_WIDTH, L.int(store.y, 0, L.PLACE_MAX)
        end
    end
    store.x, store.y = nil, nil
end

function L.onEnterWorld(isInitialLogin, isReloadingUi)
    if not L.entered then
        L.entered = true
        L.adopt()
        local store = L.store(false)
        local left = store and L.int(store.left, 1, L.MAX_WHOLE)
        local now = L.serverNow()
        local reloaded = L.plain(isReloadingUi) == true and L.plain(isInitialLogin) ~= true
        if reloaded or (left and now and now >= left and now - left <= L.RESUME_SECONDS) then
            L.resume()
        else
            L.newSession()
        end
    end
    L.inWorld = true
    L.dirty, L.carried = true, nil
    L.away = L.readAway()
    L.lastMoney = L.baseline()
    -- No window outlives a loading screen, and its own event may never say that it shut.
    if next(L.counters) ~= nil then
        L.counters, L.counterClosedAt = {}, L.now()
        L.tell("counter", false)
    end
    L.syncClock()
    local shown = L.shared.onEnterWorld
    if L.callable(shown) then pcall(shown) end
end

function L.onLeave()
    L.bank()
    L.inWorld = false
    local store = L.store(false)
    if store then
        L.lull(store)
        store.left = L.serverNow()
    end
end

-- The game is about to save: what the items are worth now stays with the session, for the run it
-- becomes where this character is not back soon.
function L.onLogout()
    L.onLeave()
    local store = L.store(false)
    if store == nil or store.started ~= true then return end
    local reading = L.reading()
    store.worth, store.market, store.share = nil, nil, nil
    if reading.figures then
        store.worth, store.market = reading.items, L.atMarket(store)
        store.share = math.floor((L.share(store, reading) or 0) * L.SHARE_PARTS + 0.5)
    end
end

function L.onFlags(unit)
    if L.plain(unit) ~= "player" then return end
    L.away = L.readAway()
    L.onMoved()
end

function L.onCast(unit, _, spellId)
    if L.plain(unit) ~= "player" then return end
    local id = L.int(spellId, 1, L.MAX_ID)
    if id ~= nil and L.SALVAGE_SPELLS[id] then L.salvageAt = L.now() end
end

function L.notify()
    local repaint = L.shared.onChange
    if L.callable(repaint) then pcall(repaint) end
end

--- `fn(kind, ...)` as each credit lands: "item" with the key the session counts it under
--- (an item id, or "<id>:<variant>") and how many, "coin" with the copper, and "counter" with
--- whether a merchant, mail, bank, guild bank, auction or trade window is open now, told as
--- one opens or closes, "worth" where the player chose how an item counts, "clock" where they started,
--- paused or went on with the session, "reset" where they started it over and "undo" where they took
--- that back. It carries no price, no link and no source. Answers whether `fn` is held.
function BBB:LootSessionListen(fn)
    if type(fn) ~= "function" then return false end
    for _, held in ipairs(L.listeners) do
        if rawequal(held, fn) then return true end
    end
    L.listeners[#L.listeners + 1] = fn
    return true
end

--- A new session now, the window left on screen: the tally, the coin and the clock start over,
--- and what they held is kept for Undo (L.takeBack). Until that is offered a second one is the same
--- press. Answers true.
function BBB:LootSessionReset()
    if L.undoable() == false then return true end
    L.settle()
    L.bank()
    local store = L.store(false)
    -- A second press over an empty session leaves the first one's Undo standing.
    local begun = store ~= nil and store.started == true
    if begun then
        L.lull(store)
        local reading, run, out = L.reading(), nil, nil
        if reading.figures then
            run, out = L.file(store, L.serverNow(), reading.items, L.atMarket(store), L.share(store, reading))
        end
        L.undo = { store = store, at = L.now(), zones = L.zones, run = run, out = out }
    end
    -- What is still to be taken, from an open window or a roll, is looted in the session that begins now.
    for _, entry in ipairs(L.pending) do entry.idle = false end
    L.forgetTime()
    L.replace(true)
    L.lastMoney = L.baseline()
    if begun then L.tell("reset") end
    L.notify()
    return true
end

-- Whether Undo may be pressed (true), will be in a moment (false), or is not offered (nil); and when,
-- by the frame clock, that answer changes.
function L.undoable()
    local undo = L.undo
    if undo == nil then return nil end
    local since = L.now() - undo.at
    if since < 0 or since >= L.UNDO_SECONDS then
        L.undo = nil
        return nil
    end
    if since < L.UNDO_SETTLE then return false, undo.at + L.UNDO_SETTLE end
    return true, undo.at + L.UNDO_SECONDS
end

-- The session before the last Reset again, with what was looted since added to it.
function L.takeBack()
    local db, undo = L.db(false), L.undo
    if L.undoable() ~= true or db == nil then return false end
    L.undo = nil
    L.bank()
    local store, since, zones = undo.store, L.store(false), L.zones
    L.zones = undo.zones
    if since ~= nil then
        if since.started == true then L.join(store, since, zones) end
        store.open = since.open
    end
    db.lootSession = store
    if undo.run ~= nil then L.call(L.shared.dropRun, undo.run, undo.out) end
    L.syncClock()
    L.tell("undo")
    L.notify()
    return true
end

-- What `since` holds added to `store`, whose own wait ended with it; `zones` counts `since`'s gains.
function L.join(store, since, zones)
    for key, entry in pairs(since.items) do
        local n = type(entry) == "table" and L.int(entry.n, 1, L.MAX_COUNT) or nil
        if n ~= nil then L.put(store, key, entry.link, n) end
    end
    for _, sum in ipairs({ { "coin", L.MAX_COPPER }, { "refused", L.MAX_WHOLE } }) do
        store[sum[1]] = math.min(sum[2], (L.int(store[sum[1]], 0, sum[2]) or 0)
            + (L.int(since[sum[1]], 0, sum[2]) or 0))
    end
    store.clock = math.min(L.MAX_WHOLE, L.seconds(store) + (L.int(since.clock, 0, L.MAX_WHOLE) or 0))
    store.wait, store.still, store.paused, store.walk = since.wait, since.still, since.paused, since.walk
    for zone, held in pairs(zones) do L.vote(store, zone, held.map, held.n, held) end
end

-- ── The reading ─────────────────────────────────────────────────────────────

function L.saleFigures(id, link, n, want)
    if want == "none" then
        local pays = L.first(BBB.VendorSellValue, BBB, id, link)
        if type(pays) ~= "number" or pays ~= pays or pays < 0 then return nil, nil end
        return pays * n, nil
    end
    if not L.callable(BBB.StackSaleFigures) then return nil, nil end
    local ok, vendor, figures = pcall(BBB.StackSaleFigures, BBB, id, link, n)
    if not ok then return nil, nil end
    if type(vendor) ~= "number" or vendor ~= vendor or vendor < 0 then vendor = nil end
    figures = type(figures) == "table" and figures or nil
    -- One seller's ask for a single version says nothing of its worth, so the item counts at its
    -- cheapest version instead.
    if figures and figures.exact and L.callable(BBB.QuoteOfOneSeller)
        and BBB:QuoteOfOneSeller(figures.quote) then
        local read, _, any = pcall(BBB.StackSaleFigures, BBB, id, nil, n)
        figures = read and type(any) == "table" and any or figures
    end
    return vendor, figures
end

function L.neverListable(id, memo)
    if not L.callable(BBB.SlotNeverListable) then return false end
    local ok, never = pcall(BBB.SlotNeverListable, BBB, nil, nil, id, nil, memo)
    return ok and never == true
end

function L.stamp(quote, basis)
    if not L.callable(BBB.QuoteFigureStamp) then return nil end
    local ok, at = pcall(BBB.QuoteFigureStamp, BBB, quote, basis == "market" and "market" or nil)
    if not ok or type(at) ~= "number" then return nil end
    return at
end

function L.linkName(link)
    return type(link) == "string" and link:match("|h%[(.-)%]|h") or nil
end

-- Most first; what nothing prices after it, by name.
function L.byWorth(a, b)
    if a.order ~= b.order then return a.order > b.order end
    if a.name ~= b.name then return (a.name or "") < (b.name or "") end
    return tostring(a.key) < tostring(b.key)
end

function L.itemCall(name)
    local space = rawget(_G, "C_Item")
    return type(space) == "table" and space[name] or nil
end

-- What a looted item is: "gear" (a weapon or armor piece), "grey" (poor quality) or "plain", kept
-- once the client has said it; nil until then.
function L.kindOf(id, link)
    local of = link or id
    local held = L.kinds[id] or L.kinds[of]
    if held ~= nil then return held end
    local instant = L.call(L.itemCall("GetItemInfoInstant"), id)
    local class = instant and L.int(instant[1], 1, L.MAX_ID) == id and L.int(instant[6], 0, 1000) or nil
    if L.GEAR[class or -1] then
        L.kinds[id] = "gear"
        return "gear"
    end
    local ask = L.itemCall("GetItemQualityByID")
    local quality = L.int(L.first(ask, of), 0, 10)
    if quality == nil and link ~= nil then quality = L.int(L.first(ask, id), 0, 10) end
    local kind = nil
    if quality == 0 then
        kind = "grey"
    elseif quality ~= nil and class ~= nil then
        kind = "plain"
    end
    L.kinds[of] = kind
    return kind
end

-- What breaking `n` of the piece `link` names down brings after the house's cut, and its oldest
-- price's stamp, where this character can do it and every material has a price; nil otherwise.
function L.materials(id, link, n, memo)
    if memo.breaks == nil then
        memo.breaks = L.callable(BBB.DisenchantFigures) and L.callable(BBB.CanDisenchant)
            and L.first(BBB.CanDisenchant, BBB) == true
    end
    if not memo.breaks or link == nil then return nil end
    local made = L.call(BBB.DisenchantFigures, BBB, id, link)
    if made == nil then return nil end
    if made[2] == true then memo.loading = true end
    local figures = made[1]
    local net = type(figures) == "table" and L.int(figures.net, 1, L.MAX_COPPER) or nil
    if net == nil then return nil end
    return net * n, L.int(figures.at, 1, L.MAX_WHOLE)
end

-- What `n` of a looted item count for. A way the player chose goes first. Else goods count at the
-- larger of their auction value after the cut and what a vendor pays; gear and greys count at the
-- vendor's price, whatever they are asked for, or for an enchanter at their materials where those
-- bring more. `value` is nil where nothing pays for it or the player left it out (`rank` is then
-- what it would count). `unread`: the client has yet to say its kind or what a vendor pays. `want`
-- is the auction figure to lead, "market" or "buyout" (the default), and "none" reads none.
function L.worth(key, link, n, memo, want, id)
    id = id or L.keyParts(key)
    if id == nil then return nil end
    local kind, way = L.kindOf(id, link), (memo.picks or L.picks())[key]
    local out = { kind = kind, way = way, unread = kind == nil }
    -- A version is in the key, and what a vendor pays depends on the link of gear alone.
    local plain = kind == "plain" and type(key) == "number"
    local vendor, f = L.saleFigures(id, not plain and link or nil, n, want)
    if vendor == nil then
        out.unread, vendor = true, 0
    end
    if f ~= nil and L.neverListable(id, memo) then f = nil end
    local net, basis
    if f ~= nil then
        net, basis = f.buyoutNet, "buyout"
        if net == nil or (want == "market" and f.marketNet ~= nil) then
            net, basis = f.marketNet, "market"
        end
    end
    out.listed = net ~= nil
    if net ~= nil and (way == "auction" or (way ~= "vendor" and kind == "plain" and net >= vendor)) then
        out.value, out.basis, out.quote, out.exact = net, basis, f.quote, f.exact == true
        out.figure = basis == "market" and "market" or nil
        out.at = L.stamp(f.quote, basis)
    else
        local made, at
        if kind == "gear" and way ~= "vendor" and want ~= "none" then
            made, at = L.materials(id, link, n, memo)
        end
        if made ~= nil and made > vendor then
            out.value, out.basis, out.at = made, "disenchant", at
        elseif vendor > 0 then
            out.value, out.basis = vendor, "vendor"
        end
    end
    if way == "out" then out.rank, out.value, out.basis, out.at = out.value or -1, nil, nil, nil end
    return out
end

-- What the items of `store` bring together where market value leads, as the farm page counts them.
function L.atMarket(store)
    local memo, sum = { picks = L.picks() }, 0
    for key, entry in pairs(store.items) do
        local n = type(entry) == "table" and L.int(entry.n, 1, L.MAX_COUNT) or nil
        local link = n ~= nil and type(entry.link) == "string" and entry.link or nil
        local worth = n ~= nil and L.worth(key, link, n, memo, "market") or nil
        sum = sum + (worth ~= nil and worth.value or 0)
    end
    return math.min(sum, L.MAX_COPPER)
end

-- One kind's row of the reading, its worth in the part it counts in.
function L.value(out, key, entry, memo)
    local id, variant = L.keyParts(key)
    local n = type(entry) == "table" and L.int(entry.n, 1, L.MAX_COUNT) or nil
    if id == nil or n == nil then return nil end
    out.counted = out.counted + 1
    local link = type(entry.link) == "string" and entry.link or nil
    local row = L.worth(key, link, n, memo, nil, id)
    row.key, row.id, row.variant, row.link, row.n = key, id, variant, link, n
    row.name = L.linkName(link)
    -- Where it stands among the rows: one the player left out, where it would without that.
    row.order = row.rank or row.value or -1
    if row.unread then out.unread = true end
    if row.way == "out" then return row end
    if row.basis == "vendor" then
        out.vendor = out.vendor + row.value
        if row.kind == "plain" and not row.listed and not L.neverListable(id, memo) then
            out.vendorOnly = out.vendorOnly + 1
        end
    elseif row.basis == "disenchant" then
        out.disenchant = out.disenchant + row.value
    elseif row.basis ~= nil then
        out.auction = out.auction + row.value
    elseif not L.neverListable(id, memo) then
        out.unpriced = out.unpriced + 1
    end
    if row.basis ~= "vendor" and row.at and (out.oldest == nil or row.at < out.oldest.at) then
        out.oldest = row
    end
    return row
end

-- What one of a row's item brings each way, for its hover and its menu: `{ vendor, auction, basis,
-- quote, at, exact, disenchant, disenchantAt }`, nets in copper, each nil where there is none.
function L.each(row)
    if type(row) ~= "table" or L.keyParts(row.key) == nil then return nil end
    if not BBB.IN_GAME_PRICE_DELIVERY_ENABLED then return nil end
    local memo, id = {}, (L.keyParts(row.key))
    local vendor, f = L.saleFigures(id, row.link, 1)
    local out = { vendor = vendor ~= nil and vendor > 0 and vendor or nil }
    if f ~= nil and not L.neverListable(id, memo) then
        out.auction, out.basis = f.buyoutNet, "buyout"
        if out.auction == nil then out.auction, out.basis = f.marketNet, "market" end
        out.quote, out.exact = f.quote, f.exact == true
    end
    if L.kindOf(id, row.link) == "gear" then
        out.disenchant, out.disenchantAt = L.materials(id, row.link, 1, memo)
    end
    return out
end

function L.reading()
    local store = L.store(false)
    local figures = BBB.IN_GAME_PRICE_DELIVERY_ENABLED and true or false
    local out = { figures = figures, clock = L.clockNow(), coin = 0, counted = 0,
        refused = 0, rows = {}, unread = false }
    out.running = L.runningSince ~= nil
    local items = {}
    if store then
        out.coin = L.int(store.coin, 0, L.MAX_COPPER) or 0
        out.refused = L.int(store.refused, 0, L.MAX_WHOLE) or 0
        items = store.items
    end
    if not figures then
        for key, entry in pairs(items) do
            if L.keyParts(key) and type(entry) == "table" and L.int(entry.n, 1, L.MAX_COUNT) then
                out.counted = out.counted + 1
            end
        end
        return out
    end
    out.auction, out.vendor, out.disenchant, out.unpriced, out.vendorOnly = 0, 0, 0, 0, 0
    local memo = { picks = L.picks() }
    for key, entry in pairs(items) do
        local row = L.value(out, key, entry, memo)
        if row then out.rows[#out.rows + 1] = row end
    end
    if memo.loading then out.unread = true end
    table.sort(out.rows, L.byWorth)
    out.items = out.auction + out.vendor + out.disenchant
    if out.clock ~= nil and out.clock >= L.PER_HOUR_FLOOR_SECONDS then
        out.perHour = math.floor((out.items + out.coin) * 3600 / out.clock)
    end
    return out
end

-- The way a row's item counts with no choice of the player's: "auction", "vendor" or "disenchant", or
-- nil where nothing pays for it.
function L.byItself(row)
    if type(row) ~= "table" then return nil end
    local worth = L.worth(row.key, row.link, row.n, { picks = {} })
    local basis = worth and worth.basis or nil
    return (basis == "buyout" or basis == "market") and "auction" or basis
end

--- `count` of what the session counts under `key` (a listener's own: an item id, or
--- "<id>:<variant>"), as the session itself counts it: L.worth's answer, with `basis` ("market",
--- "buyout", the default, or "none") the auction figure to lead with. For the farm page's This
--- session, so the two never count one drop two ways. nil for no key of ours.
function BBB:LootedWorth(key, count, basis)
    local n = L.int(count, 1, L.MAX_COUNT)
    if n == nil or L.keyParts(key) == nil then return nil end
    return L.worth(key, L.links[key], n, {}, basis)
end

-- How long ago the figure of a row (or of L.each's answer) was read, with whose scan it was where it
-- was one; nil for a vendor's.
function L.ageText(row)
    if type(row) ~= "table" or row.basis == "vendor" then return nil end
    local text
    if row.basis == "disenchant" then
        text = L.first(BBB.AgeSinceText, BBB, row.at)
    elseif type(row.quote) == "table" then
        text = L.first(BBB.PriceAgeText, BBB, row.quote,
            row.basis == "market" and "market" or nil, true, true)
    end
    if type(text) == "string" and text ~= "" then return text end
    return nil
end

-- ── The event frame ─────────────────────────────────────────────────────────

L.HANDLERS = {
    LOOT_READY = function() L.onLoot(true) end,
    LOOT_OPENED = function() L.onLoot(false) end,
    LOOT_SLOT_CLEARED = function(slot) L.onCleared(slot) end,
    LOOT_CLOSED = function()
        L.closeWindow()
        L.settle()
    end,
    BAG_UPDATE = function(bag) L.onBagUpdate(bag) end,
    -- Without `BAG_UPDATE` nothing names the changed bag, so any update may have changed a carried
    -- one.
    BAG_UPDATE_DELAYED = function()
        if not L.bagsNamed then L.dirty = true end
        if #L.pending > 0 then L.settle() end
        L.call(L.shared.onBags)
    end,
    PLAYER_MONEY = function() L.onMoney() end,
    CHAT_MSG_MONEY = function() L.onMoneyLine() end,
    START_LOOT_ROLL = function(rollID, rollTime) L.onRoll(rollID, rollTime) end,
    UNIT_SPELLCAST_SUCCEEDED = function(unit, castGuid, spellId) L.onCast(unit, castGuid, spellId) end,
    PLAYER_FLAGS_CHANGED = function(unit) L.onFlags(unit) end,
    PLAYER_ENTERING_WORLD = function(login, reloading) L.onEnterWorld(login, reloading) end,
    PLAYER_LEAVING_WORLD = function() L.onLeave() end,
    PLAYER_LOGOUT = function() L.onLogout() end,
    QUEST_TURNED_IN = function() L.onQuestTurnedIn() end,
}
for event in pairs(L.COUNTERS) do
    L.HANDLERS[event] = function() L.onCounter(event) end
end
-- A death and a rising, a flight's edges and the zone lines it crosses: the clock's reads again.
for _, event in ipairs({ "PLAYER_DEAD", "PLAYER_ALIVE", "PLAYER_UNGHOST", "PLAYER_CONTROL_LOST",
    "PLAYER_CONTROL_GAINED", "ZONE_CHANGED", "ZONE_CHANGED_INDOORS", "ZONE_CHANGED_NEW_AREA" }) do
    L.HANDLERS[event] = function() L.onMoved(event) end
end

function L.dispatch(_, event, ...)
    if BBB.LOOT_SESSION_ENABLED == false then return end
    local handler = L.HANDLERS[event]
    if handler ~= nil then pcall(handler, ...) end
end

-- Registered for the player alone where the client can do so.
L.PLAYER_EVENTS = { UNIT_SPELLCAST_SUCCEEDED = true, PLAYER_FLAGS_CHANGED = true }

-- A private frame, because AceEvent holds one callback per addon and event, and other files own
-- `PLAYER_MONEY` and `BAG_UPDATE_DELAYED` there. Each registration is pcall'd, so a refused event
-- costs only what that event proves.
function L.start()
    local create = rawget(_G, "CreateFrame")
    if not L.callable(create) then return end
    local ok, frame = pcall(create, "Frame")
    if not ok or type(frame) ~= "table" then return end
    for event in pairs(L.HANDLERS) do
        local registered = false
        if L.PLAYER_EVENTS[event] and L.callable(frame.RegisterUnitEvent) then
            registered = pcall(frame.RegisterUnitEvent, frame, event, "player")
        elseif L.callable(frame.RegisterEvent) then
            registered = pcall(frame.RegisterEvent, frame, event)
        end
        if event == "BAG_UPDATE" then L.bagsNamed = registered end
    end
    if L.callable(frame.SetScript) then pcall(frame.SetScript, frame, "OnEvent", L.dispatch) end
end

L.start()

-- ── The seam the frame takes ────────────────────────────────────────────────

local shared = {}
L.shared = shared

--- The session as it stands, valued now: `{ figures, clock, running, coin, items, auction, vendor,
--- disenchant, unpriced, vendorOnly, counted, perHour, oldest, rows, unread, refused }`, a row
--- (L.value) for every kind held. The frame sets `onChange` (a credit, a choice or a reset) and
--- `onEnterWorld`.
shared.reading = L.reading
shared.ageText = L.ageText
shared.each = L.each
shared.byItself = L.byItself
shared.setPick = L.setPick

-- `{ started, paused, undo, undoAt, undoIn }`: what the two presses say now (L.pressClock,
-- L.undoable), the last the seconds until `undoAt`.
function shared.state()
    local store = L.store(false)
    local undo, at = L.undoable()
    return { started = store ~= nil and store.started == true, paused = L.paused(), undo = undo,
        undoAt = at, undoIn = at ~= nil and at - L.now() or nil }
end
shared.pressClock = L.pressClock
shared.takeBack = L.takeBack
shared.here = L.here
shared.freeSlots = L.freeSlots

-- The window's switch, for every character.
function shared.on()
    local account = L.account(false)
    return account ~= nil and account.open == true
end

function shared.setOn(on)
    local account = L.account(on)
    if account == nil then return not on end
    account.open = on and true or nil
    return true
end

-- Whether the window stood on this character's screen in this session: brought by its first loot, or
-- before it by the player's own press.
function shared.up()
    local store = L.store(false)
    return store ~= nil and (store.open == true or store.started == true)
end

function shared.setUp(on)
    local store = L.store(on)
    if store ~= nil then store.open = on and true or nil end
end

function shared.folded()
    local account = L.account(false)
    return account ~= nil and account.folded == true
end

function shared.setFolded(on)
    local account = L.account(on)
    if account ~= nil then account.folded = on and true or nil end
end

-- Where the player left the window's top right corner, or nil.
function shared.place()
    local account = L.account(false)
    if account == nil then return nil end
    local x, y = L.int(account.x, 0, L.PLACE_MAX), L.int(account.y, 0, L.PLACE_MAX)
    if x == nil or y == nil then return nil end
    return x, y
end

function shared.setPlace(x, y)
    x, y = tonumber(x), tonumber(y)
    if x == nil or y == nil or x ~= x or y ~= y then return false end
    x = math.max(0, math.min(L.PLACE_MAX, math.floor(x + 0.5)))
    y = math.max(0, math.min(L.PLACE_MAX, math.floor(y + 0.5)))
    local account = L.account(true)
    if account == nil then return false end
    account.x, account.y = x, y
    return true
end

BBB._lootSessionShared = shared
