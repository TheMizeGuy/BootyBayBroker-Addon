-- ItemLock.lua — the item lock, Retail and WoW Forever (`_Mainline.toc` alone lists it).
-- A carried stack the player locks is held: no press of the addon sells, posts, mails,
-- destroys, deletes or moves it away. The lock is keyed by the stack's GUID and followed
-- through merges, splits and sorts by count per item key; every lane asks one predicate,
-- BBB.Containers.playerHeld or playerHeldKey. The put-back after the game's sort is
-- ItemLockSort.lua's, handed this file's private table at load.
--
-- "Locked" is the client's word for a slot in use on every bag reader, so the code says
-- "held" and never uses that word.

local ADDON_NAME, BBB = ...

local Containers = BBB.Containers

local IL = {}
local L = { addon = ADDON_NAME }

L.STORE_KEY = "itemLocks"
L.STORE_VERSION = 1
-- The most slots one carried bag is walked to; no shipped bag comes near it.
L.SLOT_CEILING = 200
L.EQUIPMENT_SLOTS = 19
L.EQUIPMENT_CEILING = 30

-- Per session and never saved.
L.state = { db = false, raw = false, records = {}, readOnly = false, unreadable = false,
    seq = 0, said = false, first = true }
-- Per item key, the key's stacks at its last settled look: { stacks, exit }.
L.s0 = {}
-- GUIDs a container pickup the put-back did not issue named, each with the slot it was
-- picked up from: re-homed at the next look if the stack left that slot.
L.rehome = {}
-- GUIDs whose lock went away while a merchant was open, by the visit it went away in.
L.awayVisit = {}
-- GUIDs of carried locks whose stack held more units at a look its key sat out than at its
-- last settled look, with the most it held: units that joined a held stack are followed out.
-- A peak is its lock's alone: it goes when the lock goes or its key settles.
L.peak = {}
-- GUIDs of the locks reconciliation made this session, and of those the ones standing in
-- a home an older lock still claims.
L.made, L.young = {}, {}
-- GUIDs of the locks a loading screen's span made while it is still in doubt, undone where
-- every lock of its base comes back whole.
L.spanMade = {}
-- GUIDs of the saved locks whose key has had no settled look this session: only these
-- may re-bind to the stack in their last slot once the key has a snapshot.
L.fresh = {}
-- Where the predicate last found a lock's stack: believed only after a read proves it.
L.spot = {}
L.rev, L.serial = 0, 0
-- Full looks begun, and the count when the last one was asked for (L.lookSoon).
L.lookSeq, L.lookAsked = 0, 0
L.listeners = {}
L.returning = false
-- `closed`: a window closed since the last look, which still counts as one at that look.
L.exit = { count = 0, visit = 0, open = {}, closed = false, lingering = {} }
-- GUIDs of the locks that went away this session, each with how recently.
L.awayAt, L.awayStamp = {}, 0
-- Each carried bag's slot count at the last look.
L.bagSlots = {}
-- A loading screen takes the carried items away with no bag event and gives them back in
-- bursts after it: from its first signal until the grace after its last, every look counts
-- as one with a window open. `inside`: between leaving and entering; every session begins
-- inside one, since the addon loads during the loading screen.
L.world = { seen = true, inside = true, at = nil }
-- Seconds a loading screen's start holds every look while no end is heard (`left`, from
-- `since`): the session's own start, which always ends with PLAYER_ENTERING_WORLD, has none.
L.WORLD_CEILING = 120
L.WORLD_EVENTS = { LOADING_SCREEN_ENABLED = true, PLAYER_LEAVING_WORLD = true,
    PLAYER_ENTERING_WORLD = false, LOADING_SCREEN_DISABLED = false }
L.seen = { looked = false }
-- The windows a stack can leave the bags through by hand.
L.EXIT_EVENTS = {
    MERCHANT_SHOW = { "merchant", true }, MERCHANT_CLOSED = { "merchant", false },
    BANKFRAME_OPENED = { "bank", true }, BANKFRAME_CLOSED = { "bank", false },
    MAIL_SHOW = { "mail", true }, MAIL_CLOSED = { "mail", false },
    TRADE_SHOW = { "trade", true }, TRADE_CLOSED = { "trade", false },
    AUCTION_HOUSE_SHOW = { "auction", true }, AUCTION_HOUSE_CLOSED = { "auction", false },
    GUILDBANKFRAME_OPENED = { "guild", true }, GUILDBANKFRAME_CLOSED = { "guild", false },
    VOID_STORAGE_OPEN = { "void", true }, VOID_STORAGE_CLOSE = { "void", false },
}
L.EXIT_FRAMES = { "MerchantFrame", "BankFrame", "MailFrame", "TradeFrame",
    "AuctionHouseFrame", "AuctionFrame", "GuildBankFrame", "VoidStorageFrame",
    "ProfessionsCustomerOrdersFrame" }
-- The same windows as the interaction manager names them (Enum.PlayerInteractionType); a
-- crafting order takes the reagents the player hands it. Blizzard's own code also names the
-- order window ProfessionsCustomerOrders, which the generated documentation does not list.
L.INTERACTIONS = { Merchant = "merchant", Banker = "bank", CharacterBanker = "bank",
    AccountBanker = "bank", MailInfo = "mail", TradePartner = "trade", Auctioneer = "auction",
    GuildBanker = "guild", VoidStorageBanker = "void", ProfessionsCustomerOrder = "order",
    ProfessionsCustomerOrders = "order" }
L.INTERACTION_EVENTS = { PLAYER_INTERACTION_MANAGER_FRAME_SHOW = true,
    PLAYER_INTERACTION_MANAGER_FRAME_HIDE = false }

-- ── Small helpers ───────────────────────────────────────────────────────────

-- The lock trace (ItemLockTrace.lua), resolved at call time: nothing where it is absent, and
-- nothing it does reaches the lock.
function L.trace(kind, ...)
    local t = BBB.ItemLockTrace
    if type(t) == "table" and type(t.note) == "function" then pcall(t.note, kind, ...) end
end

function L.short(guid)
    local t = BBB.ItemLockTrace
    if type(t) ~= "table" or type(t.short) ~= "function" then return nil end
    local ok, short = pcall(t.short, guid)
    return ok and short or nil
end

-- Whether the trace is writing rows: the look's own trace work runs only then.
function L.recording()
    local t = BBB.ItemLockTrace
    if type(t) ~= "table" or type(t.recording) ~= "function" then return false end
    local ok, on = pcall(t.recording)
    return ok and BBB.PlainValue(on) == true
end

function L.fail(where, err)
    local t = BBB.ItemLockTrace
    if type(t) == "table" and type(t.fail) == "function" then pcall(t.fail, where, err) end
end

function L.callable(value) return type(value) == "function" end

function L.now()
    local fn = rawget(_G, "GetTime")
    if not L.callable(fn) then return nil end
    local ok, value = pcall(fn)
    value = ok and BBB.PlainValue(value) or nil
    if type(value) == "number" and value == value then return value end
    return nil
end

function L.say(text)
    if L.callable(BBB.Print) then pcall(BBB.Print, BBB, text) end
end

function L.slotKey(bag, slot) return tostring(bag) .. ":" .. tostring(slot) end

-- Whether the lock has any effect (Preferences.lua `bags.lockEnabled`): the player's own
-- choice, BBB.ITEM_LOCK_DEFAULT where they never made one, and, where the profile cannot be
-- read, on only while a lock is stored or the default is on. Off, every lock is kept and
-- still followed.
function L.enabled()
    local ok, bags = false, nil
    if L.callable(BBB.ProfileTable) then ok, bags = pcall(BBB.ProfileTable, BBB, "bags") end
    if not ok or type(bags) ~= "table" then
        return #L.sync().records > 0 or BBB.ITEM_LOCK_DEFAULT == true
    end
    local chosen = bags.lockEnabled
    if type(chosen) == "boolean" then return chosen end
    return BBB.ITEM_LOCK_DEFAULT == true
end

-- Whether the saved store standing now is the one L.sync last read, so a read now writes
-- nothing.
function L.storeRead()
    local st = L.state
    local db = rawget(_G, "BootyBayBrokerCharDB")
    local raw = type(db) == "table" and db[L.STORE_KEY] or nil
    return st.db == db and st.raw == raw
end

function L.whole(value)
    return type(value) == "number" and value == value and value ~= math.huge
        and value ~= -math.huge and value == math.floor(value)
end

function L.shown(name)
    local frame = rawget(_G, name)
    if type(frame) ~= "table" or not L.callable(frame.IsShown) then return false end
    local ok, shown = pcall(frame.IsShown, frame)
    return ok and BBB.PlainValue(shown) == true
end

function L.capLink(link)
    if type(link) ~= "string" then return nil end
    if #link > (tonumber(BBB.ITEM_LOCK_LINK_MAX_BYTES) or 255) then return nil end
    return link
end

-- ── Identity: keys and GUIDs ────────────────────────────────────────────────

-- A slot's item key and whether it is the base id standing in for a variant the key
-- grammar cannot name.
function L.keyOf(record)
    if record.key ~= nil then return record.key, false end
    local id = tonumber(record.itemId)
    if id then return "i:" .. id, true end
    return nil, false
end

function L.baseOf(key)
    return type(key) == "string" and tonumber(key:match("^i:(%d+)")) or nil
end

-- Two keys name one stack's item: equal, or one of them the base id marked loose (a link
-- with no representable key) and the ids agree.
function L.keysMatch(a, aLoose, b, bLoose)
    if type(a) ~= "string" or type(b) ~= "string" then return false end
    if a == b then return true end
    if not (aLoose or bLoose) then return false end
    local id = L.baseOf(a)
    return id ~= nil and id == L.baseOf(b)
end

-- The key-wide guards' match, erring toward held: a base id, loose or asked for alone,
-- names every version of its item.
function L.keysNear(a, aLoose, b, bLoose)
    if type(a) ~= "string" or type(b) ~= "string" then return false end
    return L.keysMatch(a, aLoose or not a:find(":", 3, true), b, bLoose or not b:find(":", 3, true))
end

-- Whether two links can name one version of their item: by the version each names where both
-- read one, else by the links themselves; a missing link says nothing.
function L.sameVersion(a, b)
    if type(a) ~= "string" or type(b) ~= "string" then return true end
    local read = BBB.Containers and BBB.Containers.LinkVersionOf
    if L.callable(read) then
        local ida, va = read(a)
        local idb, vb = read(b)
        if ida ~= nil and idb ~= nil then return ida == idb and va == vb end
    end
    return a == b
end

-- One ItemLocation, reused for every read.
function L.location()
    local api = rawget(_G, "ItemLocation")
    if L.loc ~= nil and L.locApi == api then return L.loc end
    L.loc, L.locApi = nil, api
    if type(api) ~= "table" or not L.callable(api.CreateEmpty) then return nil end
    local ok, location = pcall(api.CreateEmpty, api)
    if ok and type(location) == "table" and L.callable(location.SetBagAndSlot) then
        L.loc = location
    end
    return L.loc
end

function L.guidOf(location)
    local item = rawget(_G, "C_Item")
    if type(item) ~= "table" or not L.callable(item.GetItemGUID) then return nil end
    if L.callable(item.DoesItemExist) then
        local ok, exists = pcall(item.DoesItemExist, location)
        if not ok or BBB.PlainValue(exists) ~= true then return nil end
    end
    local ok, guid = pcall(item.GetItemGUID, location)
    if not ok then return nil end
    guid = BBB.PlainValue(guid)
    if type(guid) == "string" and guid ~= "" then return guid end
    return nil
end

-- The GUID of the stack in (bag, slot), or nil for none or one that cannot be read.
function L.guidAt(bag, slot)
    local location = L.location()
    if location == nil or not pcall(location.SetBagAndSlot, location, bag, slot) then
        return nil
    end
    return L.guidOf(location)
end

function L.isCarried(bag)
    for _, carried in ipairs(Containers.carriedBags()) do
        if carried == bag then return true end
    end
    return false
end

-- The keyring's container where the client has one, else nil.
function L.keyring()
    local enum = rawget(_G, "Enum")
    local index = type(enum) == "table" and enum.BagIndex or nil
    local id = type(index) == "table" and index.Keyring or nil
    if not L.whole(id) then id = rawget(_G, "KEYRING_CONTAINER") end
    if not L.whole(id) or L.isCarried(id) then return nil end
    return id
end

