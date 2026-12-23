-- LootSession.lua — what the character looted this session and what it is worth: the
-- capture (what loot windows and won rolls put in the carried bags, and the coin picked
-- up), the per-character store, the session's clock and the reading the session frame
-- paints. Retail and WoW Forever only: `_Mainline.toc` alone lists this file.
--
-- Reads only. It takes no loot, rolls on nothing, moves no item or money, searches
-- nothing, prints nothing and sends nothing anywhere; no chat text is read. Prices are
-- read only through BBB:StackSaleFigures (the player's own sources), as each reading asks.
-- What reached the bags is proven by the carried count of what a window named, never more
-- than the slots the player took held; a gain at a counter, just after one, or from a
-- container opened from the bags is never loot. A value the client marks secret costs
-- that datum, never an error. The figure-carrying reads are on BBB._lootSessionShared,
-- which the frame takes at load; BBB:LootSessionReset and BBB:LootSessionListen carry no
-- figure.

local _, BBB = ...

-- The SavedVariables budget reads both off this declaration.
local LOOT_SESSION_MAX_KEYS = 200
local LOOT_SESSION_LINK_BYTES = 255

-- AppData.lua loads after this file and may switch the session off.
if BBB.LOOT_SESSION_ENABLED == nil then BBB.LOOT_SESSION_ENABLED = true end

local L = {
    PER_HOUR_FLOOR_SECONDS = 300,
    ROWS = 5,
    -- A login whose arguments cannot be read resumes a session left this recently.
    RESUME_SECONDS = 120,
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
    MAX_HELD = 16,
    -- Entries in flight live seconds; the bounds keep a long burst of windows or rolls from
    -- making every settle walk all of them. A roll names one key.
    MAX_PENDING = 8,
    MAX_ROLLS = 40,
    -- Enum.LootSlotType.
    SLOT_ITEM = 1,
    SLOT_MONEY = 2,
    -- Disenchant, mill, prospect: each turns goods already held into others.
    SALVAGE_SPELLS = { [13262] = true, [51005] = true, [31252] = true },
    -- The counters, where what the bags and the purse gain is never loot.
    COUNTERS = {
        MERCHANT_SHOW = { "merchant", true }, MERCHANT_CLOSED = { "merchant", false },
        MAIL_SHOW = { "mail", true }, MAIL_CLOSED = { "mail", false },
        TRADE_SHOW = { "trade", true }, TRADE_CLOSED = { "trade", false },
        BANKFRAME_OPENED = { "bank", true }, BANKFRAME_CLOSED = { "bank", false },
        GUILDBANKFRAME_OPENED = { "guildBank", true },
        GUILDBANKFRAME_CLOSED = { "guildBank", false },
        AUCTION_HOUSE_SHOW = { "auction", true }, AUCTION_HOUSE_CLOSED = { "auction", false },
    },
    -- Session memory, never saved.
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
    listeners = {},
}

-- ── Client reads ────────────────────────────────────────────────────────────

function L.callable(value) return type(value) == "function" end

function L.plain(value) return BBB.PlainValue(value) end

-- A plain whole number in [lo, hi], or nil.
function L.int(value, lo, hi)
    value = BBB.PlainValue(value)
    if type(value) ~= "number" or value ~= value or value < lo or value > hi
        or value ~= math.floor(value) then
        return nil
    end
    return value
end

local function pack(...) return { n = select("#", ...), ... } end

-- A client call, pcall'd, its returns packed (`n` the count), or nil.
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
    return results and results[1] or nil
end

-- The frame clock, in seconds.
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

-- The purse, or nil where it cannot be read.
function L.money()
    return L.int(BBB.ClientCall(rawget(_G, "GetMoney")), 0, L.MAX_COPPER)
end

-- A reading the next rise counts from: a zero is no balance until the purse moves, as the
-- balance can read 0 before the server delivers it at login.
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

-- The WoW Forever price variant `link` names for `id`, or nil.
function L.variantOf(id, link)
    local containers = BBB.Containers
    local read = type(containers) == "table" and containers.PriceVariantOf or nil
    if type(link) ~= "string" or not L.callable(read) then return nil end
    -- PriceVariantOf's own last test, asked before it parses the link.
    local rolls = BBB.ItemRollsSuffixes
    if L.callable(rolls) then
        local listed, never = pcall(rolls, BBB, id)
        if listed and never == false then return nil end
    end
    local ok, variant, linkId = pcall(read, link)
    if not ok or linkId ~= id then return nil end
    return L.int(variant, 1, L.MAX_ID)
end

-- What a stack is counted under: its item, or the one version of it its link names.
function L.key(id, link)
    local variant = L.variantOf(id, link)
    if variant == nil then return id end
    return id .. ":" .. variant
end

-- A stored key's item id and variant, or nil.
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

-- The carried containers as a set, read once until the next entry into the world.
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

-- BAG_UPDATE names the container that changed: a carried one's change needs the next walk,
-- a bank's or a keyring's none. A bag that cannot be read is taken as carried.
function L.onBagUpdate(bag)
    local id = L.int(bag, -1000, 1000)
    local carried = L.carriedSet()
    if id == nil or carried == nil or carried[id] then L.dirty = true end
end

-- Every carried key's count (a key absent holds none), or nil where the bags cannot be
-- read. The bags are walked only when they changed since the last walk, so a window or a
-- settle over bags that held still reads none of them. Callers never write to it.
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

-- ── The store ───────────────────────────────────────────────────────────────

function L.db(create)
    if not L.callable(BBB.CharacterDb) then return nil end
    local ok, db = pcall(BBB.CharacterDb, create)
    if not ok or type(db) ~= "table" then return nil end
    return db
end

-- A new session's store, keeping where the frame was and whether it was left open.
function L.fresh(prior)
    local store = { v = 1, at = L.sessionAt or L.serverNow(), clock = 0, coin = 0, items = {},
        keys = 0, refused = 0 }
    if type(prior) == "table" then
        if prior.open == true then store.open = true end
        local x, y = L.int(prior.x, 0, L.PLACE_MAX), L.int(prior.y, 0, L.PLACE_MAX)
        if x and y then store.x, store.y = x, y end
    end
    return store
end

-- The session's store, or nil: absent (made only where `create`), or one this build
-- did not write, which is never written over.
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

-- The store replaced by a new session's, where one this build wrote is held.
function L.replace()
    local db = L.db(false)
    local prior = db and rawget(db, "lootSession")
    if type(prior) == "table" and rawget(prior, "v") == 1 then db.lootSession = L.fresh(prior) end
end

function L.countKeys(items)
    local n = 0
    for _ in pairs(items) do n = n + 1 end
    return n
end

-- Each listener told of a credit as it lands (BBB:LootSessionListen).
function L.tell(...)
    for _, fn in ipairs(L.listeners) do pcall(fn, ...) end
end

-- `credit` more of `key`; a kind past the cap is refused and counted.
function L.add(key, link, credit)
    local store = L.store(true)
    if store == nil then return false end
    local entry = store.items[key]
    if type(entry) ~= "table" then
        local keys = L.int(store.keys, 0, LOOT_SESSION_MAX_KEYS) or L.countKeys(store.items)
        if keys >= LOOT_SESSION_MAX_KEYS then
            store.refused = math.min(L.MAX_WHOLE, (L.int(store.refused, 0, L.MAX_WHOLE) or 0) + credit)
            L.tell("item", key, credit)
            return true
        end
        entry = { n = 0 }
        if type(link) == "string" and #link <= LOOT_SESSION_LINK_BYTES then entry.link = link end
        store.items[key] = entry
        store.keys = keys + 1
    end
    entry.n = math.min(L.MAX_COUNT, (L.int(entry.n, 0, L.MAX_COUNT) or 0) + credit)
    L.tell("item", key, credit)
    return true
end

function L.addCoin(copper)
    L.tell("coin", copper)
    local store = L.store(true)
    if store == nil then return end
    store.coin = math.min(L.MAX_COPPER, (L.int(store.coin, 0, L.MAX_COPPER) or 0) + copper)
    L.startClock()
    L.notify()
end

-- ── The clock ───────────────────────────────────────────────────────────────

function L.running()
    local store = L.store(false)
    return store ~= nil and store.started == true and L.inWorld and not L.away
        and next(L.counters) == nil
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
        store.clock = math.min(L.MAX_WHOLE, (L.int(store.clock, 0, L.MAX_WHOLE) or 0) + whole)
    end
end

function L.syncClock()
    local running = L.running()
    if running and L.runningSince == nil then
        L.runningSince = L.now()
    elseif not running and L.runningSince ~= nil then
        L.bank()
    end
end

function L.startClock()
    local store = L.store(false)
    if store and store.started ~= true then store.started = true end
    L.syncClock()
end

-- The session's seconds, or nil before its first counted gain.
function L.clockNow()
    local store = L.store(false)
    if store == nil or store.started ~= true then return nil end
    local seconds = L.int(store.clock, 0, L.MAX_WHOLE) or 0
    if L.runningSince ~= nil then
        seconds = seconds + math.floor(math.max(0, L.now() - L.runningSince + L.frac))
    end
    return math.min(seconds, L.MAX_WHOLE)
end

-- Everything in flight forgotten and the clock stopped, for a new session or a Reset.
function L.forget()
    L.window, L.pending, L.explained = nil, {}, {}
    L.held, L.signals = {}, {}
    L.coinWindow, L.itemWindowClosedAt = nil, nil
    L.runningSince, L.frac = nil, 0
end

-- ── Counters ────────────────────────────────────────────────────────────────

-- Whether what the bags or the purse gain now is a counter's.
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
    L.syncClock()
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

-- One item slot as the window shows it, or nil for one the session does not count: no
-- link, id or count, or a quest item.
function L.readItem(slot)
    local link = L.plain(L.first(rawget(_G, "GetLootSlotLink"), slot))
    if type(link) ~= "string" or link == "" then return nil end
    local info = L.call(rawget(_G, "GetLootSlotInfo"), slot)
    if info == nil then return nil end
    local qty = L.int(info[3], 1, L.MAX_QTY)
    if L.plain(info[7]) == true or L.int(info[8], 1, L.MAX_ID) ~= nil then return nil end
    local id = L.linkId(link)
    if id == nil or qty == nil then return nil end
    return { key = L.key(id, link), link = link, qty = qty }
end

-- A slot's sources: whether any is an item (an opened container, a salvage's input), and
-- the quantities they name, nil where any is unreadable. A secret GUID says nothing.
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

