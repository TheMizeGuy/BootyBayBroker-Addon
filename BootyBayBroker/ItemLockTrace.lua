-- ItemLockTrace.lua — what the item lock met in the client, Retail and WoW Forever
-- (`_Mainline.toc` alone lists it). The lock files' decisions (T.note), a sort's events
-- frame by frame, the pickups of a held stack, the loading screens and, at logout, where each
-- lock stood are written to the character's own saved file, so the lock's first sessions in a
-- real client answer what no double can. Kept on the computer: no upload, export, peer
-- message or strip reads it, and it draws nothing. tests/tools/lock_trace/read.lua reads it.
--
-- A row is one string: "<session>:<frame> <ms> <kind> <field>...", the frame counted only
-- while a capture or a put-back window needs frames told apart ("-" otherwise), the ms from
-- the session's first row. A field is "-" for nil, "y"/"n", a number, a string cut to
-- TRACE_FIELD_BYTES with no link and a GUID only as its last eight characters, or "?" for
-- a secret or a read that raised.

local ADDON_NAME, BBB = ...

local Containers = BBB.Containers

-- Bounds: file-locals, so nothing off-disk can widen them.
local TRACE_VERSION = 1
local TRACE_RING_ROWS = 300
local TRACE_SORT_AREA_ROWS = 600
local TRACE_CAPTURE_MAX_ROWS = 119
local TRACE_FAIL_ROWS = 20
local TRACE_RECT_ROWS = 24
local TRACE_SNAP_ROWS = 60
local TRACE_ROW_BYTES = 160
local TRACE_FIELD_BYTES = 48
local TRACE_FAIL_BYTES = 120
local TRACE_HEAD_BYTES = 200
local TRACE_BUFFER_ROWS = 60
local TRACE_SORT_CAPTURES = 5
local TRACE_CAPTURE_SECONDS = 20
local TRACE_WORLD_SECONDS = 60
local TRACE_MISS_ROWS = 10
local TRACE_PICKUP_ROWS = 12
local TRACE_TARGET_ROWS = 20
local TRACE_UIERR_ROWS = 20
local TRACE_UNLOCK_ROWS = 20
local TRACE_BUYBACK_ROWS = 6
local TRACE_BUYBACK_SECONDS = 5
local TRACE_PENDING_SLOTS = 4
local TRACE_KEY_KEYS = 4
local TRACE_KEY_STACKS = 16
local TRACE_KEY_ROW_CELLS = 4
local TRACE_SLOT_CEILING = 200

local T = {}
local P = {
    frame = 0, counting = false, frameUntil = nil, t0 = nil, session = nil, opened = nil,
    checked = nil, buffer = {}, bufferDropped = 0, pendingFails = {}, pendingRects = {},
    unknown = 0, rev = 0, lockRev = -1, lockSet = {}, lockCount = 0, cap = nil,
    window = false, carrying = nil, cur3 = nil, sample = nil, pending = {}, pickups = 0,
    targets = 0, targeting = false, loot = false, worldAt = nil, world = nil, inWorld = false,
    headDone = false, clickAt = nil, lastFound = nil, internal = 0, uierrs = 0, unlocks = 0,
    buybacks = 0, pickAt = nil, buy = nil,
}
-- A client error message is kept only this many seconds after a recorded pickup, by its type.
P.NEAR_PICKUP = 0.25

-- The kinds the lock files write through T.note.
P.NOTE_KINDS = {}
for kind in ("arm pair pair2 busy skip close stand resume end make away back home grace toggle"
    .. " look0 mode pick cover spring place junk delete target"):gmatch("%S+") do
    P.NOTE_KINDS[kind] = true
end

-- ── Reading without trusting ────────────────────────────────────────────────

function P.whole(value)
    if type(value) == "number" and value == value and value >= 0 and value < 2 ^ 31
        and value == math.floor(value) then
        return value
    end
    return 0
end

function P.now()
    local fn = rawget(_G, "GetTime")
    if type(fn) ~= "function" then return nil end
    local ok, value = pcall(fn)
    value = ok and BBB.PlainValue(value) or nil
    if type(value) == "number" and value == value and value ~= math.huge and value ~= -math.huge then
        return value
    end
    return nil
end

-- A client answer, plain: nil for none, "?" for a secret or a raise.
function P.ask(fn, ...)
    if type(fn) ~= "function" then return nil end
    local ok, value = pcall(fn, ...)
    if not ok then return "?" end
    local plain = BBB.PlainValue(value)
    if plain == nil and type(value) ~= "nil" then return "?" end
    return plain
end

function P.index(t, k) return t[k] end

-- A method of a widget, read without trusting its metatable.
function P.method(object, name)
    if type(object) ~= "table" then return nil end
    local ok, fn = pcall(P.index, object, name)
    if ok and type(fn) == "function" then return fn end
    return nil
end

-- A string as the trace keeps it: no link, a GUID as its tail, no space, cut to `limit`.
function P.text(value, limit)
    if value:find("|H", 1, true) or value:find("|c", 1, true) or value:find("|h", 1, true) then
        return "link"
    end
    if #value >= 16 and value:match("^%a+%-[%x%-]+$") and select(2, value:gsub("%-", "")) >= 2 then
        return T.short(value)
    end
    value = value:gsub("[%s%c|]", "_")
    if value == "" then return "_" end
    if #value > limit then value = value:sub(1, limit) end
    return value
end

function P.field(value)
    if type(value) == "nil" then return "-" end
    local plain = BBB.PlainValue(value)
    if plain == nil then return "?" end
    local kind = type(plain)
    if kind == "boolean" then return plain and "y" or "n" end
    if kind == "number" then
        if plain ~= plain or plain == math.huge or plain == -math.huge then return "?" end
        if plain == math.floor(plain) and plain >= -2147483648 and plain <= 2147483647 then
            return ("%d"):format(plain)
        end
        return ("%.2f"):format(plain)
    end
    if kind == "string" then return P.text(plain, TRACE_FIELD_BYTES) end
    return "?"
end

-- ── The lock, read at call time ─────────────────────────────────────────────

function P.lock()
    local lock = rawget(BBB, "ItemLock")
    if type(lock) == "table" then return lock end
    return nil
end

function P.lockOn()
    local lock = P.lock()
    local enabled = lock and P.method(lock, "enabled")
    if enabled == nil then return false end
    local ok, on = pcall(enabled)
    return ok and on == true
end

function P.returning()
    local lock = P.lock()
    local returning = lock and P.method(lock, "returning")
    if returning == nil then return false end
    local ok, answer = pcall(returning)
    return ok and answer == true
end

-- The trace records: shipped on, the lock switched on, and the character's own switch on.
function P.live()
    if BBB.ITEM_LOCK_TRACE_ENABLED == false or not P.lockOn() then return false end
    local db = rawget(_G, "BootyBayBrokerCharDB")
    local store = type(db) == "table" and db.itemLockTrace or nil
    return not (type(store) == "table" and store.off == true)
end

function P.changed() P.rev = P.rev + 1 end

-- Every lock by GUID, and how many, re-read once the locks or the bags changed. With no lock the
-- lock's own count answers, and nothing is built.
P.EMPTY = {}

function P.locks()
    if P.lockRev == P.rev then return P.lockSet, P.lockCount end
    local lock = P.lock()
    local count = lock and P.method(lock, "count")
    if count ~= nil then
        local ok, n = pcall(count)
        if ok and n == 0 then
            P.lockSet, P.lockCount, P.lockRev = P.EMPTY, 0, P.rev
            return P.EMPTY, 0
        end
    end
    local set, n = {}, 0
    local entries = lock and P.method(lock, "entries")
    if entries ~= nil then
        local ok, list = pcall(entries)
        if ok and type(list) == "table" then
            for _, entry in ipairs(list) do
                if type(entry) == "table" and type(entry.guid) == "string" and set[entry.guid] == nil then
                    set[entry.guid] = entry
                    n = n + 1
                end
            end
        end
    end
    P.lockSet, P.lockCount, P.lockRev = set, n, P.rev
    return set, n