-- The last equipment slot: every inventory slot before the first bag's, which on Retail
-- includes the profession tools and accessories.
function L.wornSlots()
    local ns = rawget(_G, "C_Container")
    local slotOf = type(ns) == "table" and ns.ContainerIDToInventoryID or nil
    if L.callable(slotOf) then
        local ok, first = pcall(slotOf, 1)
        first = ok and BBB.PlainValue(first) or nil
        if L.whole(first) and first > L.EQUIPMENT_SLOTS then
            return math.min(first - 1, L.EQUIPMENT_CEILING)
        end
    end
    local offset = rawget(_G, "CONTAINER_BAG_OFFSET")
    if L.whole(offset) and offset > L.EQUIPMENT_SLOTS then
        return math.min(offset, L.EQUIPMENT_CEILING)
    end
    return L.EQUIPMENT_SLOTS
end

-- The GUIDs on the character and in no carried slot: what it wears, the bags in its bag
-- slots and the keys in its keyring. An empty set where they cannot be read.
function L.equippedGuids()
    local out = {}
    local location = L.location()
    if location == nil then return out end
    if L.callable(location.SetEquipmentSlot) then
        local function wear(index)
            if pcall(location.SetEquipmentSlot, location, index) then
                local guid = L.guidOf(location)
                if guid then out[guid] = true end
            end
        end
        local last = L.wornSlots()
        for index = 1, last do wear(index) end
        local ns = rawget(_G, "C_Container")
        local slotOf = type(ns) == "table" and ns.ContainerIDToInventoryID or nil
        if L.callable(slotOf) then
            for _, bag in ipairs(Containers.carriedBags()) do
                local ok, index = pcall(slotOf, bag)
                index = ok and BBB.PlainValue(index) or nil
                if L.whole(index) and index > last then wear(index) end
            end
        end
    end
    local ring, api = L.keyring(), Containers.readApi()
    if ring ~= nil and api ~= nil then
        -- Blizzard's own ContainerFrame.lua sizes the keyring with GetKeyRingSize alone.
        local size = Containers.slotCountOf(api, ring, L.SLOT_CEILING, true)
        local sized = rawget(_G, "GetKeyRingSize")
        if L.callable(sized) then
            local ok, n = pcall(sized)
            n = ok and BBB.PlainValue(n) or nil
            if L.whole(n) and n > size and n <= L.SLOT_CEILING then size = n end
        end
        for slot = 1, size do
            local guid = L.guidAt(ring, slot)
            if guid then out[guid] = true end
        end
    end
    return out
end

-- ── The snapshot of the carried bags ────────────────────────────────────────

-- A carried bag's family (0 takes any item), or nil where it cannot be read.
function L.bagFamily(bag)
    if bag == 0 then return 0 end
    local ns = rawget(_G, "C_Container")
    local fn = type(ns) == "table" and ns.GetContainerNumFreeSlots or nil
    if not L.callable(fn) then return nil end
    local ok, _, family = pcall(fn, bag)
    family = ok and BBB.PlainValue(family) or nil
    return L.whole(family) and family or nil
end

-- One slot as the lock reads it, or nil for an empty slot. A slot the client would not answer
-- for is a stack of no item, in use, marked `unknown`.
function L.stackOf(api, bag, slot)
    local record, unreadable = Containers.readSlot(api, bag, slot, nil, true)
    if record == nil then
        if not unreadable then return nil end
        return { bag = bag, slot = slot, count = 0, inUse = true, unknown = true,
            guid = L.guidAt(bag, slot) }
    end
    local key, loose = L.keyOf(record)
    return { bag = bag, slot = slot, key = key, loose = loose or nil, itemId = record.itemId,
        count = record.count, inUse = record.locked, link = record.link,
        guid = L.guidAt(bag, slot) }
end