-- A new window: an entry the settle credits, or, for an opened container or a salvage's
-- yield, one whose items and coin are never loot.
function L.openWindow(now)
    local w = { kind = "window", open = true, slots = {}, before = {}, explainedAt = {},
        links = {}, credited = {}, coin = false, coinCap = 0, coinUnread = false,
        coinCredited = 0, coinCleared = 0, coinRises = 0, lines = {}, owed = 0, held = {},
        absorb = false, deadline = math.huge }
    if L.salvageAt ~= nil and now - L.salvageAt <= L.SALVAGE_SECONDS then w.absorb = true end
    w.fishing = L.plain(L.first(rawget(_G, "IsFishingLoot"))) == true
    L.window = w
    L.admit(w)
    return w
end

-- A new entry in flight, past its kind's bound in place of the oldest closed entry of that
-- kind: a roll never gives way to a window. Every admit follows a settle, which has let go
-- of each entry past its time or owed nothing, so the one that gives way is still owed only
-- where every other is too.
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

-- LOOT_READY and LOOT_OPENED: every slot not yet captured, and an item the client could
-- not name at the first event asked again, the bags read for each new key, after the
-- settle has credited what earlier entries are owed.
function L.onLoot(ready)
    local n = L.lootCount()
    local now = L.now()
    local w = L.window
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

