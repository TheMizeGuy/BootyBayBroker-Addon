-- ChestMarks.lua — WoW Forever only: the places where chests have been found, handed to the
-- map addon FarmRoute.lua reaches (BBB._satelliteCall) to draw as marks on the world map and
-- the minimap. The places are BBB._chestData (ChestData_Camelot.lua), or the copy the desktop
-- app delivers where FarmDocuments.lua puts it in its place, taken and checked at
-- PLAYER_LOGIN, when the offer is read: a place in the data and that addon answering Marks
-- and MarksStop. Offered and switched on (Preferences.lua's "chests"), every zone's kinds
-- go over as one set a zone and kind under the kind's name, the kinds that take lockpicking
-- only with the second switch ("chests.locked"), and none while Farms is off (Farms.lua's
-- BBB:FarmsOn). A set not taken is handed again a few times, seconds apart, on one timer; a
-- switch that moves stops the source's sets and hands over what the two now ask for. A place
-- is where a chest has been found, never where one stands. A kind the player hid by itself
-- (the world map's chest menu, ChestMapButton.lua) is left out wherever it stands. With Farms
-- off at login nothing is read until it is switched on. The file draws and prints nothing,
-- and every call to that addon is under a pcall.
local _, BBB = ...

local floor = math.floor
local type, rawget, pcall, ipairs, pairs = type, rawget, pcall, ipairs, pairs

local SOURCE = "bbb-chests"
-- A set is handed over TRIES times at most, EVERY seconds apart. The map addon takes POINTS
-- numbers a set, SETS sets and MARKS marks a source, and a label of 1 to LABEL characters of
-- UTF-8, four bytes each at most, with no control byte and no "|".
local C = { FORMAT = 1, TRIES = 5, EVERY = 3, POINTS = 800, SETS = 200, MARKS = 4000, LABEL = 40,
    OPENS = { open = false, lockpicking = true } }
BBB.CHEST_MARKS_SOURCE = SOURCE

-- The file's private state: the checked zones, the offer, the two calls, the sets not yet
-- taken and the tries made at them, whether any was handed since the last stop, the timer
-- and the turn a timer the client cannot cancel was armed in.
local S = { zones = nil, offered = false, loggedIn = false, calls = nil, pending = nil,
    tries = 0, handed = false, timer = nil, turn = 0, frame = nil, listeners = {} }
local F = {}

local function callable(v) return type(v) == "function" end

local function plain(v) return BBB.PlainValue(v) end

local function whole(v, lo, hi)
    return type(v) == "number" and v == v and v == floor(v) and v >= lo and v <= hi
end

local function global(name)
    local v = rawget(_G, name)
    return callable(v) and v or nil
end

local function member(space, name)
    local t = rawget(_G, space)
    local v = type(t) == "table" and rawget(t, name) or nil
    return callable(v) and v or nil
end

-- Whether table `t` holds `n` values and no other.
local function only(t, n)
    local count = 0
    for _ in pairs(t) do count = count + 1 end
    return count == n
end

-- ── The data's format ───────────────────────────────────────────────────────

-- One kind as the data ships it, its places as the map fractions the map addon takes, or
-- nil: a kind that breaks the format is left out.
function F.kind(raw)
    raw = plain(raw)
    if type(raw) ~= "table" then return nil end
    local name, opens, places = plain(raw.name), plain(raw.opens), plain(raw.places)
    if type(name) ~= "string" or #name > 4 * C.LABEL or name:find("[%z\1-\31\127|]") then return nil end
    local chars = select(2, name:gsub("[^\128-\191]", ""))
    if chars < 1 or chars > C.LABEL then return nil end
    if type(opens) ~= "string" or C.OPENS[opens] == nil or type(places) ~= "table" then return nil end
    local count = #places
    if count < 2 or count % 2 ~= 0 or count > C.POINTS or not only(places, count) then return nil end
    local points = {}
    for i = 1, count do
        local v = plain(places[i])
        if not whole(v, 0, 10000) then return nil end
        points[i] = v / 10000
    end
    return { name = name, locked = C.OPENS[opens], points = points, marks = count / 2 }
end

-- The data's zones in ascending order of their map, each { uiMap, kinds } with its kinds in
-- the data's order and each name once; nil when nothing in it can be offered. A zone whose
-- list has a hole or a stray key is left out, and so is a kind past what one source may hold.
function F.check(data)
    data = plain(data)
    if type(data) ~= "table" or plain(data.format) ~= C.FORMAT then return nil end
    local raw = plain(data.zones)
    if type(raw) ~= "table" then return nil end
    local maps = {}
    for uiMap in pairs(raw) do
        uiMap = plain(uiMap)
        if whole(uiMap, 1, 2 ^ 31 - 1) then maps[#maps + 1] = uiMap end
    end
    table.sort(maps)
    local zones, sets, marks = {}, 0, 0
    for _, uiMap in ipairs(maps) do
        local list = plain(raw[uiMap])
        local kinds, names, read = {}, {}, 0
        for i, entry in ipairs(type(list) == "table" and list or {}) do
            read = i
            local kind = F.kind(entry)
            if kind and not names[kind.name] and sets < C.SETS and marks + kind.marks <= C.MARKS then
                names[kind.name] = true
                sets, marks = sets + 1, marks + kind.marks
                kinds[#kinds + 1] = kind
            end
        end
        if #kinds > 0 and only(list, read) then
            zones[#zones + 1] = { uiMap = uiMap, kinds = kinds }
        else
            for _, kind in ipairs(kinds) do sets, marks = sets - 1, marks - kind.marks end
        end
    end
    return #zones > 0 and zones or nil
end

-- ── The offer ───────────────────────────────────────────────────────────────

-- The map addon's two mark calls, read once at PLAYER_LOGIN; nil unless both are functions.
function F.calls()
    local get = rawget(BBB, "_satelliteCall")
    if not callable(get) then return nil end
    local ok, marks, stop = pcall(function() return get("Marks"), get("MarksStop") end)
    if not (ok and callable(marks) and callable(stop)) then return nil end
    return { marks = marks, stop = stop }
end

-- Past PLAYER_LOGIN the frame hears nothing, offered or not.
function F.deaf()
    local frame = S.frame
    if frame == nil then return end
    pcall(frame.UnregisterEvent, frame, "PLAYER_LOGIN")
    pcall(frame.SetScript, frame, "OnEvent", nil)
    S.frame = nil
end

-- The page's own test (Farms.lua's BBB:FarmsOffered) as it answers now: a Hardcore reading after
-- login takes the marks down.
function F.here()
    local ok, here = pcall(BBB.FarmsOffered, BBB)
    return ok and here == true
end

--- Whether the chest marks are offered here: WoW Forever off its Hardcore ruleset as it reads
--- now, a place in the data and, at PLAYER_LOGIN, the map addon answering its two mark calls.
function BBB:ChestMarksOffered() return S.offered == true and F.here() end

--- `fn(what)` hears "offered" once at PLAYER_LOGIN where the marks are offered (at once where
--- that has passed) and "changed" each time the switches are handed over again.
function BBB:ChestMarksListen(fn)
    if not callable(fn) then return false end
    S.listeners[#S.listeners + 1] = fn
    if BBB:ChestMarksOffered() then pcall(fn, "offered") end
    return true
end

function F.notify(what)
    for _, fn in ipairs(S.listeners) do pcall(fn, what) end
end

--- Every kind the data holds, each once: { name, locked } (locked: it takes lockpicking),
--- the kinds anyone opens first, each family by name. An empty list while nothing is offered.
function BBB:ChestMarkKinds()
    local out, seen = {}, {}
    if not BBB:ChestMarksOffered() then return out end
    for _, zone in ipairs(S.zones or {}) do
        for _, kind in ipairs(zone.kinds) do
            local key = (kind.locked and "1" or "0") .. kind.name
            if not seen[key] then
                seen[key] = true
                out[#out + 1] = { name = kind.name, locked = kind.locked }
            end
        end
    end
    table.sort(out, function(a, b)
        if a.locked ~= b.locked then return not a.locked end
        return a.name < b.name
    end)
    return out
end

-- ── The hand-over ───────────────────────────────────────────────────────────

-- A hidden kind's key: how it opens and its name, so a name that is both is two kinds.
function F.key(name, locked) return (locked and "locked:" or "open:") .. name end

-- The one test of a hidden kind: its key holding true. Any other value shows it.
function F.hidden(hidden, name, locked) return hidden[F.key(name, locked == true)] == true end

-- The two switches as the profile holds them, the marks on until switched off, the locked
-- kinds off until switched on, and the kinds hidden one by one (F.key). A key of a bare name
-- is that name's kinds both ways, and is stored so. A profile that cannot be read shows
-- nothing.
function F.switches()
    local ok, t = pcall(BBB.ProfileTable, BBB, "chests")
    if not (ok and type(t) == "table") then return false, false, {} end
    local hidden = type(t.hidden) == "table" and t.hidden or {}
    local bare = {}
    for key in pairs(hidden) do
        if type(key) == "string" and not (key:find("^open:") or key:find("^locked:")) then bare[#bare + 1] = key end
    end
    for _, name in ipairs(bare) do
        hidden[name], hidden[F.key(name, false)], hidden[F.key(name, true)] = nil, true, true
    end
    return t.marks ~= false, t.locked and true or false, hidden
end

-- The sets the switches ask for now, each { uiMap, kind }; nil with the marks or Farms off,
-- where the farm off list takes the page down (BBB:FarmsWithheld) or the page's own test says no.
function F.wanted()
    if not F.here() then return nil end
    local marks, locked, hidden = F.switches()
    if not marks then return nil end
    local ok, farms = pcall(BBB.FarmsOn, BBB)
    if ok and farms == false then return nil end
    local okWithheld, withheld = pcall(BBB.FarmsWithheld, BBB)
    if okWithheld and withheld == true then return nil end
    local list = {}
    for _, zone in ipairs(S.zones or {}) do
        for _, kind in ipairs(zone.kinds) do
            if (locked or not kind.locked) and not F.hidden(hidden, kind.name, kind.locked) then
                list[#list + 1] = { uiMap = zone.uiMap, kind = kind }
            end
        end
    end
    return list
end

--- The places of zone `uiMap` of the kinds the map shows now, as map fractions x1, y1, x2,
--- y2 and on; nil while the marks are off or not offered. A copy.
function BBB:ChestPlacesShown(uiMap)
    if not S.offered then return nil end
    local wanted = F.wanted()
    if wanted == nil then return nil end
    local out = {}
    for _, set in ipairs(wanted) do
        if set.uiMap == uiMap then
            for _, v in ipairs(set.kind.points) do out[#out + 1] = v end
        end
    end
    return out
end

--- Whether kind `name` (`locked`: the one that takes lockpicking) is shown where its family
--- is: false once the player hid it by itself.
function BBB:ChestKindShown(name, locked)
    name = plain(name)
    if type(name) ~= "string" then return true end
    local _, _, hidden = F.switches()
    return not F.hidden(hidden, name, locked)
end

--- Whether any kind offered now is hidden by itself: a stored kind the data no longer holds,
--- or a stored value that is not true, leaves the switches at their defaults.
function BBB:ChestKindsHidden()
    for _, kind in ipairs(self:ChestMarkKinds()) do
        if not self:ChestKindShown(kind.name, kind.locked) then return true end
    end
    return false
end

--- Show or hide kind `name` (`locked` as above) by itself, in the profile's "chests" section
--- the Settings page's two switches share, and hand the marks over again at once. Answers
--- whether it was set.
function BBB:SetChestKindShown(name, shown, locked)
    if not BBB:ChestMarksOffered() or type(name) ~= "string" then return false end
    locked = locked == true
    local known = false
    for _, kind in ipairs(self:ChestMarkKinds()) do
        if kind.name == name and kind.locked == locked then known = true end
    end
    local _, _, hidden = F.switches()
    local ok, t = pcall(self.ProfileTable, self, "chests")
    -- A kind the data no longer holds may be shown again, never hidden.
    if not (ok and type(t) == "table") or not (known or shown) then return false end
    hidden[F.key(name, locked)] = (not shown) and true or nil
    t.hidden = next(hidden) ~= nil and hidden or nil
    self:ChestMarksRefresh()
    if callable(self.PreferenceChanged) then pcall(self.PreferenceChanged, self, "chests") end
    return true
end

function F.cancel(handle) handle:Cancel() end

-- Whatever timer stands is cancelled, and one the client cannot cancel finds its turn gone.
function F.disarm()
    local handle = S.timer
    S.timer, S.turn = nil, S.turn + 1
    if handle ~= nil then pcall(F.cancel, handle) end
end

-- One timer at most. A handle is a table or userdata; anything else armed nothing. Answers
-- whether a timer stands.
function F.arm(delay)
    F.disarm()
    local turn = S.turn
    local function fire()
        if turn ~= S.turn then return end
        S.timer = nil
        F.round()
    end
    local newTimer = member("C_Timer", "NewTimer")
    if newTimer then
        local ok, handle = pcall(newTimer, delay, fire)
        local kind = ok and type(handle)
        if kind == "table" or kind == "userdata" then
            S.timer = handle
            return true
        end
    end
    local after = member("C_Timer", "After")
    if after == nil then return false end
    return (pcall(after, delay, fire))
end

-- One try at every set not yet taken: the map addon answers false before its own login,
-- so what it would not take is tried again EVERY seconds on, TRIES times in all, then left.
function F.round()
    S.tries = S.tries + 1
    local left = {}
    for _, set in ipairs(S.pending or {}) do
        local ok, taken = pcall(S.calls.marks, set.uiMap, set.kind.points, SOURCE, set.kind.name)
        if not (ok and plain(taken) == true) then left[#left + 1] = set end
    end
    S.pending = left
    if #left == 0 or S.tries >= C.TRIES or not F.arm(C.EVERY) then S.pending = nil end
end

--- The marks as the two switches stand now: the source's sets are stopped where any was
--- handed, and with the marks on every set asked for is handed over. Answers whether the
--- marks are offered (BBB:ChestMarksOffered).
function BBB:ChestMarksRefresh()
    if not S.offered then return false end
    F.disarm()
    if S.handed then pcall(S.calls.stop, SOURCE) end
    S.handed, S.tries = false, 0
    S.pending = F.wanted()
    if S.pending ~= nil and #S.pending > 0 then
        S.handed = true
        F.round()
    else
        S.pending = nil
    end
    F.notify("changed")
    return BBB:ChestMarksOffered()
end

-- The copy the desktop app delivered where it stands in the file's place, read only where that
-- addon takes marks, less the off list's kinds (FarmDocuments.lua); the file's as before where
-- that reader is absent, none where it fails. Then checked, and the offer made.
function F.take(data, calls)
    local docs = rawget(BBB, "FarmDocuments")
    if type(docs) == "table" and callable(docs.chestsInUse) then
        local okUse, chosen = pcall(docs.chestsInUse, data, calls ~= nil)
        data = okUse and chosen or nil
    end
    local read, zones = pcall(F.check, data)
    local okWithheld, withheld = pcall(BBB.FarmsWithheld, BBB)
    S.zones = read and zones or nil
    S.calls = S.zones and not (okWithheld and withheld == true) and calls or nil
    S.offered = S.calls ~= nil
end

-- Farms switched on after a login that found it off: what that login left unread is read now,
-- once. Answers whether it was.
function F.wake()
    local waiting = S.waiting
    local ok, on = pcall(BBB.FarmsOn, BBB)
    if waiting == nil or (ok and on == false) then return false end
    S.waiting = nil
    F.take(waiting.data, waiting.calls)
    return true
end

function F.login()
    if S.loggedIn then return end
    S.loggedIn = true
    local data = rawget(BBB, "_chestData")
    BBB._chestData = nil
    local docs = rawget(BBB, "FarmDocuments")
    -- The page's own test (Farms.lua's BBB:FarmsOffered): WoW Forever, not its Hardcore ruleset.
    local ok, here = pcall(BBB.FarmsOffered, BBB)
    if ok and here == true then
        local calls = F.calls()
        local okOn, on = pcall(BBB.FarmsOn, BBB)
        local okWithheld, withheld = pcall(BBB.FarmsWithheld, BBB)
        local okPending, pending = false, false
        if calls ~= nil and okOn and on == false and not (okWithheld and withheld == true)
            and type(docs) == "table" and callable(docs.chestsPending) then
            okPending, pending = pcall(docs.chestsPending, data)
        end
        if okPending and pending == true then
            -- Farms off with a place that may stand: nothing is read until it is switched on, the
            -- marks offered meanwhile, so the switch that brings them is offered.
            S.waiting, S.offered = { data = data, calls = calls }, true
            pcall(docs.chestsWaiting)
        else
            -- Nothing that could stand waits: what cannot is settled now, as with Farms on.
            F.take(data, calls)
        end
    elseif type(docs) == "table" and callable(docs.chestsInUse) then
        -- Off the client that may use one: a delivered text is settled and let go.
        pcall(docs.chestsInUse, data, false)
    end
    F.deaf()
    if not S.offered then return end
    BBB:ChestMarksRefresh()
    F.notify("offered")
end

function F.event(_, event)
    if event == "PLAYER_LOGIN" then F.login() end
end

-- Farms switched either way hands the marks over again: none while it is off; and so does the
-- page's own test answering otherwise at a ruleset reset: none on the Hardcore ruleset.
if callable(BBB.OnPreferenceChanged) then
    BBB:OnPreferenceChanged(function(id)
        if id ~= "farms" then return end
        local woke = F.wake()
        BBB:ChestMarksRefresh()
        if woke and S.offered then F.notify("offered") end
    end)
end
if callable(BBB.FarmsListen) then
    BBB:FarmsListen(function(reason)
        if reason == "ruleset" then BBB:ChestMarksRefresh() end
    end)
end

do
    local create = global("CreateFrame")
    local ok, frame = false, nil
    if create then ok, frame = pcall(create, "Frame") end
    if ok and type(frame) == "table" and callable(frame.SetScript) and callable(frame.RegisterEvent) then
        S.frame = frame
        frame:SetScript("OnEvent", F.event)
        pcall(frame.RegisterEvent, frame, "PLAYER_LOGIN")
    end
end