function L.addStack(snap, stack)
    snap.stacks[#snap.stacks + 1] = stack
    snap.at[L.slotKey(stack.bag, stack.slot)] = stack
    if stack.guid then snap.byGuid[stack.guid] = stack end
    local key = stack.key
    if key == nil then
        snap.unknown[stack.bag] = true
        return
    end
    local list = snap.byKey[key]
    if list == nil then list = {}; snap.byKey[key] = list end
    list[#list + 1] = stack
    snap.totals[key] = (snap.totals[key] or 0) + stack.count
    if stack.inUse then snap.busy[key] = true end
    if stack.guid == nil then snap.blind[key] = true end
end

-- Every carried stack: { stacks, at, byGuid, byKey, totals, busy, blind, unknown, bags,
-- order }. `busy` and `blind` name the keys with a stack in use or with an unreadable GUID,
-- `unknown` the bags with a stack that names no item.
function L.snapshot()
    local api = Containers.readApi()
    if api == nil then return nil end
    local snap = { stacks = {}, at = {}, byGuid = {}, byKey = {}, totals = {}, busy = {},
        blind = {}, unknown = {}, bags = {}, order = {} }
    local reagent = Containers.reagentBagIndex()
    for _, bag in ipairs(Containers.carriedBags()) do
        local slots = Containers.slotCountOf(api, bag, L.SLOT_CEILING, true)
        local family = L.bagFamily(bag)
        snap.bags[bag] = { slots = slots, family = family, reagent = bag == reagent,
            ordinary = bag ~= reagent and family == 0 }
        snap.order[#snap.order + 1] = bag
        for slot = 1, slots do
            local stack = L.stackOf(api, bag, slot)
            if stack then L.addStack(snap, stack) end
        end
    end
    return snap
end

-- ── The store ───────────────────────────────────────────────────────────────

function L.valid(entry)
    return type(entry) == "table" and type(entry.guid) == "string" and entry.guid ~= ""
        and type(entry.key) == "string"
end

-- A clean copy of a record: the shape the pure functions read and answer.
function L.copy(r)
    local function num(v) return L.whole(v) and v or nil end
    return { guid = r.guid, key = r.key, loose = r.loose == true or nil,
        link = L.capLink(r.link), homeBag = num(r.homeBag), homeSlot = num(r.homeSlot),
        lastBag = num(r.lastBag), lastSlot = num(r.lastSlot), count = num(r.count),
        away = r.away == true or nil, seq = num(r.seq) or 0 }
end

-- A saved store's entries in order, and whether they stand at 1..n with no hole.
function L.entriesOf(entries)
    local keys = {}
    for key in pairs(entries) do
        if L.whole(key) and key >= 1 then keys[#keys + 1] = key end
    end
    table.sort(keys)
    local list, dense = {}, true
    for i, key in ipairs(keys) do
        list[i] = entries[key]
        dense = dense and key == i
    end
    return list, dense
end

-- The records as the store holds them, re-read whenever the saved table changed. A newer
-- version's store is read-only whatever its shape; this version's own is closed up over
-- a hole, which every later write counts across.
function L.sync()
    local st = L.state
    local db = rawget(_G, "BootyBayBrokerCharDB")
    local raw = type(db) == "table" and db[L.STORE_KEY] or nil
    if st.db == db and st.raw == raw then return st end
    st.db, st.raw = db, raw
    st.readOnly, st.unreadable, st.records, st.seq = false, false, {}, 0
    L.rev = L.rev + 1
    if raw == nil then return st end
    local v = type(raw) == "table" and raw.v or nil
    local newer = L.whole(v) and v > L.STORE_VERSION
    local entries = type(raw) == "table" and raw.entries or nil
    if not newer and (not L.whole(v) or v < 1 or type(entries) ~= "table") then
        st.unreadable = true
        return st
    end
    st.readOnly = newer
    st.seq = L.whole(raw.seq) and raw.seq or 0
    local list, dense = {}, true
    if type(entries) == "table" then list, dense = L.entriesOf(entries) end
    if not dense and not newer then
        for key in pairs(entries) do
            if L.whole(key) then entries[key] = nil end
        end
        for i, entry in ipairs(list) do entries[i] = entry end
    end
    for _, entry in ipairs(list) do
        if L.valid(entry) then
            if not newer then L.normalise(entry) end
            st.records[#st.records + 1] = newer and L.copy(entry) or entry
            st.seq = math.max(st.seq, entry.seq or 0)
        end
    end
    for _, r in ipairs(st.records) do
        if r.seq == nil then r.seq = L.nextSeq() end
    end
    -- An earlier build could save locks of two items on one GUID: the first keeps it. Two
    -- of one item are one stack's, which rule 6 merges at its key's look.
    if not newer then
        local named = {}
        for _, r in ipairs(st.records) do
            local first = named[r.guid]
            if first == nil then
                named[r.guid] = r
            elseif not L.keysMatch(first.key, first.loose, r.key, r.loose) then
                L.yield(r, true)
            end
        end
    end
    for _, r in ipairs(st.records) do
        if st.first and r.away ~= true then L.fresh[r.guid] = true end
    end
    st.first = false
    return st
end

L.NUMBERS = { "homeBag", "homeSlot", "lastBag", "lastSlot", "count", "seq" }

-- This version's own entry, read in place: a number field that is not a finite whole
-- number reads as absent, so no corrupt cell can raise in a comparison.
function L.normalise(entry)
    for _, field in ipairs(L.NUMBERS) do
        if entry[field] ~= nil and not L.whole(entry[field]) then entry[field] = nil end
    end
end

function L.records() return L.sync().records end

-- The saved table the lock press writes, made where none can be read; nil while a newer
-- version's store is in force.
function L.writable()
    local st = L.sync()
    if st.readOnly then return nil end
    local db = st.db
    if type(db) ~= "table" then
        db = L.callable(BBB.CharacterDb) and BBB.CharacterDb(true) or nil
        if type(db) ~= "table" then return nil end
    end
    local raw = db[L.STORE_KEY]
    if st.unreadable or type(raw) ~= "table" then
        raw = { v = L.STORE_VERSION, seq = st.seq, entries = {} }
        db[L.STORE_KEY] = raw
        L.sync()
    end
    return raw
end

function L.nextSeq()
    local st = L.sync()
    st.seq = st.seq + 1
    if not st.readOnly and type(st.raw) == "table" then st.raw.seq = st.seq end
    return st.seq
end

-- Replace `olds` with `news` wherever the records live: the saved entries, or the
-- session's copies under a newer version's store.
function L.replace(olds, news)
    local st = L.sync()
    local target = st.readOnly and st.records or nil
    if target == nil then
        local raw = L.writable()
        if raw == nil then return end
        target = raw.entries
    end
    local drop = {}
    for _, r in ipairs(olds) do drop[r] = true end
    for i = #target, 1, -1 do
        if drop[target[i]] then table.remove(target, i) end
    end
    for _, r in ipairs(news) do target[#target + 1] = r end
    if not st.readOnly then
        st.records = {}
        for _, entry in ipairs(target) do
            if L.valid(entry) then st.records[#st.records + 1] = entry end
        end
    end
    L.rev = L.rev + 1
end

L.FIELDS = { "guid", "key", "loose", "link", "homeBag", "homeSlot", "lastBag", "lastSlot",
    "count", "away", "seq" }

-- Whether two lists hold the same locks, field for field.
function L.same(a, b)
    if #a ~= #b then return false end
    local byGuid = {}
    for _, r in ipairs(b) do byGuid[r.guid] = r end
    for _, r in ipairs(a) do
        local other = byGuid[r.guid]
        if other == nil then return false end
        for _, field in ipairs(L.FIELDS) do
            if r[field] ~= other[field] then return false end
        end
    end
    return true
end

-- The lock on each GUID, and the locks by base item id (a key of another grammar by
-- itself), rebuilt when the records change.
function L.index()
    local st = L.sync()
    local index = L.indexed
    if index ~= nil and index.records == st.records and index.rev == L.rev then return index end
    index = { records = st.records, rev = L.rev, byGuid = {}, byBase = {} }
    for _, r in ipairs(st.records) do
        index.byGuid[r.guid] = index.byGuid[r.guid] or r
        local at = L.baseOf(r.key) or r.key
        local list = index.byBase[at]
        if list == nil then list = {}; index.byBase[at] = list end
        list[#list + 1] = r
    end
    L.indexed = index
    return index
end

function L.notify()
    for _, fn in ipairs(L.listeners) do
        local ok, err = pcall(fn)
        if not ok then L.fail("listener", err) end
    end
end

-- Unlock `list`; each one's peak goes with it, and every peak with the last lock.
function L.drop(list)
    -- The player's own release inside a loading screen's span leaves its key to the ordinary
    -- rules until it next settles.
    for _, r in ipairs(list) do
        local prev = L.s0[r.key]
        if prev and (prev.span ~= nil or L.worldGrace()) then prev.span = false end
    end
    L.replace(list, {})
    local sets = { L.peak, L.made, L.young, L.fresh, L.rehome, L.awayVisit, L.spot, L.awayAt,
        L.spanMade }
    for _, r in ipairs(list) do
        for _, set in ipairs(sets) do set[r.guid] = nil end
    end
    if #L.records() == 0 then L.peak = {} end
    L.notify()
end

-- A lock whose GUID a carried stack of another item reads gives that GUID up for one of its
-- own that no stack can read, made from its age, so one GUID names one lock. Its place in its
-- key's last snapshot and what the session holds by GUID go with it, so its key's next
-- settled look counts it missing, or re-binds a saved lock not yet looked at; a hand pickup
-- that named the GUID named the other item's stack. `kept`: another lock keeps the GUID, and
-- all of that stays with it.
function L.yield(r, kept)
    local taken = {}
    for _, other in ipairs(L.records()) do taken[other.guid] = true end
    local old, base = r.guid, "Lock-" .. tostring(r.seq or 0)
    local guid, n = base, 1
    while taken[guid] do n = n + 1; guid = base .. "-" .. n end
    r.guid = guid
    L.rev = L.rev + 1
    if kept then return end
    for _, set in ipairs({ L.fresh, L.made, L.young, L.awayVisit, L.peak, L.awayAt, L.spanMade }) do
        set[guid], set[old] = set[old], nil
    end
    L.spot[old], L.rehome[old] = nil, nil
    local prev = L.s0[r.key]
    for _, was in ipairs(prev and prev.stacks or {}) do
        if was.guid == old then was.guid = guid end
    end
    for _, was in ipairs(prev and prev.span and prev.span.stacks or {}) do
        if was.guid == old then was.guid = guid end
    end
end

-- Every lock whose GUID `snap` finds on a stack of another item gives it up.
function L.yieldAll(snap)
    local changed = false
    for _, r in ipairs(L.records()) do
        local stack = snap.byGuid[r.guid]
        if stack and stack.key ~= nil
            and not L.keysMatch(r.key, r.loose, stack.key, stack.loose) then
            L.yield(r)
            changed = true
        end
    end
    return changed
end

-- ── D4: following held units by count per item key ──────────────────────────

function L.found(r, stack)
    r.lastBag, r.lastSlot, r.count, r.away = stack.bag, stack.slot, stack.count, nil
    r.link = L.capLink(stack.link) or r.link
end

function L.stackAt(stacks, bag, slot)
    for _, stack in ipairs(stacks or {}) do
        if stack.bag == bag and stack.slot == slot then return stack end
    end
    return nil
end

function L.bySeq(a, b) return (a.seq or 0) < (b.seq or 0) end

function L.newRecord(stack, ctx)
    return { guid = stack.guid, key = stack.key, loose = stack.loose,
        link = L.capLink(stack.link), homeBag = stack.bag, homeSlot = stack.slot,
        lastBag = stack.bag, lastSlot = stack.slot, count = stack.count,
        seq = L.callable(ctx.seq) and ctx.seq() or 0 }
end

-- Records on one GUID become one: the oldest's home and age.
function L.mergeByGuid(records, ended)
    table.sort(records, L.bySeq)
    local keep, out = {}, {}
    for _, r in ipairs(records) do
        local first = keep[r.guid]
        if first == nil then
            keep[r.guid] = r
            out[#out + 1] = r
        else
            if first.away and not r.away then
                first.lastBag, first.lastSlot, first.count, first.away =
                    r.lastBag, r.lastSlot, r.count, nil
            end
            ended[#ended + 1] = r
        end
    end
    return out
end

-- From a lock standing out of its home, the first slot no home claims along the chain of
-- locks each standing in the next one's home; nil where the chain loops, and nil and true
-- where it stops at a claim held by a lock of a key not read at this look (`stale`), which
-- only seems to stand in its home.
function L.chainEnd(records, r, unclaimed, stale)
    local seen = {}
    for _ = 1, #records do
        local bag, slot = r.lastBag, r.lastSlot
        if bag == nil or slot == nil or seen[L.slotKey(bag, slot)] then return nil end
        if unclaimed(bag, slot) then return { bag, slot } end
        seen[L.slotKey(bag, slot)] = true
        local nextR, unread
        for _, other in ipairs(records) do
            if not other.away and other.homeBag == bag and other.homeSlot == slot then
                if other.lastBag ~= bag or other.lastSlot ~= slot then
                    if nextR == nil or (other.seq or 0) < (nextR.seq or 0) then nextR = other end
                elseif stale and stale[other.key] then
                    unread = true
                end
            end
        end
        if nextR == nil then return nil, unread end
        r = nextR
    end
    return nil
end

-- One home has one stack: of the live locks claiming one home, the one standing in it
-- keeps it, else the oldest; every other is homed where it stands. A lock reconciliation
-- made (`made`, a set of GUIDs) never keeps a home an older lock claims, which only the
-- press or the hand moves: it takes the home of a lock of its key that ended in this look
-- (`ended`), else the end of the older lock's chain (L.chainEnd). An older lock whose key
-- was not read at this look (`stale`, a set of keys) only seems to stand where it was
-- last seen, so a claim neither of those settles waits for the look that reads it. Where
-- the bags are read (`snap`), a made lock is homed only in a bag that takes its item (the
-- put-back's L.takes), else in a free slot of one, else nowhere until it stands alone.
-- Settled to a fixed point, since a lock homed where it stands can stand in a home another
-- lock claims; each pass that changes anything homes at least one lock for good.
-- Mutates `records`.
function L.settleHomes(records, made, ended, stale, snap)
    local changed = false
    for _ = 1, #records + 1 do
        if not L.settleOnce(records, made, ended, stale, snap) then break end
        changed = true
    end
    return changed
end

-- Whether `bag` takes the lock's item for certain, as the put-back asks before a stack steps
-- into it (L.takes, ItemLockSort.lua); yes where the bags were not read or the put-back did not
-- load.
function L.takesAt(snap, r, bag)
    local info = snap and snap.bags[bag]
    local stack = snap and snap.byGuid[r.guid]
    if info == nil or stack == nil or not L.callable(L.takes) then return true end
    local ok, yes = pcall(L.takes, info, stack)
    return not ok or yes == true
end

-- A free slot of a bag that takes the lock's item (ItemLockSort.lua's L.freeOrdinary, then
-- L.freeFitting), one no live lock calls home where there is one.
function L.freeFor(snap, records, r)
    local stack = snap and snap.byGuid[r.guid]
    if stack == nil or not L.callable(L.freeOrdinary) then return nil end
    local homes = {}
    for _, o in ipairs(records) do
        if not o.away and o.homeBag ~= nil then homes[L.slotKey(o.homeBag, o.homeSlot)] = true end
    end
    local free = L.freeOrdinary(snap, homes)
    if free == nil and L.callable(L.freeFitting) then free = L.freeFitting(snap, homes, nil, stack) end
    return free and { free.bag, free.slot } or nil
end

function L.settleOnce(records, made, ended, stale, snap)
    made, stale = made or {}, stale or {}
    local claims, count = {}, {}
    for _, r in ipairs(records) do
        if not r.away and r.homeBag ~= nil and r.homeSlot ~= nil then
            local key = L.slotKey(r.homeBag, r.homeSlot)
            local list = claims[key]
            if list == nil then list = {}; claims[key] = list end
            list[#list + 1] = r
            count[key] = (count[key] or 0) + 1
        end
    end
    local order = {}
    for key, list in pairs(claims) do if #list > 1 then order[#order + 1] = key end end
    table.sort(order)
    local vacated = {}
    for _, r in ipairs(ended or {}) do vacated[#vacated + 1] = r end
    table.sort(vacated, L.bySeq)
    local function unclaimed(bag, slot)
        return bag ~= nil and slot ~= nil and (count[L.slotKey(bag, slot)] or 0) == 0
    end
    local function move(r, bag, slot)
        local old = L.slotKey(r.homeBag, r.homeSlot)
        count[old] = count[old] - 1
        r.homeBag, r.homeSlot = bag, slot
        local new = L.slotKey(bag, slot)
        count[new] = (count[new] or 0) + 1
    end
    local changed = false
    for _, key in ipairs(order) do
        local list = claims[key]
        table.sort(list, L.bySeq)
        local keeper, elder = list[1], nil
        for _, r in ipairs(list) do
            if not made[r.guid] then elder = elder or r end
        end
        for _, r in ipairs(list) do
            if r.lastBag == r.homeBag and r.lastSlot == r.homeSlot then keeper = r break end
        end
        local moved, wait = {}, false
        for _, r in ipairs(list) do
            local inHome = r.lastBag == r.homeBag and r.lastSlot == r.homeSlot
            if elder and made[r.guid] and (inHome or r == keeper) then
                local spot, refused
                for _, e in ipairs(vacated) do
                    if e.key == r.key and unclaimed(e.homeBag, e.homeSlot)
                        and L.takesAt(snap, r, e.homeBag) then
                        spot = { e.homeBag, e.homeSlot }
                        break
                    end
                end
                local unread = stale[elder.key]
                if spot == nil and not unread then
                    spot, unread = L.chainEnd(records, elder, unclaimed, stale)
                    if spot and not L.takesAt(snap, r, spot[1]) then
                        spot, refused = L.freeFor(snap, records, r), true
                        if spot and not unclaimed(spot[1], spot[2]) then spot = nil end
                    end
                end
                if spot then
                    move(r, spot[1], spot[2])
                    moved[r], changed = true, true
                    if keeper == r then keeper = elder end
                elseif unread then
                    wait = true
                elseif refused then
                    local old = L.slotKey(r.homeBag, r.homeSlot)
                    count[old] = count[old] - 1
                    r.homeBag, r.homeSlot = nil, nil
                    moved[r], changed = true, true
                    if keeper == r then keeper = elder end
                end
            end
        end
        for _, r in ipairs(list) do
            if not wait and r ~= keeper and not moved[r] and r.lastBag ~= nil
                and not (r.homeBag == r.lastBag and r.homeSlot == r.lastSlot) then
                move(r, r.lastBag, r.lastSlot)
                changed = true
            end
        end
    end
    return changed
end

-- D4, pure. `records` are one item key's locks, `s0` and `s1` the key's carried stacks at
-- its last settled look and now (`s0` nil at the session's first look of the key), `ctx`
-- { exit (a merchant, bank, mail, trade or auction window open at or between the two
-- looks), equipped (set of GUIDs on the character), buyback (set of GUIDs sold in this
-- merchant visit, the merchant still open), rehome (GUIDs a hand pickup named, each with
-- the slot it was picked up from), rebind (set of GUIDs of saved locks not yet looked at
-- this session), young (set of GUIDs of locks reconciliation made still standing in an older
-- lock's home), peak (GUIDs with the most units their stack held since `s0`), seq (the next
-- lock's age), late (`s0` is a settled look's, and this look is not held), returning (a held
-- look that sees a stack it kept unseen come back), span (inside a loading screen's span and at
-- the look that ends it: { stacks, held, left }, the key's stacks at its last settled look,
-- the units its locks held then by GUID, and whether a window has opened since) }. Answers
-- { records, added, ended, away, byHand (a lock a hand pickup named lost units), why (each
-- lock rule 5 ended: "accounted" or "used"), sold (the GUIDs of `away` that may have left with
-- units the bags lost, `L.markSold`) }; the inputs are not changed.
function L.reconcile(records, s0, s1, ctx)
    ctx = ctx or {}
    local out, added, ended, away = {}, {}, {}, {}
    for i, r in ipairs(records) do out[i] = L.copy(r) end
    local now, before, claimed = {}, {}, {}
    for _, stack in ipairs(s1 or {}) do if stack.guid then now[stack.guid] = stack end end
    for _, stack in ipairs(s0 or {}) do if stack.guid then before[stack.guid] = stack end end
    for _, r in ipairs(out) do if now[r.guid] then claimed[r.guid] = true end end

    -- A lock carried when last seen whose GUID is gone takes the stack of its key in its
    -- last seen slot, so a client that re-issues GUIDs loses no lock: every lock where
    -- there is no S0, else only a saved lock this session has not looked at yet (a lock
    -- pressed since has an S0 that follows its units instead).
    -- A saved lock still not found since the session began may be away by then: it takes
    -- the stack only where its count is the lock's too.
    for _, r in ipairs(out) do
        local fresh = ctx.rebind and ctx.rebind[r.guid]
        if now[r.guid] == nil and (not r.away or fresh) and (s0 == nil or fresh) then
            local there = L.stackAt(s1, r.lastBag, r.lastSlot)
            -- Past its key's first settled look, outside a held look, only a stack that look
            -- saw: one new since came in through a window or as loot, not as a late delivery.
            if there and there.guid and not claimed[there.guid]
                and (not r.away or there.count == r.count)
                and not (ctx.late and before[there.guid] == nil) then
                r.guid, claimed[there.guid] = there.guid, true
            end
        end
    end

    if s0 == nil then
        -- No home is decided at this look.
        local sold = {}
        for _, r in ipairs(out) do
            local stack = now[r.guid]
            if stack then
                L.found(r, stack)
            else
                if not r.away then
                    away[#away + 1] = r.guid
                    -- Without a settled count, a sale before this first look is still possible.
                    if not (ctx.equipped and ctx.equipped[r.guid]) then sold[r.guid] = true end
                end
                r.away = true
            end
        end
        out = L.mergeByGuid(out, ended)
        return { records = out, added = added, ended = ended, away = away, why = {}, sold = sold }
    end

    -- Rules 1 to 3. `handLoss`: a lock a hand pickup named lost units in this look; `losers`,
    -- every lock that lost units.
    local loss, missing, handLoss, shrank, lost, losers = 0, {}, false, false, false, {}
    for _, r in ipairs(out) do
        local stack, was = now[r.guid], before[r.guid]
        local high = was and math.max(was.count, ctx.peak and ctx.peak[r.guid] or 0)
        if was and ctx.rehome and ctx.rehome[r.guid] ~= nil
            and (stack == nil or stack.count < high) then
            handLoss = true
        end
        if stack then
            if was and stack.count < high then
                loss, shrank = loss + high - stack.count, true
                losers[#losers + 1] = r
            end
            L.found(r, stack)
        else
            if was and not (ctx.equipped and ctx.equipped[r.guid]) then
                loss = loss + high
                missing[#missing + 1] = r
                losers[#losers + 1] = r
                lost = lost or not was.kept
            end
            if not r.away then away[#away + 1] = r.guid end
            r.away = true
        end
    end

    -- A stack sold in this merchant visit and bought back under a new GUID: the new
    -- stack of its key and count, else the stack of its key that grew by its count (the
    -- client stacked it onto a twin). Only units the bags gained are bought back: a merge,
    -- of free stacks or of a held one, adds none.
    local reclaimed = {}
    if ctx.buyback then
        local gained = 0
        for _, stack in ipairs(s1 or {}) do gained = gained + stack.count end
        for _, stack in ipairs(s0 or {}) do gained = gained - stack.count end
        for _, r in ipairs(out) do
            if r.away and ctx.buyback[r.guid] and not (ctx.equipped and ctx.equipped[r.guid])
                and gained >= (r.count or 0) then
                local taken
                for _, stack in ipairs(s1 or {}) do
                    if stack.guid and not before[stack.guid] and not claimed[stack.guid]
                        and stack.count == r.count then
                        taken = stack
                        break
                    end
                end
                for _, stack in ipairs(s1 or {}) do
                    local was = stack.guid and before[stack.guid] or nil
                    if taken == nil and was and not reclaimed[stack.guid]
                        and stack.count - was.count == r.count then
                        taken = stack
                    end
                end
                if taken then
                    gained = gained - (r.count or 0)
                    r.guid, claimed[taken.guid], reclaimed[taken.guid] = taken.guid, true, true
                    L.found(r, taken)
                end
            end
        end
    end

    local grown, growth, grewKept, grewNew = {}, 0, 0, 0
    for _, stack in ipairs(s1 or {}) do
        if stack.guid and not reclaimed[stack.guid] then
            local was = before[stack.guid]
            local gain = was and (stack.count - was.count) or stack.count
            if gain > 0 then
                grown[#grown + 1] = stack
                growth = growth + gain
                if was then grewKept = grewKept + gain else grewNew = grewNew + gain end
            end
        end
    end
    -- The units of free stacks of S0 that are gone: what a merge under a new GUID takes.
    -- `gave` adds the units free stacks of S0 that still stand lost (a partial merge).
    local named, vanished, gave = {}, 0, 0
    for _, r in ipairs(records) do named[r.guid] = true end
    for _, r in ipairs(out) do named[r.guid] = true end
    for _, stack in ipairs(s0 or {}) do
        if stack.guid and not named[stack.guid] then
            local still = now[stack.guid]
            if still == nil then
                vanished = vanished + stack.count
            elseif still.count < stack.count then
                gave = gave + stack.count - still.count
            end
        end
    end
    gave = gave + vanished
    -- With a window open a stack new to S0 may have come in through it (a bank swap of two
    -- versions of one item): it pays for a missing lock only up to the units of free stacks
    -- of S0 that went with it.
    local cover = ctx.exit and grewKept + math.min(grewNew, vanished) or growth

    -- Rule 4: every stack that took units in a look that lost held units is held. Inside a
    -- held look where only locks unseen since an earlier held look are missing (the bags not
    -- yet delivered, or gone through a window), only a stack that was unseen too and came
    -- back with more units took theirs, or, at a look the bags are delivered at, one new to
    -- S0 where a free stack of S0 went with it, or where free stacks of S0 gave units and the
    -- new stacks hold more than they gave.
    local every = not ctx.hold or shrank or lost
    local fromNew = ctx.returning and (vanished > 0 or (gave > 0 and grewNew > gave))
    -- Units keep their version: a stack took none from a lock where either names its version
    -- only by its link and the two links name different versions.
    local function mayTake(stack)
        for _, r in ipairs(losers) do
            if not (r.loose or stack.loose) or r.link == nil or stack.link == nil
                or L.sameVersion(r.link, stack.link) then
                return true
            end
        end
        return #losers == 0
    end
    -- Inside a loading screen's span, a hold for units of the span's base locks not seen at any
    -- look since, with no lock seen losing units, is held in doubt as the span rule's own are. A
    -- lock whose bag reads no slot now is unread, not seen losing units.
    local span, spanMade = ctx.span, {}
    local doubted = span ~= nil and not span.left
    for _, r in ipairs(losers) do
        local bag = ctx.snap and r.lastBag ~= nil and ctx.snap.bags[r.lastBag] or nil
        if not (bag and bag.slots == 0) and (now[r.guid] ~= nil
            or not (span and span.held and span.held[r.guid])
            or (span and span.seen and span.seen[r.guid])) then
            doubted = false
        end
    end
    if loss > 0 then
        for _, stack in ipairs(grown) do
            local was = before[stack.guid]
            if not claimed[stack.guid] and mayTake(stack)
                and (every or (was and was.kept) or (was == nil and fromNew)) then
                local r = L.newRecord(stack, ctx)
                out[#out + 1], added[#added + 1], claimed[stack.guid] = r, r, true
                if doubted then spanMade[#spanMade + 1] = r end
            end
        end
    end

    -- Across a loading screen's span, units the key's locks held at its last settled look that
    -- no lock holds now are held in the stacks of the key that look did not see or that grew
    -- since, those that grew first, up to the units short: unless a window has opened since,
    -- through which they may have left. Units of the key the bags no longer carry may be the
    -- missing ones, still to come or gone, so only the rest of the shortfall can stand in
    -- those stacks.
    if span ~= nil and not span.left then
        local base, short, absent = {}, 0, 0
        for _, stack in ipairs(span.stacks or {}) do
            if stack.guid then base[stack.guid] = stack end
            absent = absent + stack.count
        end
        for _, stack in ipairs(s1 or {}) do absent = absent - stack.count end
        if absent > 0 then short = short - absent end
        -- A lock of the span's base covers up to its own units at that look; one made since,
        -- what its stack gained since; one that was away covers none.
        local held = span.held or {}
        for _, count in pairs(held) do short = short + count end
        for i, r in ipairs(out) do
            local stack, input = now[r.guid], records[i]
            if held[r.guid] then
                local count = stack and stack.count
                    or (ctx.equipped and ctx.equipped[r.guid] and r.count) or 0
                short = short - math.min(count, held[r.guid])
            elseif stack and not (input and input.away) then
                local was = base[r.guid]
                short = short - math.max(0, stack.count - (was and was.count or 0))
            end
        end
        for pass = 1, 2 do
            for _, stack in ipairs(s1 or {}) do
                local was = stack.guid and base[stack.guid] or nil
                local gain = stack.count - (was and was.count or 0)
                if short > 0 and stack.guid and not claimed[stack.guid] and gain > 0
                    and (was ~= nil) == (pass == 1) then
                    local r = L.newRecord(stack, ctx)
                    out[#out + 1], added[#added + 1], claimed[stack.guid] = r, r, true
                    spanMade[#spanMade + 1] = r
                    short = short - gain
                end
            end
        end
    end
    -- Locked units the bags show moving while the span is in doubt, or a window opened in it (an
    -- away lock's units may come through): every hold of the key made in doubt stands.
    local sure = (loss > 0 and not doubted) or (span ~= nil and span.left)

    -- Rule 5: a missing lock ends once its units are accounted for: by the growth that covers
    -- the loss, or, with no window open, by what the key's locks gained over the units the
    -- missing and shrunk locks held at S0, since a peak a poured stack reached on its way into
    -- another held stack counts those units twice.
    local lostAtS0, gainedByLocks = 0, 0
    for _, r in ipairs(out) do
        local stack, was = now[r.guid], before[r.guid]
        if stack then
            local gain = stack.count - (was and was.count or 0)
            if gain > 0 then gainedByLocks = gainedByLocks + gain end
            if gain < 0 then lostAtS0 = lostAtS0 - gain end
        elseif was and not (ctx.equipped and ctx.equipped[r.guid]) then
            lostAtS0 = lostAtS0 + was.count
        end
    end
    local gone, why = {}, {}
    for _, r in ipairs(missing) do
        local accounted = loss > 0
            and (cover >= loss or (not ctx.exit and gainedByLocks >= lostAtS0))
        if not ctx.hold and (accounted or (growth == 0 and not ctx.exit)) then
            gone[r] = true
            ended[#ended + 1] = r
            why[r] = accounted and "accounted" or "used"
        end
    end

    -- Rule 6: the one stack that grew absorbs the ended locks' homes and age.
    if #grown == 1 and #ended > 0 then
        local heir
        for _, r in ipairs(out) do
            if r.guid == grown[1].guid and not gone[r] then heir = r break end
        end
        if heir then
            local oldest, byHand = heir, false
            for _, r in ipairs(ended) do
                if (r.seq or 0) < (oldest.seq or 0) then oldest = r end
                byHand = byHand or (ctx.rehome ~= nil and ctx.rehome[r.guid] ~= nil)
            end
            -- The game's sort decides a merge's home; only a lock this look made is the hand's.
            local made = false
            for _, r in ipairs(added) do made = made or r == heir end
            byHand = byHand and made and not ctx.sorting
            heir.homeBag, heir.homeSlot, heir.seq = oldest.homeBag, oldest.homeSlot, oldest.seq
            -- Units a hand poured out of a held stack are homed where they landed.
            if byHand then heir.homeBag, heir.homeSlot = heir.lastBag, heir.lastSlot end
        end
    end
    local kept = {}
    for _, r in ipairs(out) do if not gone[r] then kept[#kept + 1] = r end end
    out = L.mergeByGuid(kept, ended)

    -- A hand pickup re-homes the stack only once it has left the slot it was picked up from.
    for _, r in ipairs(out) do
        local from = not r.away and ctx.rehome and ctx.rehome[r.guid] or nil
        if from and not (type(from) == "table" and from.bag == r.lastBag
            and from.slot == r.lastSlot) then
            r.homeBag, r.homeSlot = r.lastBag, r.lastSlot
        end
    end
    local made = {}
    for guid in pairs(ctx.young or {}) do made[guid] = true end
    for _, r in ipairs(added) do made[r.guid] = true end
    L.settleHomes(out, made, ended, nil, ctx.snap)
    -- A lock that went away at this look left with units the bags lost, or it was not sold: a
    -- merge pours its units into another stack. A stack kept unseen that is back gives back
    -- what it holds, up to what it held, since its units did not leave at this look; what the
    -- stacks S0 held gained is all a merge can have poured.
    local sold, spent, stayed = {}, 0, 0
    for _, stack in ipairs(s0) do
        local still = stack.guid and now[stack.guid]
        if not stack.kept then
            spent = spent + stack.count
        elseif still then
            spent = spent + math.min(stack.count, still.count)
        end
        if still and not reclaimed[stack.guid] and still.count > stack.count then
            stayed = stayed + still.count - stack.count
        end
    end
    for _, stack in ipairs(s1 or {}) do spent = spent - stack.count end
    L.markSold(sold, away, before, ctx.equipped, spent, stayed)
    return { records = out, added = added, ended = ended, away = away, byHand = handLoss,
        why = why, spanMade = spanMade, sure = sure, sold = sold }
end

-- Of `away`'s locks, the ones that may have left with units the bags lost, into `sold`. Each
-- went whole: out of the bags (the worn among them), at most `spent` units in all, or poured into
-- a stack S0 held, at most `stayed`. A lock is sold where some such split has it out, whatever
-- order the locks were made in; where none fits, or past L.SOLD_SPLIT_MAX locks, something else
-- moved the key at this look and every one may be.
L.SOLD_SPLIT_MAX = 8
function L.markSold(sold, away, before, equipped, spent, stayed)
    local guids, counts, worn, total = {}, {}, 0, 0
    for _, guid in ipairs(away) do
        local was = before[guid]
        if was and not was.kept then
            total = total + was.count
            if equipped and equipped[guid] then
                worn = worn + was.count
            else
                guids[#guids + 1], counts[#counts + 1] = guid, was.count
            end
        end
    end
    local low, high, n = math.max(0, total - stayed - worn), spent - worn, #guids
    local out, any = {}, false
    if n <= L.SOLD_SPLIT_MAX then
        for mask = 0, 2 ^ n - 1 do
            local sum, bits = 0, mask
            for i = 1, n do
                if bits % 2 == 1 then sum = sum + counts[i] end
                bits = math.floor(bits / 2)
            end
            if sum >= low and sum <= high then
                any, bits = true, mask
                for i = 1, n do
                    if bits % 2 == 1 then out[i] = true end
                    bits = math.floor(bits / 2)
                end
            end
        end
    end
    for i, guid in ipairs(guids) do
        if out[i] or not any then sold[guid] = true end
    end
end

-- ── The settled look ────────────────────────────────────────────────────────

function L.merchantOpen()
    return L.exit.open.merchant == true or L.shown("MerchantFrame")
end

function L.exitOpen()
    for _, open in pairs(L.exit.open) do if open then return true end end
    for _, name in ipairs(L.EXIT_FRAMES) do if L.shown(name) then return true end end
    local manager, kinds = rawget(_G, "C_PlayerInteractionManager"), L.interactionTypes()
    local asks = type(manager) == "table" and manager.IsInteractingWithNpcOfType or nil
    if L.callable(asks) and kinds then
        for name in pairs(L.INTERACTIONS) do
            if kinds[name] ~= nil then
                local ok, on = pcall(asks, kinds[name])
                if ok and BBB.PlainValue(on) == true then return true end
            end
        end
    end
    return false
end

-- A window of the exit table opened or closed; a show of one already open counts once.
function L.openExit(kind, open)
    if open and not L.exit.open[kind] then
        L.exit.count = L.exit.count + 1
        if kind == "merchant" then L.exit.visit = L.exit.visit + 1 end
    elseif not open then
        L.exit.closed = true
    end
    L.exit.open[kind] = open
end

function L.interactionTypes()
    local enum = rawget(_G, "Enum")
    local kinds = type(enum) == "table" and enum.PlayerInteractionType or nil
    return type(kinds) == "table" and kinds or nil
end

-- The exit kind of an interaction manager notice's type, read through the secret predicate.
function L.interaction(kind)
    kind = BBB.PlainValue(kind)
    local kinds = L.interactionTypes()
    if kind == nil or kinds == nil then return nil end
    for name, exit in pairs(L.INTERACTIONS) do
        if kinds[name] == kind then return exit end
    end
    return nil
end

-- Of two locks last seen in one slot, the one there now, else the one that left it last.
function L.later(r, best)
    if best.away ~= r.away then return best.away == true end
    if not r.away then return false end
    local a, b = L.awayAt[r.guid] or 0, L.awayAt[best.guid] or 0
    if a ~= b then return a > b end
    return (r.seq or 0) > (best.seq or 0)
end

function L.worldGrace(snap)
    local world = L.world
    if not world.seen then return false end
    local now = L.now()
    if world.inside then
        -- A loading screen whose end is never heard stops holding past its ceiling, at the
        -- first look that finds the bags delivered; the grace then runs as after an end.
        if world.left and now ~= nil then
            world.since = world.since or now
            if now - world.since > L.WORLD_CEILING and snap ~= nil and #snap.stacks > 0 then
                world.inside, world.at, world.left, world.since = false, now, nil, nil
            end
        end
        return true
    end
    if now == nil then return true end
    -- A world event heard with no clock starts the grace at the first look that has one.
    if world.at == nil then world.at = now end
    return now - world.at <= (tonumber(BBB.ITEM_LOCK_WORLD_GRACE_SECONDS) or 15)
end

-- While the put-back's window is open the sort is still moving stacks: a lock made then
-- takes no home of its own (an ended lock's home it took stays), and is homed by
-- L.homeAll where it stands once the window is over.
function L.unhome(result)
    local vacated = {}
    for _, r in ipairs(result.ended) do
        if r.homeBag ~= nil then vacated[L.slotKey(r.homeBag, r.homeSlot)] = true end
    end
    for _, r in ipairs(result.added) do
        if r.homeBag ~= nil and not vacated[L.slotKey(r.homeBag, r.homeSlot)] then
            r.homeBag, r.homeSlot = nil, nil
        end
    end
end

-- Each carried lock with no home is homed where it stands, as a lock reconciliation made.
function L.homeAll()
    local changed = false
    for _, r in ipairs(L.records()) do
        if r.homeBag == nil and not r.away and r.lastBag ~= nil and r.lastSlot ~= nil then
            r.homeBag, r.homeSlot = r.lastBag, r.lastSlot
            L.young[r.guid] = true
            changed = true
        end
    end
    if changed then L.rev = L.rev + 1 end
    return changed
end

-- A stack whose key reads differently than its lock's (a link that resolved) takes the
-- lock, and its own place in S0, to the key it reads under now; found by GUID, so a lock
-- is never reconciled against a key its stack no longer answers to. Only where the keys
-- match (one a loose key of the same item): a GUID that names another item or another
-- explicit variant now was re-issued, and its lock is missing.
function L.rekey(snap)
    local changed = false
    for _, r in ipairs(L.records()) do
        local stack = snap.byGuid[r.guid]
        if stack and stack.key ~= nil and L.keysMatch(stack.key, stack.loose, r.key, r.loose)
            and (stack.key ~= r.key or (stack.loose == true) ~= (r.loose == true)) then
            r.key, r.loose, changed = stack.key, stack.loose, true
        end
    end
    local moves = {}
    for key, prev in pairs(L.s0) do
        local stay
        for i, was in ipairs(prev.stacks) do
            local stack = was.guid and snap.byGuid[was.guid] or nil
            if stack and stack.key ~= nil and stack.key ~= key
                and L.keysMatch(stack.key, stack.loose, key, was.loose) then
                if stay == nil then
                    stay = {}
                    for j = 1, i - 1 do stay[j] = prev.stacks[j] end
                end
                was.key, was.loose = stack.key, stack.loose
                moves[#moves + 1] = { to = stack.key, was = was, exit = prev.exit,
                    seeded = prev.seeded }
            elseif stay ~= nil then
                stay[#stay + 1] = was
            end
        end
        if stay ~= nil then prev.stacks = stay end
    end
    for _, m in ipairs(moves) do
        local prev = L.s0[m.to]
        local stacks = {}
        for i, was in ipairs(prev and prev.stacks or {}) do stacks[i] = was end
        stacks[#stacks + 1] = m.was
        L.s0[m.to] = { stacks = stacks, exit = prev and prev.exit or m.exit,
            seeded = (prev and prev.seeded) or (prev == nil and m.seeded) or nil }
    end
    if changed then L.rev = L.rev + 1 end
    return changed
end

-- The store's ceiling is the press's cap plus the carried slots. Past it away locks end:
-- those reconciliation made first, oldest first, then the newest.
function L.trim(snap)
    local records = L.records()
    local room = tonumber(BBB.ITEM_LOCK_MAX) or 200
    for _, info in pairs(snap.bags) do room = room + info.slots end
    local over = #records - room
    if over <= 0 then return false end
    local away = {}
    for _, r in ipairs(records) do if r.away then away[#away + 1] = r end end
    table.sort(away, function(a, b)
        local ma, mb = L.made[a.guid] == true, L.made[b.guid] == true
        if ma ~= mb then return ma end
        if ma then return (a.seq or 0) < (b.seq or 0) end
        return (a.seq or 0) > (b.seq or 0)
    end)
    local drop = {}
    for i = 1, math.min(over, #away) do
        drop[i] = away[i]
        L.trace("end", "trim", L.short(away[i].guid), away[i].key, "ceiling")
    end
    L.replace(drop, {})
    return #drop > 0
end

-- A made lock whose home no older lock claims is a lock like any other; an away lock still
-- claims its home, which waits for it. What the session remembers by GUID goes with its lock.
function L.prune()
    local claims, live = {}, {}
    for _, r in ipairs(L.records()) do
        live[r.guid] = r
        if r.homeBag ~= nil and r.homeSlot ~= nil then
            local home = L.slotKey(r.homeBag, r.homeSlot)
            claims[home] = (claims[home] or 0) + 1
        end
    end
    for guid in pairs(L.young) do
        local r = live[guid]
        if r == nil or (not r.away and (r.homeBag == nil or r.homeSlot == nil
            or claims[L.slotKey(r.homeBag, r.homeSlot)] < 2)) then
            L.young[guid] = nil
        end
    end
    for _, set in ipairs({ L.made, L.spot, L.fresh, L.rehome, L.peak, L.awayAt, L.spanMade }) do
        for guid in pairs(set) do
            if live[guid] == nil then set[guid] = nil end
        end
    end
end

-- At a look its key sits out, a carried lock's own stack that holds more units than ever
-- since the key's last settled look raises its peak.
function L.raise(key, snap)
    for _, r in ipairs(L.records()) do
        local stack = r.key == key and not r.away and snap.byGuid[r.guid] or nil
        if stack and stack.key == key and stack.count > (L.peak[r.guid] or r.count or 0) then
            L.peak[r.guid] = stack.count
        end
    end
end

-- The keys a look cannot settle because a stack it walked names no item: every key with a
-- stack in that stack's bag now or at its last look, with a lock last seen there or whose GUID
-- that stack reads, and, where its GUID is no lock's or cannot be read, every key with a carried
-- lock (a split or a move of any of them may stand in it).
function L.unsure(snap)
    local out = {}
    if next(snap.unknown) == nil then return out end
    local byGuid, anon = L.index().byGuid, false
    for _, stack in ipairs(snap.stacks) do
        if stack.key == nil then
            local r = stack.guid and byGuid[stack.guid] or nil
            if r then out[r.key] = true else anon = true end
        elseif snap.unknown[stack.bag] then
            out[stack.key] = true
        end
    end
    for _, r in ipairs(L.records()) do
        if (r.lastBag ~= nil and snap.unknown[r.lastBag]) or (anon and not r.away) then
            out[r.key] = true
        end
    end
    for key, prev in pairs(L.s0) do
        for _, was in ipairs(prev.stacks) do
            if snap.unknown[was.bag] then out[key] = true break end
        end
    end
    return out
end

-- A held look keeps in its key's S0 the stacks the key's last look saw that it cannot see
-- anywhere, so a later held look that sees the bags come back counts what they lost.
function L.keepUnseen(stacks, prev, snap)
    local out
    for _, was in ipairs(prev and prev.stacks or {}) do
        if was.guid and snap.byGuid[was.guid] == nil then
            if out == nil then
                out = {}
                for i, stack in ipairs(stacks) do out[i] = stack end
            end
            if not was.kept then
                local copy = { kept = true }
                for field, value in pairs(was) do copy[field] = value end
                was = copy
            end
            out[#out + 1] = was
        end
    end
    return out or stacks
end

-- Past the held looks, a stack kept unseen that is still unseen is no loss of that look's:
-- its lock stays away, as a lock does that went away inside the grace.
function L.dropKept(stacks, snap)
    local out
    for i, was in ipairs(stacks) do
        local drop = was.kept and snap.byGuid[was.guid] == nil
        if drop and out == nil then
            out = {}
            for j = 1, i - 1 do out[j] = stacks[j] end
        elseif not drop and out ~= nil then
            out[#out + 1] = was
        end
    end
    return out or stacks
end

-- Whether a carried bag reads another slot count than at the last look, or reads none where
-- a lock was last seen: a bag swapped, replaced or attached, read mid-change.
function L.bagsMoved(snap)
    local was, now, moved = L.bagSlots, {}, false
    for _, bag in ipairs(snap.order) do
        local slots = snap.bags[bag].slots
        now[bag] = slots
        if was[bag] ~= nil and was[bag] ~= slots then moved = true end
        if slots == 0 and not moved then
            for _, r in ipairs(L.records()) do
                if not r.away and r.lastBag == bag then moved = true break end
            end
        end
    end
    L.bagSlots = now
    return moved
end

-- Each key with no stack in use and every GUID readable is reconciled against its last
-- settled look, then the put-back looks.
function L.look()
    if L.returning then return end
    L.lookSeq = L.lookSeq + 1
    local st = L.sync()
    local seen = L.seen
    if #st.records == 0 then
        -- Emptied only where they hold something: with no lock a bag event builds nothing.
        if next(L.s0) ~= nil then L.s0 = {} end
        if next(L.peak) ~= nil then L.peak = {} end
        if next(L.exit.lingering) ~= nil then L.exit.lingering = {} end
        if next(L.bagSlots) ~= nil then L.bagSlots = {} end
        seen.looked, L.exit.closed, L.doubt = true, false, false
        return
    end
    local snap = L.snapshot()
    if snap == nil then return end
    local changed = L.rekey(snap)
    local keys, byKey = {}, {}
    for _, r in ipairs(L.records()) do
        keys[r.key] = true
        local list = byKey[r.key]
        if list == nil then list = {}; byKey[r.key] = list end
        list[#list + 1] = r
    end
    for key in pairs(snap.byKey) do keys[key] = true end
    for key in pairs(L.s0) do keys[key] = true end
    -- In key order, so the locks one look makes take their ages the same way every time.
    local order = {}
    for key in pairs(keys) do order[#order + 1] = key end
    table.sort(order)
    local world = L.worldGrace(snap)
    -- A carried bag read mid-change holds the look as a loading screen's grace does.
    local hold = L.bagsMoved(snap) or world
    local homes = L.recording() and L.traceLook(snap, world) or nil
    local exitNow, atMerchant = L.exitOpen() or L.exit.closed or hold, L.merchantOpen()
    -- Inside a held look no buyback is told from a delivery, though a sale is still the visit's.
    local merchant = atMerchant and not hold
    local settled = not (L.callable(L.sortWindowOpen) and L.sortWindowOpen())
    local unsure = L.unsure(snap)
    -- A held look that sees a stack it kept unseen come back is one the bags are delivered at.
    local returning = false
    if hold then
        for _, prev in pairs(L.s0) do
            for _, was in ipairs(prev.stacks) do
                if was.kept and snap.byGuid[was.guid] then returning = true break end
            end
            if returning then break end
        end
    end
    local equipped
    local ended, stale, made = {}, {}, {}
    for _, key in ipairs(order) do
        if snap.busy[key] or snap.blind[key] or unsure[key] then
            stale[key] = true
            L.raise(key, snap)
        else
            local stacks = snap.byKey[key] or {}
            local mine = byKey[key] or {}
            local prev = L.s0[key]
            -- A loading screen's span: the key's last settled look (not a held, nor a press's
            -- seed), carried through the grace to the look that ends it; false where the
            -- player pressed or released a lock of the key since that look.
            local span = prev and prev.span
            if span == nil and world and prev ~= nil and not prev.held and not prev.seeded then
                local at, held = {}, {}
                for _, was in ipairs(prev.stacks) do if was.guid then at[was.guid] = was end end
                for _, r in ipairs(byKey[key] or {}) do
                    if not r.away and at[r.guid] then held[r.guid] = at[r.guid].count end
                end
                span = { stacks = prev.stacks, exit = prev.exit, held = held, seen = {} }
            end
            -- A base lock seen at a look of the span and gone at a later one lost units the bags
            -- showed: no hold for them is held in doubt.
            if span then
                for guid in pairs(span.held) do
                    local stack = snap.byGuid[guid]
                    if stack and stack.key == key then span.seen[guid] = true end
                end
            end
            if #mine > 0 then
                -- What is on the character is read only for a lock that is not in the bags.
                for _, r in ipairs(mine) do
                    if snap.byGuid[r.guid] == nil then
                        equipped = equipped or L.equippedGuids()
                        break
                    end
                end
                local buyback
                if merchant then
                    buyback = {}
                    for guid, visit in pairs(L.awayVisit) do
                        if visit == L.exit.visit then buyback[guid] = true end
                    end
                end
                local before = prev and prev.stacks
                if before ~= nil and not hold then before = L.dropKept(before, snap) end
                local since
                if span then
                    since = { stacks = span.stacks, held = span.held, seen = span.seen,
                        left = span.exit ~= L.exit.count or L.exitOpen() or L.exit.closed }
                end
                local result = L.reconcile(mine, before, stacks, {
                    exit = exitNow or L.exit.lingering[key] or (prev ~= nil and prev.exit ~= L.exit.count),
                    hold = hold, sorting = not settled,
                    late = prev ~= nil and not prev.seeded and not hold, returning = returning,
                    span = since,
                    equipped = equipped, buyback = buyback, rehome = L.rehome,
                    rebind = L.fresh, young = L.young, peak = L.peak, seq = L.nextSeq, snap = snap })
                -- A half the player split off a held stack by hand is the hand's: it is homed
                -- where it lands.
                if not settled and not result.byHand then L.unhome(result) end
                if #result.added > 0 or #result.ended > 0 or not L.same(mine, result.records) then
                    L.replace(mine, result.records)
                    changed = true
                end
                for _, r in ipairs(result.added) do
                    made[#made + 1] = r
                    L.trace("make", 4, L.short(r.guid), r.lastBag, r.lastSlot)
                end
                for _, r in ipairs(result.ended) do
                    ended[#ended + 1] = r
                    local why = result.why and result.why[r]
                    L.trace("end", why and 5 or 6, L.short(r.guid), r.key, why or "merged")
                end
                for _, guid in ipairs(result.away) do
                    L.rehome[guid] = nil
                    L.awayStamp = L.awayStamp + 1
                    L.awayAt[guid] = L.awayStamp
                    if atMerchant and result.sold[guid] and not (equipped and equipped[guid]) then
                        L.awayVisit[guid] = L.exit.visit
                    end
                    L.trace("away", L.short(guid), L.exitKind(guid, equipped, hold))
                end
                -- A lock this look finds carries no sale from a look that missed its stack.
                for _, r in ipairs(result.records) do
                    if not r.away then L.awayVisit[r.guid] = nil end
                end
                if homes ~= nil then
                    local wasAway = {}
                    for _, r in ipairs(mine) do wasAway[r.guid] = r.away end
                    for _, r in ipairs(result.records) do
                        if wasAway[r.guid] and not r.away then
                            L.trace("back", L.short(r.guid), r.lastBag, r.lastSlot)
                        end
                    end
                end
                -- A saved lock not found at its key's first look, or at a held look, may still
                -- re-bind once the bags are delivered.
                local stillAway = {}
                for _, r in ipairs(result.records) do
                    if r.away then stillAway[r.guid] = true end
                end
                for _, r in ipairs(mine) do
                    L.peak[r.guid] = nil
                    if not (stillAway[r.guid] and (prev == nil or hold)) then L.fresh[r.guid] = nil end
                end
                for _, r in ipairs(result.records) do L.peak[r.guid] = nil end
                for _, stack in ipairs(stacks) do
                    if stack.guid then L.rehome[stack.guid] = nil end
                end
                -- Once the screen is over and every lock of the span's base is back with all its
                -- units, the ordinary rules follow the key for the rest of the grace, and what
                -- the span held while in doubt is free again. Past the span its holds stand.
                for _, r in ipairs(result.spanMade or {}) do L.spanMade[r.guid] = true end
                if result.sure then
                    for _, r in ipairs(result.records) do L.spanMade[r.guid] = nil end
                end
                if span and not L.world.inside then
                    local whole = true
                    for guid, count in pairs(span.held) do
                        local stack = snap.byGuid[guid]
                        if not (stack and stack.key == key and stack.count >= count) then
                            whole = false
                        end
                    end
                    if whole then
                        span = false
                        local undo = {}
                        for _, r in ipairs(result.records) do
                            if L.spanMade[r.guid] then undo[#undo + 1] = r end
                        end
                        if #undo > 0 then
                            L.drop(undo)
                            changed = true
                        end
                    end
                end
                if not (world and span) then
                    for _, r in ipairs(result.records) do L.spanMade[r.guid] = nil end
                end
            end
            -- An item no lock names and none of whose stacks is carried is forgotten.
            if #mine == 0 and snap.byKey[key] == nil then
                L.s0[key] = nil
            else
                L.s0[key] = { stacks = hold and L.keepUnseen(stacks, prev, snap) or stacks,
                    exit = L.exit.count, held = hold or nil, span = (world or nil) and span }
            end
            L.exit.lingering[key] = nil
        end
    end
    -- A close counts for each key in use at this look until that key's own look.
    if L.exit.closed then
        for key in pairs(stale) do L.exit.lingering[key] = true end
    end
    L.exit.closed = false
    -- After every key's re-bind, so a lock whose own stack stands where it was gives nothing up.
    if L.yieldAll(snap) then changed = true end
    for _, r in ipairs(made) do L.made[r.guid], L.young[r.guid] = true, true end
    if settled and L.homeAll() then changed = true end
    if L.settleHomes(L.records(), L.young, ended, stale, snap) then changed = true end
    if not hold and L.trim(snap) then changed = true end
    if homes ~= nil then
        for guid, now in pairs(L.homes()) do
            if homes[guid] ~= nil and homes[guid] ~= now then
                local r = L.index().byGuid[guid]
                L.trace("home", L.short(guid), r and r.homeBag, r and r.homeSlot, "look")
            end
        end
    end
    L.prune()
    seen.looked = true
    L.bagMap(nil, snap)
    L.doubt = next(stale) ~= nil
    for _, stack in ipairs(snap.stacks) do
        if L.doubt then break end
        L.doubt = stack.inUse == true
    end
    if changed then L.notify() end
    if L.callable(L.onLook) then
        local ok, err = pcall(L.onLook, snap)
        if not ok then L.fail("put_back", err) end
    end
end

-- For the trace: the grace's state where it changed, and the look's counts where it found
-- fewer stacks or locks than the look before it or is the first after a world event.
-- Answers each lock's home before the look.
function L.traceLook(snap, world)
    local w = L.world
    local state = w.inside and "inside" or (world and "grace" or "over")
    local now, since = L.now(), w.since or w.at
    if state ~= L.graceState then
        L.graceState = state
        L.trace("grace", state, now and since and math.floor(now - since) or nil)
    end
    local slots, found, stored = 0, 0, 0
    for _, info in pairs(snap.bags) do slots = slots + info.slots end
    for _, r in ipairs(L.records()) do
        stored = stored + 1
        if snap.byGuid[r.guid] then found = found + 1 end
    end
    local last = L.lastCounts
    if last == nil or L.worldSeen or #snap.stacks < last[1] or found < last[2] then
        L.trace("look0", slots, #snap.stacks, found, stored)
    end
    L.lastCounts, L.worldSeen = { #snap.stacks, found }, nil
    return L.homes()
end

-- For the trace: each lock's home, and the way a lock went away.
function L.homes()
    local out = {}
    for _, r in ipairs(L.records()) do out[r.guid] = L.slotKey(r.homeBag, r.homeSlot) end
    return out
end

function L.exitKind(guid, equipped, hold)
    if equipped and equipped[guid] then return "worn" end
    if L.world.inside or hold then return "held" end
    for kind, open in pairs(L.exit.open) do if open then return kind end end
    return L.exit.closed and "closed" or "none"
end

-- The one scheduler of a full look: one on the next frame, however many ask in this one, and
-- none where a look ran after the last ask; nothing while no lock is stored. The put-back's
-- own asks for a full look come here too.
function L.lookSoon()
    if #L.records() == 0 then return end
    L.lookAsked = L.lookSeq
    if L.lookPending then return end
    L.lookPending = L.callable(BBB.ClientAfter) and BBB.ClientAfter(0, L.lookLater) and true or false
end

function L.lookLater()
    L.lookPending = false
    if L.lookSeq > L.lookAsked then return end
    local ok, err = pcall(L.look)
    if not ok then L.fail("look_later", err) end
end

-- ── What a slot answers ─────────────────────────────────────────────────────

L.scratch = {}

-- Whether the lock's stack stands in (bag, slot) with no fewer units than at its last
-- settled look, or than its peak since; nil where no stack reads its GUID there, false
-- where the one that does reads another item.
function L.wholeAt(r, api, bag, slot)
    if bag == nil or slot == nil or L.guidAt(bag, slot) ~= r.guid then return nil end
    local record = Containers.readSlot(api, bag, slot, L.scratch, true)
    if record == nil then return false end
    local key, loose = L.keyOf(record)
    if not L.keysMatch(r.key, r.loose, key, loose) then return false end
    local need = L.peak[r.guid] or r.count
    return need == nil or record.count >= need
end

-- The locks a walk of the bags did not find, for as long as the client's clock and the
-- events this file hears stand still. A stale entry only holds a stack it need not.
function L.missed()
    local now, memo = L.now(), L.memo
    if memo == nil or now == nil or memo.at ~= now or memo.serial ~= L.serial then
        memo = { at = now, serial = L.serial, set = {} }
        L.memo = now ~= nil and memo or nil
    end
    return memo.set
end

function L.note(r, bag, slot)
    if r.lastBag == bag and r.lastSlot == slot then return end
    local hint = L.spot[r.guid]
    if hint == nil or hint[1] ~= bag or hint[2] ~= slot then L.spot[r.guid] = { bag, slot } end
end

-- Whether a lock carried at the last settled look still holds every unit it held then:
-- read where it was last seen, else found by one walk of the bags. An unreadable GUID on
-- the way answers no.
function L.intact(r, api)
    local answer = L.wholeAt(r, api, r.lastBag, r.lastSlot)
    local hint = L.spot[r.guid]
    if answer == nil and hint then answer = L.wholeAt(r, api, hint[1], hint[2]) end
    if answer ~= nil then return answer end
    local missed = L.missed()
    if missed[r.guid] then return false end
    for _, bag in ipairs(Containers.carriedBags()) do
        for slot = 1, Containers.slotCountOf(api, bag, L.SLOT_CEILING, true) do
            if L.guidAt(bag, slot) == r.guid then
                L.note(r, bag, slot)
                return L.wholeAt(r, api, bag, slot) == true
            end
        end
    end
    missed[r.guid] = true
    return false
end

-- D3: a stack is held by its own GUID, where the lock's key matches the stack's; one whose
-- GUID cannot be read is held while a lock carried at the last settled look names its key;
-- and a lock found at that look that is missing now, or stands with fewer units, holds every
-- carried stack of its key until the key's next settled look.
function L.guards(stack, api)
    local index = L.index()
    local own = stack.guid and index.byGuid[stack.guid] or nil
    if own and (stack.key == nil or L.keysMatch(own.key, own.loose, stack.key, stack.loose)) then
        L.note(own, stack.bag, stack.slot)
        return true
    end
    -- A stack that names no item could be any carried lock's units.
    if stack.key == nil then
        for _, r in ipairs(index.records) do
            if not r.away and (stack.guid == nil or not L.intact(r, api)) then return true end
        end
        return false
    end
    for _, r in ipairs(index.byBase[L.baseOf(stack.key) or stack.key or false] or {}) do
        if not r.away and L.keysNear(r.key, r.loose, stack.key, stack.loose) then
            if stack.guid == nil or not L.intact(r, api) then return true end
        end
    end
    return false
end

-- Whether any lock's stack was carried when last seen.
function L.carried()
    for _, r in ipairs(L.records()) do if not r.away then return true end end
    return false
end

-- Whether the client says an item stands in (bag, slot): a slot read that failed while one
-- does is not an empty slot.
function L.occupied(bag, slot)
    local location, item = L.location(), rawget(_G, "C_Item")
    if location == nil or type(item) ~= "table" or not L.callable(item.DoesItemExist)
        or not pcall(location.SetBagAndSlot, location, bag, slot) then
        return false
    end
    local ok, exists = pcall(item.DoesItemExist, location)
    return ok and BBB.PlainValue(exists) == true
end

function L.held(bag, slot)
    if #L.records() == 0 or not L.whole(bag) or not L.whole(slot) then return false end
    if not L.isCarried(bag) then return false end
    local api = Containers.readApi()
    if api == nil then return L.carried() end
    local stack = L.stackOf(api, bag, slot)
    if stack == nil or stack.unknown then
        if stack == nil and not L.occupied(bag, slot) then return false end
        local guid = L.guidAt(bag, slot)
        return (guid ~= nil and L.index().byGuid[guid] ~= nil) or L.carried()
    end
    return L.guards(stack, api)
end

function L.heldKey(itemKey)
    if tonumber(itemKey) then itemKey = "i:" .. tonumber(itemKey) end
    if type(itemKey) ~= "string" then return false end
    local list = L.index().byBase[L.baseOf(itemKey) or itemKey] or {}
    local named = false
    for _, r in ipairs(list) do
        if L.keysNear(r.key, r.loose, itemKey, false) then named = true break end
    end
    if not named then return false end
    local api = Containers.readApi()
    if api == nil then return true end
    -- A slot that names no item may be this one's.
    local function answers(bag, slot)
        local stack = L.stackOf(api, bag, slot)
        if stack == nil then return false end
        if stack.unknown or stack.key == nil then return true end
        return L.keysNear(stack.key, stack.loose, itemKey, false) and L.guards(stack, api)
    end
    -- A lock of the item standing where it was last seen answers without a walk.
    local moved = false
    for _, r in ipairs(list) do
        local hint = L.spot[r.guid]
        local atLast = r.lastBag ~= nil and L.guidAt(r.lastBag, r.lastSlot) == r.guid
        if atLast and answers(r.lastBag, r.lastSlot) then return true end
        local atHint = hint ~= nil and L.guidAt(hint[1], hint[2]) == r.guid
        if atHint and answers(hint[1], hint[2]) then return true end
        moved = moved or not (r.away or atLast or atHint)
    end
    -- A carried lock that left its slot since may stand anywhere: every slot is read. Else
    -- only the item's own slots, from the map of the bags.
    if moved then
        for _, bag in ipairs(Containers.carriedBags()) do
            for slot = 1, Containers.slotCountOf(api, bag, L.SLOT_CEILING, true) do
                if answers(bag, slot) then return true end
            end
        end
        return false
    end
    local map = L.bagMap(api)
    for _, at in ipairs(map.byBase[L.baseOf(itemKey) or itemKey] or {}) do
        if answers(at[1], at[2]) then return true end
    end
    for _, at in ipairs(map.blind) do
        if answers(at[1], at[2]) then return true end
    end
    return false
end

-- Each carried bag's free slots, the map's check that no stack came or went unheard.
function L.freeSlots()
    local ns = rawget(_G, "C_Container")
    local fn = type(ns) == "table" and ns.GetContainerNumFreeSlots or nil
    local out = {}
    if not L.callable(fn) then return out end
    for _, bag in ipairs(Containers.carriedBags()) do
        local ok, free = pcall(fn, bag)
        free = ok and BBB.PlainValue(free) or nil
        out[bag] = L.whole(free) and free or false
    end
    return out
end

-- Where each carried stack stands by its item's base id, and the slots that name no item
-- (`blind`): built at a look, or by one walk of the bags, and kept while the client's clock,
-- the events this file hears and every bag's free slots stand still.
function L.bagMap(api, snap)
    local now, map, free = L.now(), L.map, L.freeSlots()
    if snap == nil and map ~= nil and now ~= nil and map.at == now and map.serial == L.serial then
        local same = true
        for bag, n in pairs(free) do same = same and map.free[bag] == n end
        if same then return map end
    end
    map = { at = now, serial = L.serial, byBase = {}, blind = {}, free = free }
    local function add(bag, slot, key)
        if key == nil then
            map.blind[#map.blind + 1] = { bag, slot }
            return
        end
        local base = L.baseOf(key) or key
        local list = map.byBase[base]
        if list == nil then list = {}; map.byBase[base] = list end
        list[#list + 1] = { bag, slot }
    end
    if snap ~= nil then
        for _, stack in ipairs(snap.stacks) do add(stack.bag, stack.slot, stack.key) end
    else
        for _, bag in ipairs(Containers.carriedBags()) do
            for slot = 1, Containers.slotCountOf(api, bag, L.SLOT_CEILING, true) do
                local record, unreadable = Containers.readSlot(api, bag, slot, L.scratch, true)
                if record ~= nil or unreadable then add(bag, slot, record and L.keyOf(record) or nil) end
            end
        end
    end
    L.map = now ~= nil and map or nil
    return map
end

function L.entry(r)
    return { guid = r.guid, key = r.key, link = r.link, away = r.away == true,
        count = r.count, home = { bag = r.homeBag, slot = r.homeSlot } }
end

-- Whether the stack in (bag, slot) is a lock's own: its GUID a stored lock's, of its item.
function L.own(bag, slot)
    if #L.records() == 0 or not L.whole(bag) or not L.whole(slot) or not L.isCarried(bag) then
        return false
    end
    local guid = L.guidAt(bag, slot)
    local r = guid and L.index().byGuid[guid] or nil
    if r == nil then return false end
    local api = Containers.readApi()
    local record = api and Containers.readSlot(api, bag, slot, L.scratch, true) or nil
    if record == nil then return true end
    local key, loose = L.keyOf(record)
    return key == nil or L.keysMatch(r.key, r.loose, key, loose)
end

-- ── The press ───────────────────────────────────────────────────────────────

function L.toggle(bag, slot)
    if not L.enabled() then return nil, "off" end
    local st = L.sync()
    if st.readOnly then
        L.say(BBB.FormatLabel("ITEM_LOCK_CHAT_READ_ONLY",
            "Locked items were saved by a newer version. Update to change them."))
        return nil, "readonly"
    end
    if not L.whole(bag) or not L.whole(slot) or not L.isCarried(bag) then
        return nil, "not_carried"
    end
    -- The session's first look comes before a press seeds anything, so a saved lock whose
    -- GUID the client re-issued is bound to its stack before this press reads it.
    if not L.seen.looked then L.look() end
    st = L.sync()
    local api = Containers.readApi()
    local stack = api and L.stackOf(api, bag, slot) or nil
    if stack == nil or stack.guid == nil or stack.key == nil then return nil, "empty" end
    local foreign = {}
    for _, r in ipairs(st.records) do
        if r.guid == stack.guid and not L.keysMatch(r.key, r.loose, stack.key, stack.loose) then
            foreign[#foreign + 1] = r
        end
    end
    for _, r in ipairs(foreign) do L.yield(r) end
    local own = L.index().byGuid[stack.guid]
    if own then
        L.drop({ own })
        return "released"
    end
    if #foreign > 0 then L.notify() end
    local cap = tonumber(BBB.ITEM_LOCK_MAX) or 200
    if #st.records >= cap then
        L.say(BBB.FormatLabel("ITEM_LOCK_CHAT_CAP", "%d items locked. Unlock one first.", cap))
        return nil, "cap"
    end
    if L.writable() == nil then return nil, "readonly" end
    -- The first lock after none starts from the bags as they are now, as a look with no lock
    -- would have left the session (one skipped while switched off left the last lock's view).
    if #st.records == 0 then
        L.s0, L.peak, L.exit.lingering, L.bagSlots = {}, {}, {}, {}
        L.exit.closed, L.doubt = false, false
    end
    -- The key's S0 always holds the pressed stack as it reads now, so units it pours into
    -- a twin before the key next settles are a loss rule 4 follows, whatever the key's
    -- last look saw of it. Where the key is in use or blind, every other stack of it reads
    -- as new: it is held if it took units.
    local prev = L.s0[stack.key]
    if prev == nil then
        local snap = L.snapshot()
        local settled = snap and not snap.busy[stack.key] and not snap.blind[stack.key]
        prev = { stacks = settled and snap.byKey[stack.key] or {}, exit = L.exit.count,
            seeded = true }
        L.s0[stack.key] = prev
    end
    local stacks, known = {}, false
    for i, was in ipairs(prev.stacks) do
        if was.guid == stack.guid then stacks[i], known = stack, true else stacks[i] = was end
    end
    if not known then stacks[#stacks + 1] = stack end
    prev.stacks = stacks
    -- The player's own press inside a loading screen's span leaves its key to the ordinary
    -- rules until it next settles.
    if prev.span ~= nil or L.worldGrace() then prev.span = false end
    L.peak[stack.guid] = nil
    -- The slot pressed is the new lock's home: another lock claiming it takes the slot it
    -- stands in, or, not in the bags, a home where it is next found.
    for _, r in ipairs(L.sync().records) do
        if r.homeBag == stack.bag and r.homeSlot == stack.slot then
            local there = not r.away and not (r.lastBag == stack.bag and r.lastSlot == stack.slot)
            r.homeBag = there and r.lastBag or nil
            r.homeSlot = there and r.lastSlot or nil
            -- As a lock reconciliation made: it never keeps a home an older lock claims.
            if there then L.young[r.guid] = true end
            L.trace("home", L.short(r.guid), r.homeBag, r.homeSlot, "press")
        end
    end
    L.replace({}, { L.newRecord(stack, { seq = L.nextSeq }) })
    L.notify()
    return "held"
end

-- ── The public half ─────────────────────────────────────────────────────────

--- Whether the carried stack in (bag, slot) is held: never while the lock is switched off.
--- A read that raised answers held.
function IL.held(bag, slot)
    if not L.enabled() then return false end
    local ok, held = pcall(L.held, bag, slot)
    if not ok then L.fail("held", held) end
    return not ok or held == true
end

--- Whether the carried stack in (bag, slot) is held, as another addon is answered
--- (Containers.playerHeldAsked): `held`'s answer once the lock itself has read this
--- session's store, false before that, and nothing written on the way, a read that raises
--- included.
function IL.heldAsked(bag, slot)
    if not L.storeRead() or not L.enabled() then return false end
    local ok, held = pcall(L.held, bag, slot)
    return not ok or held == true
end

-- Whether (bag, slot) holds no item, or an item whose id no lock's key names, read with no
-- table built: the client's id for the slot, else whether an item stands there. False where
-- either reading is not plain, so L.held decides; where the id and the slot's own read agree,
-- L.held answers false for every slot this answers true for.
function L.namesNoLock(bag, slot)
    local ns = rawget(_G, "C_Container")
    if type(ns) ~= "table" or not L.callable(ns.GetContainerItemID)
        or not L.callable(ns.GetContainerNumSlots) or not L.callable(ns.GetContainerItemInfo) then
        return false
    end
    local raw = ns.GetContainerItemID(bag, slot)
    if type(raw) == "nil" then
        local location, item = L.location(), rawget(_G, "C_Item")
        if location == nil or type(item) ~= "table" or not L.callable(item.DoesItemExist)
            or not pcall(location.SetBagAndSlot, location, bag, slot) then
            return false
        end
        local ok, exists = pcall(item.DoesItemExist, location)
        return ok and BBB.PlainValue(exists) == false
    end
    local id = BBB.PlainValue(raw)
    if not L.whole(id) or id < 1 then return false end
    return L.index().byBase[id] == nil
end

--- Whether heldAsked answers false for (bag, slot), found with no table built: the lock not
--- read yet this session or switched off, no lock stored, or a slot L.namesNoLock clears.
--- False where it cannot tell, and heldAsked decides.
function IL.surelyFree(bag, slot)
    if not L.storeRead() or not L.enabled() or #L.records() == 0 then return true end
    local ok, free = pcall(L.namesNoLock, bag, slot)
    return ok and free == true
end

--- Whether the carried stack in (bag, slot) is a lock's own stack (its GUID is a stored
--- lock's), where `held` also answers for a twin held while a lock's units are in doubt:
--- the padlock is drawn from this, the guards from `held`. Never while the lock is switched
--- off. A read that raised answers no: this only draws, and `held` answers held for it.
function IL.own(bag, slot)
    if not L.enabled() then return false end
    local ok, own = pcall(L.own, bag, slot)
    if not ok then L.fail("own", own) end
    return ok and own == true
end

--- Whether any carried stack of `itemKey` ("i:<id>[:<variant>]", or a bare id) is held.
function IL.heldKey(itemKey)
    if not L.enabled() then return false end
    local ok, held = pcall(L.heldKey, itemKey)
    if not ok then L.fail("held_key", held) end
    return not ok or held == true
end

--- Lock or unlock the carried stack in (bag, slot): "held" or "released", else nil and
--- why ("off", "cap", "readonly", "empty", "not_carried"). Says the cap and the read-only
--- store in chat itself.
function IL.toggle(bag, slot)
    local ok, done, why = pcall(L.toggle, bag, slot)
    if not ok then
        L.fail("toggle", done)
        done, why = nil, "empty"
    end
    L.trace("toggle", done or "none", why, bag, slot)
    return done, why
end

--- Unlock the lock on `guid`; whether one was there.
function IL.release(guid)
    local st = L.sync()
    if st.readOnly or type(guid) ~= "string" then return false end
    local r = L.index().byGuid[guid]
    if r == nil then return false end
    L.drop({ r })
    return true
end

--- Unlock every lock not in the bags; how many.
function IL.releaseAway()
    local st = L.sync()
    if st.readOnly then return 0 end
    local mine = {}
    for _, r in ipairs(st.records) do if r.away then mine[#mine + 1] = r end end
    if #mine == 0 then return 0 end
    L.drop(mine)
    return #mine
end

--- Unlock every lock; how many. One change notice.
function IL.releaseAll()
    local st = L.sync()
    if st.readOnly then return 0 end
    local all = {}
    for _, r in ipairs(st.records) do all[#all + 1] = r end
    if #all == 0 then return 0 end
    L.drop(all)
    return #all
end

--- How many locks the store holds, as IL.entries() counts them, with no list built.
function IL.count() return #L.records() end

--- Every lock, oldest first: { guid, key, link, away, count, home = { bag, slot } }, `count`
--- the units its stack held when last seen.
function IL.entries()
    local list = {}
    for _, r in ipairs(L.records()) do list[#list + 1] = r end
    table.sort(list, L.bySeq)
    local out = {}
    for i, r in ipairs(list) do out[i] = L.entry(r) end
    return out
end

--- The lock last seen in (bag, slot), carried or not, for a lane that hears of a sale
--- after the slot emptied; nil for none, and while the lock is switched off.
function IL.lastHeldAt(bag, slot)
    if not L.enabled() then return nil end
    local best
    for _, r in ipairs(L.records()) do
        if r.lastBag == bag and r.lastSlot == slot and (best == nil or L.later(r, best)) then
            best = r
        end
    end
    return best and L.entry(best) or nil
end

--- Whether the lock is switched on. Off, nothing is held and no press locks; the locks stand.
function IL.enabled() return L.enabled() end

--- Whether the store was written by a newer version: it guards, and nothing changes it.
function IL.readOnly() return L.sync().readOnly == true end

--- Call `fn()` after any change to the locks, where they stand or their homes.
function IL.onChange(fn)
    if L.callable(fn) then L.listeners[#L.listeners + 1] = fn end
end

--- Whether the put-back is issuing its own pickups right now.
function IL.returning() return L.returning == true end

--- The held stack in (bag, slot) was sprung back off the cursor where it was picked up: that
--- pickup moved nothing, so it re-homes nothing. Nothing while the lock is off or where the
--- slot's GUID cannot be read.
function IL.sprungBack(bag, slot)
    pcall(function()
        if not L.enabled() or not L.callable(L.onSprungBack) then return end
        local guid = L.guidAt(bag, slot)
        if guid ~= nil then L.onSprungBack(guid) end
    end)
end

BBB.ItemLock = IL

if type(BBB._seams) == "table" then
    BBB._seams.ItemLockState = function()
        local st = L.sync()
        local records = {}
        for i, r in ipairs(st.records) do records[i] = L.copy(r) end
        return { records = records, readOnly = st.readOnly, unreadable = st.unreadable,
            reconcile = L.reconcile, settleHomes = L.settleHomes, keysMatch = L.keysMatch }
    end
end

-- ── Events ──────────────────────────────────────────────────────────────────

-- BAG_UPDATE only marks the bags changed for what this file remembers within a frame;
-- ITEM_UNLOCKED frees a slot with no bag event (the sort's last unlocks, the auction Sell
-- slot letting its stack go), and is kept registered.
L.EVENTS = { "BAG_UPDATE", "ITEM_UNLOCKED", "BAG_UPDATE_DELAYED", "PLAYER_ENTERING_WORLD",
    "PLAYER_EQUIPMENT_CHANGED",
    "PLAYER_REGEN_ENABLED", "PLAYER_ALIVE", "PLAYER_UNGHOST", "CURSOR_CHANGED",
    "CURRENT_SPELL_CAST_CHANGED", "LOOT_OPENED", "LOOT_CLOSED", "PLAYER_LOGOUT",
    "ADDON_ACTION_BLOCKED", "ADDON_ACTION_FORBIDDEN" }

function L.onEvent(event, ...)
    L.serial = L.serial + 1
    if L.returning and event ~= "ADDON_ACTION_BLOCKED" and event ~= "ADDON_ACTION_FORBIDDEN" then
        return
    end
    local exit = L.EXIT_EVENTS[event]
    if exit then L.openExit(exit[1], exit[2]) end
    if L.INTERACTION_EVENTS[event] ~= nil then
        local kind = L.interaction(...)
        if kind then L.openExit(kind, L.INTERACTION_EVENTS[event]) end
    end
    -- A window cannot stay open across a loading screen; the live reads still answer.
    if event == "PLAYER_LEAVING_WORLD" or event == "PLAYER_ENTERING_WORLD" then L.exit.open = {} end
    local leaving = L.WORLD_EVENTS[event]
    if leaving ~= nil then
        L.world.seen, L.world.inside, L.world.at = true, leaving, L.now() or L.world.at
        L.world.left, L.world.since = leaving or nil, leaving and L.now() or nil
        L.worldSeen = true
    elseif not L.world.inside and L.world.at == nil then
        -- A world event heard with no clock: its grace starts at the next event that has one.
        L.world.at = L.now()
    end
    -- Switched off with no lock stored there is nothing to look at. What is open and where the
    -- world is (the few fields above) are still followed, so a lock made the moment the switch
    -- goes on, in the middle of a visit, is judged against the windows that visit opened.
    if #L.records() == 0 and not L.enabled() then return end
    if event == "PLAYER_ENTERING_WORLD" or event == "BAG_UPDATE_DELAYED" then
        local st = L.sync()
        if st.unreadable and not st.said and L.enabled() then
            st.said = true
            L.say(BBB.FormatLabel("ITEM_LOCK_CHAT_UNREADABLE",
                "Locked items could not be read. Lock them again."))
        end
    end
    -- A /reload changes no bag: the session's first look is taken as the world comes back.
    if event == "BAG_UPDATE_DELAYED" or event == "PLAYER_ENTERING_WORLD" then L.look() end
    if event == "ITEM_UNLOCKED" then
        -- An equipment slot's comes as (inventory slot, nil).
        local bag, slot = ...
        bag, slot = BBB.PlainValue(bag), BBB.PlainValue(slot)
        if not (L.whole(bag) and L.whole(slot) and L.isCarried(bag)) then return end
        if L.doubt then L.lookSoon() end
    end
    if L.callable(L.sortEvent) then L.sortEvent(event, ...) end
end

do
    local create = rawget(_G, "CreateFrame")
    if L.callable(create) then
        local ok, frame = pcall(create, "Frame")
        if ok and type(frame) == "table" and L.callable(frame.SetScript)
            and L.callable(frame.RegisterEvent) then
            L.frame = frame
            pcall(frame.SetScript, frame, "OnEvent", function(_, event, ...)
                local done, err = pcall(L.onEvent, event, ...)
                if not done then L.fail("event", err) end
            end)
            -- Only an event the client does not deny (C_EventUtils.IsEventValid where it
            -- exists); the registration's own pcall is the check elsewhere.
            local function register(event)
                local utils = rawget(_G, "C_EventUtils")
                local valid = type(utils) == "table" and utils.IsEventValid or nil
                if L.callable(valid) then
                    local okValid, known = pcall(valid, event)
                    if okValid and BBB.PlainValue(known) == false then return end
                end
                pcall(frame.RegisterEvent, frame, event)
            end
            for _, event in ipairs(L.EVENTS) do register(event) end
            for event in pairs(L.EXIT_EVENTS) do register(event) end
            for event in pairs(L.WORLD_EVENTS) do register(event) end
            for event in pairs(L.INTERACTION_EVENTS) do register(event) end
        end
    end
end

-- A container pickup can move a stack before any bag event: the key question's map goes.
do
    local ns, hook = rawget(_G, "C_Container"), rawget(_G, "hooksecurefunc")
    if type(ns) == "table" and L.callable(hook) then
        for _, name in ipairs({ "PickupContainerItem", "SplitContainerItem" }) do
            if L.callable(ns[name]) then pcall(hook, ns, name, function() L.map = nil end) end
        end
    end
end

-- The switch turned: the put-back's window ends where it may not run, and every surface
-- that draws a lock hears it.
if L.callable(BBB.OnPreferenceChanged) then
    pcall(BBB.OnPreferenceChanged, BBB, function(id)
        -- A notice naming no setting may have changed any of them.
        if id ~= nil and id ~= "bags.lockEnabled" and id ~= "bags.lockReturn" then return end
        if L.callable(L.onSwitch) then pcall(L.onSwitch) end
        if id == nil or id == "bags.lockEnabled" then L.notify() end
    end)
end

BBB._itemLockShared = L