-- START_LOOT_ROLL: a roll the player wins is the same proof, bounded by the roll's own
-- item and count, until the roll's time and its grace have passed.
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
        credited = {}, cap = { [key] = count },
        deadline = L.now() + seconds + L.ROLL_GRACE_SECONDS })
end

-- ── The settle ──────────────────────────────────────────────────────────────

-- What every entry in flight is owed from the bags as they stand: each key's gain since the
-- entry's own reading, less what any entry was credited for that key since then, never
-- past what the entry's slots or roll held. A gain at a counter, just after one, or of a
-- key an opened container names is taken into every entry's reading instead.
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
    local credited = false
    for _, e in ipairs(kept) do
        local cap = e.absorb and nil or L.capOf(e)
        for key, before in pairs(e.before) do
            local gain = (after[key] or 0) - before
                - ((L.explained[key] or 0) - (e.explainedAt[key] or 0))
            if gain > 0 then
                if cap == nil or busy or absorbing[key] then
                    e.before[key] = before + gain
                else
                    local credit = math.min(gain, (cap[key] or 0) - (e.credited[key] or 0))
                    if credit > 0 and L.add(key, e.links[key], credit) then
                        L.explained[key] = (L.explained[key] or 0) + credit
                        e.credited[key] = (e.credited[key] or 0) + credit
                        credited = true
                    end
                end
            end
        end
    end
    L.pending = L.owed(L.pending)
    if credited then
        L.startClock()
        L.notify()
    end