end

function P.liveLocks(set)
    local n = 0
    for _, entry in pairs(set) do
        if entry.away ~= true then n = n + 1 end
    end
    return n
end

-- ── The store ───────────────────────────────────────────────────────────────

function P.fresh()
    return { v = TRACE_VERSION, session = 0, armed = TRACE_SORT_CAPTURES, captured = 0,
        dropped = 0, sortDropped = 0, unknown = 0, failsDropped = 0, rectsDropped = 0,
        rows = {}, sorts = {}, fails = {}, rects = {} }
end

-- A list of strings no longer than `cap`, its newest kept.
function P.trimmed(list, cap)
    if type(list) ~= "table" then return {} end
    local strings = {}
    for _, row in ipairs(list) do
        if type(row) == "string" then strings[#strings + 1] = row end
    end
    if #strings == #list and #list <= cap then return list end
    local out = {}
    for i = math.max(1, #strings - cap + 1), #strings do out[#out + 1] = strings[i] end
    return out
end

function P.repair(store)
    for _, key in ipairs({ "session", "armed", "captured", "dropped", "sortDropped", "unknown",
        "failsDropped", "rectsDropped" }) do
        store[key] = P.whole(store[key])
    end
    store.rows = P.trimmed(store.rows, TRACE_RING_ROWS)
    store.sorts = P.trimmed(store.sorts, TRACE_SORT_AREA_ROWS)
    local fails = {}
    if type(store.fails) == "table" then
        for _, fail in ipairs(store.fails) do
            if type(fail) == "table" and #fails < TRACE_FAIL_ROWS then fails[#fails + 1] = fail end
        end
    end
    store.fails = fails
    local rects, count = {}, 0
    if type(store.rects) == "table" then
        for key, value in pairs(store.rects) do
            if type(key) == "string" and type(value) == "string" and count < TRACE_RECT_ROWS then
                rects[key], count = value, count + 1
            end
        end
    end
    store.rects = rects
    if type(store.head) ~= "table" then store.head = nil end
    if type(store.snap) ~= "table" or type(store.snap.rows) ~= "table" then store.snap = nil end
end

-- The trace's saved table, made where `create` asks; nil while a newer version's stands.
function P.open(create)
    local db = rawget(_G, "BootyBayBrokerCharDB")
    if type(db) ~= "table" then
        if not create or not P.inWorld or type(BBB.CharacterDb) ~= "function" then return nil end
        local ok, made = pcall(BBB.CharacterDb, true)
        if not ok or type(made) ~= "table" then return nil end
        db = made
    end
    local store = db.itemLockTrace
    if type(store) == "table" and P.checked == store then return store end
    if type(store) == "table" and type(store.v) == "number" and store.v > TRACE_VERSION then
        return nil
    end
    if type(store) ~= "table" or store.v ~= TRACE_VERSION then
        if not create then return nil end
        store = P.fresh()
        db.itemLockTrace = store
    end
    P.repair(store)
    P.checked = store
    return store
end

function P.push(store, key, row, cap, dropKey)
    local list = store[key]
    if type(list) ~= "table" then
        list = {}
        store[key] = list
    end
    while #list >= cap do
        table.remove(list, 1)
        store[dropKey] = P.whole(store[dropKey]) + 1
    end
    list[#list + 1] = row
end

function P.prefix(body)
    local row = tostring(P.session or 0) .. ":" .. body
    if #row > TRACE_ROW_BYTES then row = row:sub(1, TRACE_ROW_BYTES) end
    return row
end

-- The session's first write into a store: its number, its header, what waited.
function P.begin(store)
    store.session = P.whole(store.session) + 1
    P.session, P.opened, P.headDone = store.session, store, false
    local stamp = P.stamp()
    local epoch = P.ask(rawget(_G, "time"))
    P.push(store, "rows", P.prefix(stamp .. " ses " .. P.field(epoch) .. " " .. P.field(P.bufferDropped)),
        TRACE_RING_ROWS, "dropped")
    for _, body in ipairs(P.buffer) do P.push(store, "rows", P.prefix(body), TRACE_RING_ROWS, "dropped") end
    P.buffer, P.bufferDropped = {}, 0
    for _, fail in ipairs(P.pendingFails) do P.failInto(store, fail.w, fail.e, fail.n) end
    P.pendingFails = {}
    for key, value in pairs(P.pendingRects) do P.rectInto(store, key, value) end
    P.pendingRects = {}
    store.unknown = P.whole(store.unknown) + P.unknown
    P.unknown = 0
    if P.inWorld then P.head(store) end
end

-- The store a row may be written to now, or nil: it is made only for a character with a lock,
-- or where `force` asks.
function P.reach(force)
    local store = P.open(false)
    if store == nil then
        local want = force == true
        if not want then
            P.changed()
            local _, n = P.locks()
            want = n > 0
        end
        if want then store = P.open(true) end
    end
    if store == nil then return nil end
    if P.opened ~= store then P.begin(store) end
    return store
end

-- ── Rows ────────────────────────────────────────────────────────────────────

function P.stamp(now)
    now = now or P.now()
    if P.t0 == nil then P.t0 = now end
    local ms = "?"
    if now ~= nil and P.t0 ~= nil then ms = ("%.0f"):format((now - P.t0) * 1000) end
    return (P.counting and ("%d"):format(P.frame) or "-") .. " " .. ms
end

function P.body(stamp, kind, n, ...)
    local parts = { stamp, kind }
    for i = 1, n do parts[#parts + 1] = P.field((select(i, ...))) end
    return table.concat(parts, " ")
end

function P.ringAs(force, kind, ...)
    return P.ringAt(P.stamp(), force, kind, ...)
end

function P.ringAt(stamp, force, kind, ...)
    local body = P.body(stamp, kind, select("#", ...), ...)
    local store = P.reach(force)
    if store ~= nil then
        P.push(store, "rows", P.prefix(body), TRACE_RING_ROWS, "dropped")
        return
    end
    if #P.buffer >= TRACE_BUFFER_ROWS then
        table.remove(P.buffer, 1)
        P.bufferDropped = P.bufferDropped + 1
    end
    P.buffer[#P.buffer + 1] = body
end

function P.ring(kind, ...) P.ringAs(false, kind, ...) end

function P.sortRowAt(cap, stamp, kind, ...)
    if kind ~= "cdone" and cap.rows >= TRACE_CAPTURE_MAX_ROWS then
        cap.cut = cap.cut + 1
        return
    end
    cap.rows = cap.rows + 1
    local store = P.reach(true)
    if store == nil then return end
    P.push(store, "sorts", P.prefix(P.body(stamp, kind, select("#", ...), ...)),
        TRACE_SORT_AREA_ROWS, "sortDropped")
end

function P.sortRow(kind, ...)
    local cap = P.cap
    if cap ~= nil then P.sortRowAt(cap, P.stamp(), kind, ...) end
end

-- ── Frames ──────────────────────────────────────────────────────────────────

function P.startFrames(seconds)
    local now = P.now()
    if now == nil or P.events == nil then return end
    local untilAt = now + seconds
    if P.frameUntil == nil or untilAt > P.frameUntil then P.frameUntil = untilAt end
    if not P.counting and pcall(P.events.SetScript, P.events, "OnUpdate", P.tick) then
        P.counting = true
    end
end

function P.stopFrames()
    P.frameUntil = nil
    if P.counting and P.events ~= nil then pcall(P.events.SetScript, P.events, "OnUpdate", nil) end
    P.counting = false
end

function P.wanted(now)
    if P.cap ~= nil or P.sample ~= nil or P.cur3 ~= nil then return true end
    return now ~= nil and P.frameUntil ~= nil and now < P.frameUntil
end

function P.tick()
    if not pcall(P.frameWork) then P.internal = P.internal + 1 end
    P.frame = P.frame + 1
end

function P.frameWork()
    local now = P.now()
    if P.cap ~= nil and not P.live() then P.endCapture("off") end
    local cap = P.cap
    if cap ~= nil then
        P.flush(cap)
        if not cap.free and next(cap.busy) == nil then
            cap.free = true
            P.sortRow("free")
        end
        if now ~= nil and cap.at ~= nil and now - cap.at >= TRACE_CAPTURE_SECONDS then
            P.endCapture("time")
        end
    end
    P.samples()
    if not P.wanted(now) then P.stopFrames() end
end

-- ── The bags ────────────────────────────────────────────────────────────────

function P.carried()
    local ok, list = pcall(Containers.carriedBags)
    if ok and type(list) == "table" then return list end
    return {}
end

function P.keyring()
    local enum = rawget(_G, "Enum")
    local index = type(enum) == "table" and enum.BagIndex or nil
    local id = type(index) == "table" and index.Keyring or nil
    if type(id) ~= "number" then id = rawget(_G, "KEYRING_CONTAINER") end
    if type(id) ~= "number" then return nil end
    for _, bag in ipairs(P.carried()) do
        if bag == id then return nil end
    end
    return id
end

function P.location()
    local api = rawget(_G, "ItemLocation")
    if P.loc ~= nil and P.locApi == api then return P.loc end
    P.loc, P.locApi = nil, api
    local create = P.method(api, "CreateEmpty")
    if create == nil then return nil end
    local ok, location = pcall(create, api)
    if ok and P.method(location, "SetBagAndSlot") ~= nil then P.loc = location end
    return P.loc
end

function P.guidOf(location)
    local item = rawget(_G, "C_Item")
    local read = P.method(item, "GetItemGUID")
    if read == nil then return nil end
    local exists = P.method(item, "DoesItemExist")
    if exists ~= nil then
        local ok, answer = pcall(exists, location)
        if not ok or BBB.PlainValue(answer) ~= true then return nil end
    end
    local ok, guid = pcall(read, location)
    guid = ok and BBB.PlainValue(guid) or nil
    if type(guid) == "string" and guid ~= "" then return guid end
    return nil
end

function P.guidAt(bag, slot)
    local location = P.location()
    if location == nil or not pcall(location.SetBagAndSlot, location, bag, slot) then return nil end
    return P.guidOf(location)
end

-- Whether the client says an item stands in (bag, slot): true, false, or "?".
function P.exists(bag, slot)
    local location = P.location()
    local exists = P.method(rawget(_G, "C_Item"), "DoesItemExist")
    if location == nil or exists == nil then return nil end
    if not pcall(location.SetBagAndSlot, location, bag, slot) then return "?" end
    return P.ask(exists, location)
end

-- The carried bags' slots, those holding a stack and those in use; and, with a lock set,
-- where each lock's stack stands ("bag:slotxcount"), the keyring too where `ring` asks.
-- With `bases` (the base item ids a lock holds), also every carried stack of those items by key.
function P.walk(set, ring, bases)
    local out = { slots = 0, used = 0, inUse = 0, found = {}, n = 0, busy = {}, stacks = {} }
    local api = Containers.readApi()
    if api == nil then return out end
    local bags = {}
    for _, bag in ipairs(P.carried()) do bags[#bags + 1] = bag end
    local ringBag = ring and P.keyring() or nil
    if ringBag ~= nil then bags[#bags + 1] = ringBag end
    local record = {}
    for _, bag in ipairs(bags) do
        local count = Containers.slotCountOf(api, bag, TRACE_SLOT_CEILING)
        local carried = bag ~= ringBag
        if carried then out.slots = out.slots + count end
        for slot = 1, count do
            if Containers.readSlot(api, bag, slot, record) ~= nil then
                if carried then
                    out.used = out.used + 1
                    if record.locked then
                        out.inUse = out.inUse + 1
                        out.busy[bag .. ":" .. slot] = true
                    end
                end
                if set ~= nil then
                    local guid = P.guidAt(bag, slot)
                    if guid ~= nil and set[guid] ~= nil then
                        out.found[guid] = bag .. ":" .. slot .. "x" .. record.count
                        out.n = out.n + 1
                    end
                    if bases ~= nil and carried and record.itemId ~= nil and bases[record.itemId] then
                        local key = record.key or ("i:" .. tostring(record.itemId))
                        local list = out.stacks[key]
                        if list == nil then
                            list = {}
                            out.stacks[key] = list
                        end
                        list[#list + 1] = { guid = guid, bag = bag, slot = slot, count = record.count }
                    end
                end
            end
        end
    end
    return out
end

function P.family(bag)
    if bag == 0 then return 0 end
    local free = P.method(rawget(_G, "C_Container"), "GetContainerNumFreeSlots")
    if free == nil then return nil end
    local ok, _, family = pcall(free, bag)
    if not ok then return "?" end
    family = BBB.PlainValue(family)
    if type(family) == "number" then return family end
    return "?"
end

-- ── The session header ──────────────────────────────────────────────────────

function P.headText(...)
    local parts = {}
    for i = 1, select("#", ...) do parts[#parts + 1] = P.field((select(i, ...))) end
    local text = table.concat(parts, " ")
    if #text > TRACE_HEAD_BYTES then text = text:sub(1, TRACE_HEAD_BYTES) end
    return text
end

function P.cvar(name)
    local getter = P.method(rawget(_G, "C_CVar"), "GetCVar") or rawget(_G, "GetCVar")
    return P.ask(getter, name)
end

function P.head(store)
    P.headDone = true
    local h = { s = P.session, at = P.headText(P.ask(rawget(_G, "time"))) }
    local info = rawget(_G, "GetBuildInfo")
    if type(info) == "function" then
        local ok, version, build, _, toc = pcall(info)
        if ok then
            h.build, h.iface = P.headText(version, build), P.headText(toc)
        else
            h.build, h.iface = "?", "?"
        end
    end
    local version = P.method(BBB, "GetGameVersion")
    h.flavor = P.headText(version and P.ask(version, BBB), rawget(_G, "WOW_PROJECT_ID"))
    h.version = P.headText(BBB.version, BBB.PACKAGE_VERSION)
    h.locale = P.headText(P.ask(rawget(_G, "GetLocale")))
    h.screen = P.headText(P.ask(rawget(_G, "GetScreenWidth")), P.ask(rawget(_G, "GetScreenHeight")))
    local physical = rawget(_G, "GetPhysicalScreenSize")
    if type(physical) == "function" then
        local ok, w, ht = pcall(physical)
        h.phys = ok and P.headText(w, ht) or "?"
    end
    local parent = rawget(_G, "UIParent")
    local scale = P.method(parent, "GetEffectiveScale")
    h.scale = P.headText(scale and P.ask(scale, parent), P.cvar("uiScale"), P.cvar("useUiScale"))
    h.combined = P.headText(P.cvar("combinedBags"))
    h.bags = P.headText(table.concat(P.carried(), ","), P.ask(Containers.reagentBagIndex),
        P.keyring())
    P.layout(h)
    store.head = h
end

-- The bag layout the client publishes (the design record's § 9 owes these).
function P.layout(h)
    local constants = rawget(_G, "Constants")
    local inventory = type(constants) == "table" and constants.InventoryConstants or nil
    local action = rawget(_G, "C_ActionBar")
    h.consts = P.headText(rawget(_G, "NUM_BAG_SLOTS"), rawget(_G, "NUM_REAGENTBAG_SLOTS"),
        type(inventory) == "table" and inventory.NumCharacterBankSlots or nil,
        P.ask(P.method(action, "ShouldShowKeyring")), rawget(_G, "CONTAINER_BAG_OFFSET"))
    local ns = rawget(_G, "C_Container")
    local slots, inv = {}, {}
    local numSlots = P.method(ns, "GetContainerNumSlots")
    local toInventory = P.method(ns, "ContainerIDToInventoryID")
    for bag = -1, 5 do slots[#slots + 1] = bag .. ":" .. P.field(P.ask(numSlots, bag)) end
    for bag = 1, 5 do inv[#inv + 1] = bag .. ":" .. P.field(P.ask(toInventory, bag)) end
    h.slots = P.headText(table.concat(slots, ","))
    h.inv = P.headText(table.concat(inv, ","))
    local first = P.ask(toInventory, 1)
    local location = P.location()
    local worn = nil
    if type(first) == "number" and location ~= nil and P.method(location, "SetEquipmentSlot") ~= nil
        and pcall(location.SetEquipmentSlot, location, first) then
        worn = P.guidOf(location) ~= nil
    end
    h.worn = P.headText(worn)
end

-- ── The sort capture ────────────────────────────────────────────────────────

function P.bucket(cap)
    local now = P.now()
    local b = cap.bucket
    if b ~= nil and b.t ~= now then
        P.flush(cap)
        b = nil
    end
    if b == nil then
        b = { t = now, stamp = P.stamp(now), L = { 0, 0, 0 }, U = { 0, 0, 0 }, C = { 0, 0, 0 },
            bags = {}, carried = cap.carried }
        cap.bucket = b
    end
    return b
end

-- This frame's lock events while no capture is open, for a character with a lock: the client
-- sends a sort's own storm inside the call, ahead of the hook that opens the capture, which
-- takes this frame's counts as its first row.
function P.early()
    local _, n = P.locks()
    if n == 0 then return nil end
    local now = P.now()
    local b = P.pre
    if b == nil or b.t ~= now then
        P.closeEarly(b)
        local carried = {}
        for _, bag in ipairs(P.carried()) do carried[bag] = true end
        b = { t = now, stamp = P.stamp(now), L = { 0, 0, 0 }, U = { 0, 0, 0 }, C = { 0, 0, 0 },
            bags = {}, carried = carried }
        P.pre = b
    end
    return b
end

-- One row a frame: the lock events of carried, worn and other slots, and the bags reported.
function P.flush(cap)
    local b = cap.bucket
    if b == nil then return end
    cap.bucket = nil
    local bags = #b.bags > 0 and table.concat(b.bags, ",") or "-"
    P.sortRowAt(cap, b.stamp, "fl", b.L[1], b.L[2], b.L[3], b.U[1], b.U[2], b.U[3],
        b.C[1], b.C[2], b.C[3], bags)
end

-- 1 a carried slot, 2 a worn one (no slot argument), 3 any other container.
function P.classOf(carried, bag, slot)
    bag, slot = BBB.PlainValue(bag), BBB.PlainValue(slot)
    if slot == nil then return 2 end
    if carried[bag] then return 1 end
    return 3
end

function P.frameBucket()
    local cap = P.cap
    if cap ~= nil then return P.bucket(cap) end
    return P.early()
end

-- The carried slots a capture holds in use follow ITEM_LOCKED and ITEM_UNLOCKED between the
-- walks it makes at the call and each settle, so no frame walks the bags.
function P.lockEvent(column, bag, slot)
    local b = P.frameBucket()
    if b == nil then return end
    local class = P.classOf(b.carried, bag, slot)
    b[column][class] = b[column][class] + 1
    if class ~= 1 or column == "C" then return end
    local key = tostring(BBB.PlainValue(bag)) .. ":" .. tostring(BBB.PlainValue(slot))
    local cap = P.cap
    if cap ~= nil then
        cap.busy[key] = column == "L" or nil
    elseif column == "U" and b.unlocked == nil then
        b.unlocked, b.where = key, P.context()
    end
end

-- The window a stack can be released from with no bag change: the auction house's Sell slot,
-- mail, trade; or the put-back's own window. Nil for none.
P.CONTEXTS = { { "AuctionHouseFrame", "ah" }, { "SendMailFrame", "mail" }, { "MailFrame", "mail" },
    { "TradeFrame", "trade" } }

function P.context()
    for _, pair in ipairs(P.CONTEXTS) do
        local frame = rawget(_G, pair[1])
        local shown = P.method(frame, "IsShown")
        if shown ~= nil and P.ask(shown, frame) == true then return pair[2] end
    end
    if P.window then return "window" end
    return nil
end

-- A frame outside a capture that freed a carried slot and reported no bag, while one of those
-- windows was open (an unlock that reaches Lua alone): one row, a few a session.
function P.closeEarly(b)
    if b == nil or b.unlocked == nil or b.where == nil or #b.bags > 0 then return end
    if P.unlocks >= TRACE_UNLOCK_ROWS or not P.live() then return end
    P.unlocks = P.unlocks + 1
    P.ringAt(b.stamp, false, "ul", b.where, b.unlocked, b.U[1], b.L[1])
end

function P.bagFlags()
    local cells = {}
    local ns = rawget(_G, "C_Container")
    local flagOf = P.method(ns, "GetBagSlotFlag")
    local enum = rawget(_G, "Enum")
    local flags = type(enum) == "table" and enum.BagSlotFlags or nil
    local ignore = type(flags) == "table" and flags.DisableAutoSort or nil
    local bags = P.carried()
    local ring = P.keyring()
    if ring ~= nil then bags[#bags + 1] = ring end
    for _, bag in ipairs(bags) do
        local ignored = "-"
        if bag == 0 then
            ignored = P.field(P.ask(P.method(ns, "GetBackpackAutosortDisabled")))
        elseif flagOf ~= nil and ignore ~= nil then
            ignored = P.field(P.ask(flagOf, bag, ignore))
        end
        cells[#cells + 1] = bag .. ":" .. P.field(P.family(bag)) .. ":" .. ignored
    end
    return cells
end

function P.onSort()
    P.hookButton()
    if not P.live() then return end
    P.changed()
    local set, n = P.locks()
    if n == 0 then return end
    local store = P.reach(true)
    if store == nil then return end
    local now = P.now()
    -- The call's own storm: this frame's counts, kept apart from a capture this sort ends.
    local early = P.pre
    P.pre = nil
    if P.cap ~= nil then
        local open = P.cap.bucket
        if open ~= nil and open.t == now then
            P.cap.bucket = nil
            early = open
        end
        P.endCapture("again")
    end
    if P.whole(store.armed) <= 0 then return end
    store.armed = P.whole(store.armed) - 1
    store.captured = P.whole(store.captured) + 1
    local carried = {}
    for _, bag in ipairs(P.carried()) do carried[bag] = true end
    local bases = P.lockBases(set)
    local walk = P.walk(set, true, bases)
    P.cap = { n = store.captured, at = now, rows = 0, cut = 0, carried = carried,
        pos0 = walk.found, last = walk.found, free = false, busy = walk.busy, bases = bases }
    P.startFrames(TRACE_CAPTURE_SECONDS)
    P.sortRow("sort", P.cap.n, (now ~= nil and P.clickAt == now) and "click" or "call",
        walk.inUse, walk.used, walk.n, n)
    local cells = P.bagFlags()
    P.sortRow("bags", unpack(cells, 1, math.min(#cells, 8)))
    P.keysBefore(P.cap, walk)
    if early ~= nil and early.t == now then
        early.stamp, early.carried = P.stamp(now), carried
        P.cap.bucket = early
    end
end

-- Each held stack that moved: `kind` names the span (since the last settle, or the whole sort).
function P.moves(prev, now, kind)
    local keys = {}
    for guid, at in pairs(now) do
        if prev[guid] ~= at then keys[#keys + 1] = guid end
    end
    for guid in pairs(prev) do
        if now[guid] == nil then keys[#keys + 1] = guid end
    end
    table.sort(keys)
    for _, guid in ipairs(keys) do P.sortRow(kind, T.short(guid), prev[guid], now[guid]) end
end

-- The base item ids the locks hold, or nil for none.
function P.lockBases(set)
    local out, any = {}, false
    for _, entry in pairs(set) do
        local id = tonumber(tostring(entry.key or ""):match("^i:(%d+)"))
        if id ~= nil then out[id], any = true, true end
    end
    if any then return out end
    return nil
end

-- The stacks of `keys` as row cells ("<guid>@<bag>:<slot>x<count>") in slot order, and one string
-- that changes with any of them.
function P.keyCells(stacks, keys)
    local out, parts = {}, {}
    for _, key in ipairs(keys) do
        local list = {}
        for _, stack in ipairs(stacks[key] or {}) do list[#list + 1] = stack end
        table.sort(list, function(a, b)
            if a.bag ~= b.bag then return a.bag < b.bag end
            return a.slot < b.slot
        end)
        local cells = {}
        for i, stack in ipairs(list) do
            cells[i] = T.short(stack.guid) .. "@" .. stack.bag .. ":" .. stack.slot .. "x" .. stack.count
        end
        out[#out + 1] = { key = key, cells = cells }
        parts[#parts + 1] = key .. "=" .. table.concat(cells, ",")
    end
    return out, table.concat(parts, ";")
end

-- One row of up to TRACE_KEY_ROW_CELLS stacks a key, TRACE_KEY_STACKS stacks a snapshot, the rest
-- counted ("+N").
function P.keyRows(kind, groups)
    local left = TRACE_KEY_STACKS
    for _, group in ipairs(groups) do
        if left <= 0 then return end
        local cells, i = group.cells, 1
        repeat
            local row = {}
            while #row < TRACE_KEY_ROW_CELLS and i <= #cells and left > 0 do
                row[#row + 1] = cells[i]
                i, left = i + 1, left - 1
            end
            if left <= 0 and i <= #cells then row[#row + 1] = "+" .. (#cells - i + 1) end
            P.sortRow(kind, group.key, unpack(row))
        until i > #cells or left <= 0
    end
end

-- Every stack of a locked item that stood in two or more stacks as the sort was called: before it
-- (kb), and after each settle that changed them (ka), so a merge's surviving GUID can be read.
function P.keysBefore(cap, walk)
    local keys = {}
    for key, list in pairs(walk.stacks) do
        if #list >= 2 then keys[#keys + 1] = key end
    end
    table.sort(keys)
    while #keys > TRACE_KEY_KEYS do table.remove(keys) end
    cap.keys = keys
    if #keys == 0 then return end
    local groups, sig = P.keyCells(walk.stacks, keys)
    cap.keySig = sig
    P.keyRows("kb", groups)
end

function P.keysAfter(cap, walk)
    if cap.keys == nil or #cap.keys == 0 then return end
    local groups, sig = P.keyCells(walk.stacks, cap.keys)
    if sig == cap.keySig then return end
    cap.keySig = sig
    P.keyRows("ka", groups)
end

function P.captureSettle()
    local cap = P.cap
    P.flush(cap)
    local walk = P.walk(P.locks(), true, cap.bases)
    P.sortRow("bud", walk.inUse, walk.used)
    P.moves(cap.last, walk.found, "mv")
    P.keysAfter(cap, walk)
    cap.last, cap.busy = walk.found, walk.busy
end

function P.endCapture(reason)
    local cap = P.cap
    if cap == nil then return end
    P.flush(cap)
    local walk = P.walk(P.locks(), true, cap.bases)
    P.moves(cap.pos0, walk.found, "net")
    P.keysAfter(cap, walk)
    local now = P.now()
    local seconds = (now ~= nil and cap.at ~= nil) and ("%.1f"):format(now - cap.at) or nil
    P.sortRow("cdone", reason, seconds, cap.cut)
    P.cap = nil
end

-- ── Pickups of a held stack ─────────────────────────────────────────────────

-- What the cursor holds: its kind, the slot it came from, that stack's GUID and count.
function P.cursor()
    local kind = P.ask(rawget(_G, "GetCursorInfo"))
    local cursor = rawget(_G, "C_Cursor")
    local getItem = P.method(cursor, "GetCursorItem")
    if getItem == nil then return kind end
    local ok, location = pcall(getItem)
    local bagAndSlot = ok and P.method(location, "GetBagAndSlot") or nil
    if bagAndSlot == nil then return kind end
    local okAt, bag, slot = pcall(bagAndSlot, location)
    if not okAt then return kind end
    bag, slot = BBB.PlainValue(bag), BBB.PlainValue(slot)
    local count = P.ask(P.method(rawget(_G, "C_Item"), "GetStackCount"), location)
    return kind, bag, slot, P.guidOf(location), count
end

function P.pend(bag, slot)
    for _, at in ipairs(P.pending) do
        if at.bag == bag and at.slot == slot then return end
    end
    if #P.pending < TRACE_PENDING_SLOTS then P.pending[#P.pending + 1] = { bag = bag, slot = slot } end
end

function P.onPickup(kind, bag, slot, amount)
    if P.pickups >= TRACE_PICKUP_ROWS then
        P.carrying = nil
        return
    end
    if not P.live() or P.returning() then return end
    local set, n = P.locks()
    if n == 0 then return end
    bag, slot = BBB.PlainValue(bag), BBB.PlainValue(slot)
    local guid = P.guidAt(bag, slot)
    local cursorKind, cursorBag, cursorSlot, cursorGuid, cursorCount = P.cursor()
    local heldHere = guid ~= nil and set[guid] ~= nil
    local heldOnCursor = cursorGuid ~= nil and set[cursorGuid] ~= nil
    if not heldHere and not heldOnCursor and P.carrying == nil then return end
    P.pickups, P.pickAt = P.pickups + 1, P.now()
    local from = "none"
    if cursorBag ~= nil then from = tostring(cursorBag) .. ":" .. tostring(cursorSlot) end
    P.ring(kind, bag, slot, amount, cursorKind, from, cursorCount, P.exists(bag, slot), T.short(guid))
    P.carrying = nil
    if heldOnCursor then P.carrying = { bag = cursorBag, slot = cursorSlot } end
    P.pend(bag, slot)
    if cursorBag ~= nil then P.pend(cursorBag, cursorSlot) end
    P.sample = { bag = bag, slot = slot }
    P.startFrames(2)
end

function P.slotInUse(bag, slot)
    local api = Containers.readApi()
    if api == nil or bag == nil then return "?" end
    local record = Containers.readSlot(api, bag, slot, {})
    if record == nil then return "-" end
    return record.locked
end

-- One frame after a pickup, and the three frames after the cursor let a held stack go.
function P.samples()
    local sample = P.sample
    if sample ~= nil then
        P.sample = nil
        P.ring("up1", sample.bag, sample.slot, P.exists(sample.bag, sample.slot),
            T.short(P.guidAt(sample.bag, sample.slot)), P.slotInUse(sample.bag, sample.slot))
    end
    local c = P.cur3
    if c ~= nil then
        c.n = c.n + 1
        P.ring("cur3", c.n, P.slotInUse(c.bag, c.slot), P.ask(rawget(_G, "CursorHasItem")), c.reported)
        if c.n >= 3 then
            P.cur3 = nil
            if P.carrying ~= nil and P.carrying.gone then P.carrying = nil end
        end
    end
end

function P.settlePending()
    if #P.pending == 0 then return end
    local list = P.pending
    P.pending = {}
    if not P.live() then return end
    local api = Containers.readApi()
    if api == nil then return end
    local record = {}
    for _, at in ipairs(list) do
        local count, inUse = 0, false
        if Containers.readSlot(api, at.bag, at.slot, record) ~= nil then
            count, inUse = record.count, record.locked
        end
        P.ring("upset", at.bag, at.slot, T.short(P.guidAt(at.bag, at.slot)), count, inUse)
    end
end

-- ── The world ───────────────────────────────────────────────────────────────

function P.worldEvent(code, count, a, b)
    P.worldAt = P.now()
    P.world = { last = nil, cu = 0, miss = 0 }
    if not P.live() then return end
    local set, n = P.locks()
    if n == 0 then return end
    if count then
        local walk = P.walk(set, false)
        P.lastFound = walk.found
        P.ring("world", code, P.loot, walk.slots, walk.used, walk.n, n)
    else
        P.ring("world", code, P.loot, a, b)
    end
end

-- Where each lock last stood, by the short GUID: this session's last reading, else the
-- logout snapshot of the last one.
function P.lastSeen()
    local out = {}
    if P.lastFound ~= nil then
        for guid, at in pairs(P.lastFound) do out[T.short(guid)] = at end
        return out
    end
    local store = P.reach(false)
    local snap = store and store.snap or nil
    if type(snap) == "table" and type(snap.rows) == "table" then
        for _, row in ipairs(snap.rows) do
            local short, at = tostring(row):match("^(%S+) (%S+)")
            if short ~= nil then out[short] = at end
        end
    end
    return out
end

-- Each lock carried before the world was left and not found now: what stands in its slot.
function P.misses(set, walk)
    local world = P.world
    local seen = P.lastSeen()
    local keys = {}
    for guid in pairs(set) do
        local at = seen[T.short(guid)]
        if walk.found[guid] == nil and type(at) == "string" and at:match("^%-?%d+:%d+") then
            keys[#keys + 1] = guid
        end
    end
    table.sort(keys)
    local api = Containers.readApi()
    for _, guid in ipairs(keys) do
        if world.miss >= TRACE_MISS_ROWS then return end
        world.miss = world.miss + 1
        local at = seen[T.short(guid)]
        local bag, slot = nil, nil
        if type(at) == "string" then bag, slot = at:match("^(%-?%d+):(%d+)") end
        bag, slot = tonumber(bag), tonumber(slot)
        local standing, count, key = nil, nil, nil
        if bag ~= nil and api ~= nil then
            local record = Containers.readSlot(api, bag, slot, {})
            if record ~= nil then
                standing, count, key = T.short(P.guidAt(bag, slot)), record.count, record.key
            end
        end
        P.ring("miss", T.short(guid), at, standing, count, key)
    end
end

function P.worldLook()
    local world, now = P.world, P.now()
    if world == nil or P.worldAt == nil or now == nil or now - P.worldAt > TRACE_WORLD_SECONDS then
        return
    end
    if not P.live() then return end
    local set, n = P.locks()
    if n == 0 then return end
    local walk = P.walk(set, false)
    local away = n - P.liveLocks(set)
    local key = table.concat({ walk.slots, walk.used, walk.n, n, away }, ":")
    if key == world.last then return end
    world.last = key
    P.ring("bag60", ("%.1f"):format(now - P.worldAt), walk.slots, walk.used, walk.n, n, away, world.cu)
    if walk.n < n then P.misses(set, walk) end
end

-- Each lock where it stands, at logout and as the world is left.
function P.snapshot(why)
    if not P.live() then return end
    P.changed()
    local set, n = P.locks()
    if n == 0 then return end
    local store = P.reach(false)
    if store == nil then return end
    local prior = store.snap
    if why == "leave" and type(prior) == "table" and prior.s == P.session and prior.why == "logout" then
        return
    end
    local walk = P.walk(set, true)
    P.lastFound = walk.found
    local guids = {}
    for guid in pairs(set) do guids[#guids + 1] = guid end
    table.sort(guids)
    local rows = {}
    for i = 1, math.min(#guids, TRACE_SNAP_ROWS) do
        local guid = guids[i]
        local at = walk.found[guid] or (set[guid].away == true and "away" or "gone")
        local row = T.short(guid) .. " " .. at .. " " .. P.field(set[guid].key)
        if #row > TRACE_ROW_BYTES then row = row:sub(1, TRACE_ROW_BYTES) end
        rows[i] = row
    end
    local stamp = P.stamp()
    store.snap = { s = P.session, why = why, at = stamp, n = n, rows = rows }
end

-- ── The events ──────────────────────────────────────────────────────────────

P.ON = {}

function P.ON.LOADING_SCREEN_ENABLED() P.worldEvent("LSE", false) end
function P.ON.LOADING_SCREEN_DISABLED() P.worldEvent("LSD", false) end

function P.ON.PLAYER_LEAVING_WORLD()
    P.worldEvent("PLW", true)
    P.snapshot("leave")
end

function P.ON.PLAYER_ENTERING_WORLD(initial, reload)
    P.inWorld = true
    P.hookButton()
    P.changed()
    P.worldEvent("PEW", false, initial, reload)
    if not P.headDone and P.live() then
        local store = P.reach(false)
        if store ~= nil and not P.headDone then P.head(store) end
    end
end

function P.ON.PLAYER_LOGOUT()
    P.closeEarly(P.pre)
    P.pre = nil
    P.endCapture("logout")
    P.snapshot("logout")
end

function P.ON.BAG_CONTAINER_UPDATE()
    local world = P.world
    if world ~= nil then world.cu = world.cu + 1 end
end

function P.ON.BAG_UPDATE_DELAYED()
    P.changed()
    if P.cap ~= nil then P.captureSettle() end
    P.settlePending()
    P.boughtBack()
    P.worldLook()
end

function P.ON.BAG_UPDATE(bag)
    bag = BBB.PlainValue(bag)
    local c = P.cur3
    if c ~= nil and bag == c.bag then c.reported = true end
    local b = P.frameBucket()
    if b == nil then return end
    local named = P.field(bag)
    for _, seen in ipairs(b.bags) do
        if seen == named then return end
    end
    if #b.bags < 12 then b.bags[#b.bags + 1] = named end
end

function P.ON.ITEM_LOCKED(bag, slot) P.lockEvent("L", bag, slot) end
function P.ON.ITEM_UNLOCKED(bag, slot) P.lockEvent("U", bag, slot) end
function P.ON.ITEM_LOCK_CHANGED(bag, slot) P.lockEvent("C", bag, slot) end

function P.ON.PLAYER_EQUIPMENT_CHANGED(slot, has)
    if P.cap ~= nil then
        P.sortRow("eqc", slot, has)
    elseif P.window and P.live() then
        P.ring("eqc", slot, has)
    end
end

function P.ON.UNIT_INVENTORY_CHANGED(unit)
    if P.cap ~= nil then P.sortRow("uic", unit) end
end

-- The client's error, by its type alone (its words may name an item or a player): inside a
-- capture, or just after a recorded pickup, a few a session.
function P.ON.UI_ERROR_MESSAGE(errorType)
    local code = BBB.PlainValue(errorType)
    if type(code) ~= "number" then code = "?" end
    if P.cap ~= nil then return P.sortRow("uierr", code) end
    local now = P.now()
    if P.uierrs >= TRACE_UIERR_ROWS or now == nil or P.pickAt == nil
        or now - P.pickAt > P.NEAR_PICKUP or not P.live() then
        return
    end
    P.uierrs = P.uierrs + 1
    P.ring("uierr", code)
end

-- A held stack on the cursor: what the cursor says as it changes, and once it lets the stack
-- go, the three frames after. The pickup call that follows, if any, ends the carry.
function P.ON.CURSOR_CHANGED(isDefault, newType, oldType, oldVirtual)
    local carrying = P.carrying
    if carrying == nil or carrying.gone or not P.live() then return end
    local has = P.ask(rawget(_G, "CursorHasItem"))
    P.ring("cur", isDefault, newType, oldType, oldVirtual, has)
    if has == false then
        carrying.gone = true
        if carrying.bag ~= nil then
            P.cur3 = { bag = carrying.bag, slot = carrying.slot, n = 0, reported = false }
            P.startFrames(1)
        end
    end
end

function P.ON.CURRENT_SPELL_CAST_CHANGED(cancelled)
    if P.targets >= TRACE_TARGET_ROWS then return end
    local targeting = P.ask(rawget(_G, "SpellIsTargeting"))
    if targeting == P.targeting then return end
    P.targeting = targeting
    if P.lockCount == 0 or not P.live() then return end
    P.targets = P.targets + 1
    P.ring("targ", cancelled, targeting)
end

function P.ON.LOOT_OPENED() P.loot = true end
function P.ON.LOOT_CLOSED() P.loot = false end

function P.blocked(event, addon, action)
    addon = BBB.PlainValue(addon)
    if type(addon) ~= "string" then return end
    if addon:match("^%s*(.-)%s*$"):lower() ~= tostring(ADDON_NAME):lower() then return end
    if not P.live() then return end
    P.ring("blocked", event == "ADDON_ACTION_FORBIDDEN" and "forbidden" or "blocked", action)
end

function P.ON.ADDON_ACTION_BLOCKED(addon, action) P.blocked("ADDON_ACTION_BLOCKED", addon, action) end
function P.ON.ADDON_ACTION_FORBIDDEN(addon, action) P.blocked("ADDON_ACTION_FORBIDDEN", addon, action) end

-- What the trace still hears while the put-back issues its own pair: counts and the client's
-- words, never a read of the bags.
P.DURING_PAIR = { ADDON_ACTION_BLOCKED = true, ADDON_ACTION_FORBIDDEN = true, UI_ERROR_MESSAGE = true,
    ITEM_LOCKED = true, ITEM_UNLOCKED = true, ITEM_LOCK_CHANGED = true, BAG_UPDATE = true }

function P.onEvent(_, event, ...)
    local handler = P.ON[event]
    if handler == nil or (not P.DURING_PAIR[event] and P.returning()) then return end
    -- The lock switched off: the trace hears nothing but the world's return (its button hook).
    if event ~= "PLAYER_ENTERING_WORLD" and not P.lockOn() then return end
    local ok = pcall(handler, ...)
    if not ok then P.internal = P.internal + 1 end
end

-- ── Hooks ───────────────────────────────────────────────────────────────────

function P.onClick()
    P.clickAt = P.now()
    if not P.live() or P.lockCount == 0 then return end
    P.startFrames(1)
    P.ring("click")
end

-- The bags' Clean Up button, hooked once it exists.
function P.hookButton()
    if P.button ~= nil then return end
    local button = rawget(_G, "BagItemAutoSortButton")
    local hook = P.method(button, "HookScript")
    if hook == nil then return end
    if pcall(hook, button, "PreClick", function() pcall(P.onClick) end) then P.button = button end
end

-- Every carried stack by GUID: its slot, count and key.
function P.inventory()
    local out = {}
    local api = Containers.readApi()
    if api == nil then return out end
    local record = {}
    for _, bag in ipairs(P.carried()) do
        for slot = 1, Containers.slotCountOf(api, bag, TRACE_SLOT_CEILING) do
            if Containers.readSlot(api, bag, slot, record) ~= nil then
                local guid = P.guidAt(bag, slot)
                if guid ~= nil then
                    out[guid] = { at = bag .. ":" .. slot, count = record.count, key = record.key }
                end
            end
        end
    end
    return out
end

-- A buyback, and at the next settle the stacks it made: a GUID the bags did not hold, or a
-- stack that grew.
function P.onBuyback(index)
    if P.buybacks >= TRACE_BUYBACK_ROWS or not P.live() then return end
    local set, n = P.locks()
    if n == 0 then return end
    P.buybacks = P.buybacks + 1
    P.ring("buyback", index, n - P.liveLocks(set))
    P.buy = { at = P.now(), before = P.inventory() }
end

function P.boughtBack()
    local buy = P.buy
    if buy == nil then return end
    local now = P.now()
    if now == nil or buy.at == nil or now - buy.at > TRACE_BUYBACK_SECONDS then
        P.buy = nil
        return
    end
    local after, rows = P.inventory(), {}
    for guid, stack in pairs(after) do
        local was = buy.before[guid]
        if was == nil then
            rows[#rows + 1] = { guid, "bbnew", stack.at, stack.count, stack.key }
        elseif stack.count > was.count then
            rows[#rows + 1] = { guid, "bbgrow", stack.at, was.count, stack.count }
        end
    end
    if #rows == 0 then return end
    P.buy = nil
    table.sort(rows, function(a, b) return a[1] < b[1] end)
    for i = 1, math.min(#rows, 3) do
        local row = rows[i]
        P.ring(row[2], T.short(row[1]), row[3], row[4], row[5])
    end
end

-- ── The public calls ────────────────────────────────────────────────────────

--- The last eight characters of a GUID, the only part the trace keeps; "-" for none.
function T.short(guid)
    if type(guid) == "nil" then return "-" end
    local ok, text = pcall(function()
        local plain = BBB.PlainValue(guid)
        if type(plain) ~= "string" then return "?" end
        plain = plain:gsub("[^%w%-]", "")
        if plain == "" then return "?" end
        return plain:sub(-8)
    end)
    if ok then return text end
    return "?"
end

function P.note(kind, a, b, c, d, e)
    if not P.live() then return end
    if type(kind) ~= "string" or not P.NOTE_KINDS[kind] then
        local store = P.reach(false)
        if store ~= nil then
            store.unknown = P.whole(store.unknown) + 1
        else
            P.unknown = P.unknown + 1
        end
        return
    end
    if kind == "arm" then
        P.window = true
        P.startFrames(TRACE_CAPTURE_SECONDS)
    elseif kind == "close" or kind == "stand" then
        P.window = false
    elseif kind == "pair" then
        P.startFrames(2)
        P.pickAt = P.now()
    end
    if kind == "toggle" or kind == "make" then P.changed() end
    -- No second pickup: the cursor's kind after it would read as an empty cursor.
    if kind == "pair2" and type(b) == "nil" then b = "miss" end
    local n = 5
    while n > 0 and type((select(n, a, b, c, d, e))) == "nil" do n = n - 1 end
    local force = kind == "make" or (kind == "toggle" and a == "held")
    P.ringAs(force, kind, unpack({ a, b, c, d, e }, 1, n))
end

--- One decision of the lock files: `kind` from the fixed list, plain fields. Never raises.
function T.note(kind, a, b, c, d, e)
    if not pcall(P.note, kind, a, b, c, d, e) then P.internal = P.internal + 1 end
end

function P.failInto(store, where, err, count)
    for _, fail in ipairs(store.fails) do
        if fail.w == where and fail.e == err then
            fail.n, fail.s = P.whole(fail.n) + (count or 1), P.session
            return
        end
    end
    -- Full, a new error takes the place of the one last seen longest ago.
    if #store.fails >= TRACE_FAIL_ROWS then
        store.failsDropped = P.whole(store.failsDropped) + 1
        local oldest = 1
        for i, fail in ipairs(store.fails) do
            if P.whole(fail.s) < P.whole(store.fails[oldest].s) then oldest = i end
        end
        table.remove(store.fails, oldest)
    end
    store.fails[#store.fails + 1] = { w = where, e = err, n = count or 1, s = P.session }
end

-- An error's words without the path the client puts before the file's name.
function P.failText(err)
    local plain = BBB.PlainValue(err)
    if plain == nil then return P.field(err) end
    if type(plain) ~= "string" then return P.field(plain) end
    plain = plain:gsub("^.-([%w_]+%.lua:%d+:)", "%1")
    return P.text(plain, TRACE_FAIL_BYTES)
end

function P.fail(where, err)
    if not P.live() then return end
    where = type(where) == "string" and P.text(where, 24) or P.field(where)
    err = P.failText(err)
    local store = P.reach(false)
    if store ~= nil then return P.failInto(store, where, err, 1) end
    for _, fail in ipairs(P.pendingFails) do
        if fail.w == where and fail.e == err then
            fail.n = fail.n + 1
            return
        end
    end
    if #P.pendingFails >= TRACE_FAIL_ROWS then table.remove(P.pendingFails, 1) end
    P.pendingFails[#P.pendingFails + 1] = { w = where, e = err, n = 1 }
end

--- An error a call site of the lock files swallowed in a pcall. Never raises.
function T.fail(where, err)
    if not pcall(P.fail, where, err) then P.internal = P.internal + 1 end
end

function P.rectInto(store, key, value)
    local count = 0
    for _ in pairs(store.rects) do count = count + 1 end
    if store.rects[key] == nil and count >= TRACE_RECT_ROWS then
        store.rectsDropped = P.whole(store.rectsDropped) + 1
        return
    end
    store.rects[key] = (tostring(P.session or 0) .. " " .. value):sub(1, TRACE_ROW_BYTES)
end

function P.rectText(frame)
    if type(frame) ~= "table" then return "none" end
    local cells
    local getRect = P.method(frame, "GetRect")
    if getRect ~= nil then
        local ok, left, bottom, width, height = pcall(getRect, frame)
        if ok then
            cells = { P.field(left), P.field(bottom), P.field(width), P.field(height) }
        else
            cells = { "?", "?", "?", "?" }
        end
    else
        cells = { "-", "-", "-", "-" }
    end
    for _, name in ipairs({ "GetEffectiveScale", "GetFrameLevel", "GetFrameStrata", "IsShown",
        "IsVisible" }) do
        cells[#cells + 1] = P.field(P.ask(P.method(frame, name), frame))
    end
    return table.concat(cells, " ")
end

function P.rect(tag, name, frame)
    if not P.live() then return end
    local key = P.field(tag):sub(1, 16) .. "/" .. P.field(name):sub(1, 24)
    local value = P.rectText(frame)
    local store = P.reach(false)
    if store ~= nil then return P.rectInto(store, key, value) end
    local count = 0
    for _ in pairs(P.pendingRects) do count = count + 1 end
    if P.pendingRects[key] ~= nil or count < TRACE_RECT_ROWS then P.pendingRects[key] = value end
end

--- One frame's rectangle, scale, level, strata and shown state, the latest kept under
--- `tag`/`name`. Never raises.
function T.rect(tag, name, frame)
    if not pcall(P.rect, tag, name, frame) then P.internal = P.internal + 1 end
end

function P.say(store, word)
    local held = #store.rows + #store.sorts
    local line
    if word == "off" or store.off == true then
        line = BBB.FormatLabel("ITEM_LOCK_TRACE_OFF", "Lock trace is off, with %d entries kept.",
            held)
    elseif not P.lockOn() then
        line = BBB.FormatLabel("ITEM_LOCK_TRACE_PAUSED",
            "Lock trace is paused while the item lock is off, with %d entries kept.", held)
    else
        line = BBB.FormatLabel("ITEM_LOCK_TRACE_ON",
            "Lock trace is on, with %d entries kept. It will record the next %d bag sorts.",
            held, P.whole(store.armed))
    end
    if type(BBB.Print) == "function" then pcall(BBB.Print, BBB, line) end
end

--- Whether the trace records now: shipped on, the lock and the character's trace switched on.
--- A caller asks it before work done only for the trace.
function T.recording()
    local ok, live = pcall(P.live)
    return ok and live == true
end

--- `/bbb lock trace` and `... on` (arm five more sort captures), `... off`, as the slash
--- handler hands the words: lower case, spaces removed. False for anything else.
function T.command(arg)
    if BBB.ITEM_LOCK_TRACE_ENABLED == false or P.lock() == nil then return false end
    local word = type(arg) == "string" and arg:match("^trace(%a*)$") or nil
    if word ~= "" and word ~= "on" and word ~= "off" then return false end
    local ok, said = pcall(function()
        P.inWorld = true
        local db = rawget(_G, "BootyBayBrokerCharDB")
        local held = type(db) == "table" and db.itemLockTrace or nil
        if type(held) == "table" and type(held.v) == "number" and held.v > TRACE_VERSION then
            local line = BBB.FormatLabel("ITEM_LOCK_TRACE_READ_ONLY",
                "The lock trace was saved by a newer version and stays as it is.")
            if type(BBB.Print) == "function" then pcall(BBB.Print, BBB, line) end
            return true
        end
        local store = P.open(true)
        if store == nil then return false end
        if P.opened ~= store then P.begin(store) end
        if word == "off" then
            store.off = true
        else
            if word == "on" then store.off = nil end
            store.armed = TRACE_SORT_CAPTURES
        end
        P.say(store, word)
        return true
    end)
    return ok and said == true
end

BBB.ItemLockTrace = T

-- ── Install ─────────────────────────────────────────────────────────────────

do
    local create = rawget(_G, "CreateFrame")
    if type(create) == "function" then
        local ok, frame = pcall(create, "Frame")
        if ok and P.method(frame, "SetScript") ~= nil and P.method(frame, "RegisterEvent") ~= nil then
            P.events = frame
            pcall(frame.SetScript, frame, "OnEvent", P.onEvent)
            -- Only an event the client does not deny (C_EventUtils.IsEventValid where it exists);
            -- an event it lacks only leaves its rows out.
            local function valid(event)
                local utils = rawget(_G, "C_EventUtils")
                local check = P.method(utils, "IsEventValid")
                if check == nil then return true end
                local asked, known = pcall(check, event)
                return not (asked and BBB.PlainValue(known) == false)
            end
            for event in pairs(P.ON) do
                if event ~= "UNIT_INVENTORY_CHANGED" and valid(event) then
                    pcall(frame.RegisterEvent, frame, event)
                end
            end
            if valid("UNIT_INVENTORY_CHANGED") then
                local unit = P.method(frame, "RegisterUnitEvent")
                if unit ~= nil then
                    pcall(unit, frame, "UNIT_INVENTORY_CHANGED", "player")
                else
                    pcall(frame.RegisterEvent, frame, "UNIT_INVENTORY_CHANGED")
                end
            end
        end
    end
    pcall(P.hookButton)
    pcall(Containers.onLockChange, P.changed)
    local hook = rawget(_G, "hooksecurefunc")
    local ns = rawget(_G, "C_Container")
    if type(hook) == "function" and type(ns) == "table" then
        if type(ns.SortBags) == "function" then
            pcall(hook, ns, "SortBags", function() pcall(P.onSort) end)
        end
        for _, name in ipairs({ "PickupContainerItem", "SplitContainerItem" }) do
            if type(ns[name]) == "function" then
                local kind = name == "SplitContainerItem" and "split" or "up"
                pcall(hook, ns, name, function(bag, slot, amount)
                    pcall(P.onPickup, kind, bag, slot, amount)
                end)
            end
        end
    end
    if type(hook) == "function" and type(rawget(_G, "BuybackItem")) == "function" then
        pcall(hook, "BuybackItem", function(index) pcall(P.onBuyback, index) end)
    end
end