end

-- The entries in `list` still open, absorbing, or owed something.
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

-- The counted window whose coin a rise now is: open, or closed this recently.
function L.coinWindowAt(now)
    local w = L.window
    if w ~= nil and w.coin and not w.absorb then return w end
    local closed = L.coinWindow
    if closed ~= nil and now - closed.closedAt <= L.COIN_SIGNAL_SECONDS then return closed end
    return nil
end

-- Whether coin now is none of the session's: a counter's, a quest's, or a container's.
function L.coinBlocked(now)
    if L.busy(now) then return true end
    local w = L.window
    if w ~= nil and w.absorb then return true end
    local closed = L.itemWindowClosedAt
    return closed ~= nil and now - closed <= L.COIN_SIGNAL_SECONDS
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
        -- Coin the client will not state: each cleared coin slot vouches for the one rise
        -- after it.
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
            L.addCoin(credit)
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
        L.addCoin(rise)
        return
    end
    L.held = L.recent(L.held, now)
    if #L.held < L.MAX_HELD then L.held[#L.held + 1] = { at = now, copper = rise } end
end

-- A rise a coin window could not take, counted as a group's share: a loot-money line beside
-- the window has no rise of its own. In a window whose coin the client will not state it
-- also spends a cleared slot's voucher, so the slot vouches for no later rise.
function L.pairShare(w, rise)
    if w.coinUnread then w.coinRises = w.coinRises + 1 end
    L.addCoin(rise)
end

-- CHAT_MSG_MONEY: none of its arguments is read. Inside a coin window it first answers a
-- rise the window took before its line came. Otherwise it vouches for one rise beside it:
-- the one held, or, beside two or more it cannot tell apart, none of them.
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
            -- One of them was loot: an unread slot's voucher is spent with it.
            if w.coinUnread then w.coinRises = w.coinRises + 1 end
            w.held = {}
        elseif #w.lines < L.MAX_HELD then
            w.lines[#w.lines + 1] = { at = now }
        end
        return
    end
    L.held = L.recent(L.held, now)
    if #L.held == 1 then
        L.addCoin(table.remove(L.held, 1).copper)
        return
    elseif #L.held > 1 then
        L.held = {}
        return
    end
    L.signals = L.recent(L.signals, now)
    if #L.signals < L.MAX_HELD then L.signals[#L.signals + 1] = { at = now } end
end

-- ── The session ─────────────────────────────────────────────────────────────

function L.newSession()
    L.forget()
    L.sessionAt = L.serverNow()
    L.replace()
end

function L.resume()
    local store = L.store(false)
    if store then
        local keys = L.countKeys(store.items)
        if store.keys ~= keys then store.keys = keys end
    end
end

function L.onEnterWorld(isInitialLogin, isReloadingUi)
    if not L.entered then
        L.entered = true
        local login, reloading = L.plain(isInitialLogin), L.plain(isReloadingUi)
        if login == true then
            L.newSession()
        elseif reloading == true then
            L.resume()
        else
            local store = L.store(false)
            local left = store and L.int(store.left, 1, L.MAX_WHOLE)
            local now = L.serverNow()
            if left and now and now >= left and now - left <= L.RESUME_SECONDS then
                L.resume()
            else
                L.newSession()
            end
        end
    end
    L.inWorld = true
    L.dirty, L.carried = true, nil
    L.away = L.readAway()
    L.lastMoney = L.baseline()
    L.syncClock()
    local shown = L.shared.onEnterWorld
    if L.callable(shown) then pcall(shown) end
end

function L.onLeave()
    L.bank()
    L.inWorld = false
    local store = L.store(false)
    if store then store.left = L.serverNow() end
end

function L.onFlags(unit)
    if L.plain(unit) ~= "player" then return end
    L.away = L.readAway()
    L.syncClock()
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
--- one opens or closes. It carries no price, no link and no source. Answers whether `fn` is
--- held.
function BBB:LootSessionListen(fn)
    if type(fn) ~= "function" then return false end
    for _, held in ipairs(L.listeners) do
        if rawequal(held, fn) then return true end
    end
    L.listeners[#L.listeners + 1] = fn
    return true
end

--- A new session now, the frame's place and open state kept: the tally, the coin and the
--- clock start over. Answers true.
function BBB:LootSessionReset()
    L.forget()
    L.sessionAt = L.serverNow()
    L.replace()
    L.lastMoney = L.baseline()
    L.notify()
    return true
end

-- ── The reading ─────────────────────────────────────────────────────────────

function L.saleFigures(id, link, n)
    if not L.callable(BBB.StackSaleFigures) then return nil, nil end
    local ok, vendor, figures = pcall(BBB.StackSaleFigures, BBB, id, link, n)
    if not ok then return nil, nil end
    if type(vendor) ~= "number" or vendor ~= vendor or vendor < 0 then vendor = nil end
    figures = type(figures) == "table" and figures or nil
    -- What one seller asks for a version is no worth: it counts at the item's cheapest of any.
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

function L.byWorth(a, b)
    if a.value ~= b.value then return a.value > b.value end
    if (a.name or "") ~= (b.name or "") then return (a.name or "") < (b.name or "") end
    return tostring(a.key) < tostring(b.key)
end

-- One item's figure: the larger of its leading auction figure for the count after the
-- house's cut and what a vendor pays for it; an item that can never be listed at the
-- vendor's alone.
function L.value(out, key, entry, memo)
    local id, variant = L.keyParts(key)
    local n = type(entry) == "table" and L.int(entry.n, 1, L.MAX_COUNT) or nil
    if id == nil or n == nil then return nil end
    out.counted = out.counted + 1
    local link = type(entry.link) == "string" and entry.link or nil
    local vendor, f = L.saleFigures(id, link, n)
    if vendor == nil then
        out.unread = true
        vendor = 0
    end
    local listable = not L.neverListable(id, memo)
    local net, basis
    if f and f.buyoutNet then
        net, basis = f.buyoutNet, "buyout"
    elseif f and f.marketNet then
        net, basis = f.marketNet, "market"
    end
    local row = { key = key, id = id, variant = variant, link = link, name = L.linkName(link),
        n = n }
    if listable and net and net >= vendor then
        out.auction = out.auction + net
        row.value, row.basis, row.quote, row.exact = net, basis, f.quote, f.exact == true
        row.at = L.stamp(f.quote, basis)
        if row.at and (out.oldest == nil or row.at < out.oldest.at) then
            out.oldest = { quote = f.quote, basis = basis, at = row.at }
        end
        return row
    end
    if vendor > 0 then
        out.vendor = out.vendor + vendor
        if listable and net == nil then out.vendorOnly = out.vendorOnly + 1 end
        row.value, row.basis = vendor, "vendor"
        return row
    end
    if listable then out.unpriced = out.unpriced + 1 end
    return nil
end

function L.reading()
    local store = L.store(false)
    local figures = BBB.IN_GAME_PRICE_DELIVERY_ENABLED and true or false
    local out = { figures = figures, clock = L.clockNow(), coin = 0, counted = 0,
        refused = 0, rows = {}, unread = false }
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
    out.auction, out.vendor, out.unpriced, out.vendorOnly = 0, 0, 0, 0
    local all, memo = {}, {}
    for key, entry in pairs(items) do
        local row = L.value(out, key, entry, memo)
        if row then all[#all + 1] = row end
    end
    table.sort(all, L.byWorth)
    for i = 1, math.min(L.ROWS, #all) do out.rows[i] = all[i] end
    out.items = out.auction + out.vendor
    if out.clock ~= nil and out.clock >= L.PER_HOUR_FLOOR_SECONDS then
        out.perHour = math.floor((out.items + out.coin) * 3600 / out.clock)
    end
    return out
end

-- A row's (or the stamp's) source-and-age words, or nil for a vendor figure.
function L.ageText(row)
    if type(row) ~= "table" or row.basis == "vendor" or type(row.quote) ~= "table"
        or not L.callable(BBB.PriceAgeText) then
        return nil
    end
    local ok, text = pcall(BBB.PriceAgeText, BBB, row.quote,
        row.basis == "market" and "market" or nil, true)
    if ok and type(text) == "string" and text ~= "" then return text end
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
    -- Where the client named no bag (BAG_UPDATE refused), every settle may have changed one.
    BAG_UPDATE_DELAYED = function()
        if not L.bagsNamed then L.dirty = true end
        if #L.pending > 0 then L.settle() end
    end,
    PLAYER_MONEY = function() L.onMoney() end,
    CHAT_MSG_MONEY = function() L.onMoneyLine() end,
    START_LOOT_ROLL = function(rollID, rollTime) L.onRoll(rollID, rollTime) end,
    UNIT_SPELLCAST_SUCCEEDED = function(unit, castGuid, spellId) L.onCast(unit, castGuid, spellId) end,
    PLAYER_FLAGS_CHANGED = function(unit) L.onFlags(unit) end,
    PLAYER_ENTERING_WORLD = function(login, reloading) L.onEnterWorld(login, reloading) end,
    PLAYER_LEAVING_WORLD = function() L.onLeave() end,
    PLAYER_LOGOUT = function() L.onLeave() end,
    QUEST_TURNED_IN = function() L.onQuestTurnedIn() end,
}
for event in pairs(L.COUNTERS) do
    L.HANDLERS[event] = function() L.onCounter(event) end
end

function L.dispatch(_, event, ...)
    if BBB.LOOT_SESSION_ENABLED == false then return end
    local handler = L.HANDLERS[event]
    if handler ~= nil then pcall(handler, ...) end
end

-- The unit events the session hears for the player alone, where the client can say so.
L.PLAYER_EVENTS = { UNIT_SPELLCAST_SUCCEEDED = true, PLAYER_FLAGS_CHANGED = true }

-- A private frame: AceEvent binds one callback per (addon, event), and other files hold
-- PLAYER_MONEY and BAG_UPDATE_DELAYED there. Each registration is pcall'd, so a client
-- that refuses one event loses only what that event proves.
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

--- The session as it stands, valued now: `{ figures, clock, coin, items, auction, vendor,
--- unpriced, vendorOnly, counted, perHour, oldest, rows, unread, refused }` (see
--- L.reading). The frame sets `onChange` (a credit or a reset) and `onEnterWorld`.
shared.reading = L.reading
shared.ageText = L.ageText

function shared.open()
    local store = L.store(false)
    return store ~= nil and store.open == true
end

function shared.setOpen(on)
    if on then
        local store = L.store(true)
        if store == nil then return false end
        store.open = true
        return true
    end
    local store = L.store(false)
    if store ~= nil then store.open = nil end
    return true
end

function shared.place()
    local store = L.store(false)
    if store == nil then return nil end
    local x, y = L.int(store.x, 0, L.PLACE_MAX), L.int(store.y, 0, L.PLACE_MAX)
    if x == nil or y == nil then return nil end
    return x, y
end

function shared.setPlace(x, y)
    x, y = tonumber(x), tonumber(y)
    if x == nil or y == nil or x ~= x or y ~= y then return false end
    x = math.max(0, math.min(L.PLACE_MAX, math.floor(x + 0.5)))
    y = math.max(0, math.min(L.PLACE_MAX, math.floor(y + 0.5)))
    local store = L.store(true)
    if store == nil then return false end
    store.x, store.y = x, y
    return true
end

BBB._lootSessionShared = shared
