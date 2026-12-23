-- Hands the places where chests have been found (WoW Forever only) to the map addon behind
-- `BBB._satelliteCall`, which draws them on the world map and the minimap. A place is where a chest
-- was once found, never where one stands now. Every call to that addon is under a pcall.
local _, BBB = ...

local floor = math.floor
local type, rawget, pcall, ipairs, pairs = type, rawget, pcall, ipairs, pairs

local SOURCE = "bbb-chests"
-- A set is handed over at most `TRIES` times, `EVERY` seconds apart. `POINTS` (numbers in a set),
-- `SETS`, `MARKS` (in all) and `LABEL` (characters) are the map addon's own limits; a label may
-- hold no control byte and no "|".
local C = { FORMAT = 1, TRIES = 5, EVERY = 3, POINTS = 800, SETS = 200, MARKS = 4000, LABEL = 40,
    OPENS = { open = false, lockpicking = true } }
BBB.CHEST_MARKS_SOURCE = SOURCE

-- `pending`: sets the map addon has not taken yet. `turn` rises with every timer, so that one the
-- client cannot cancel finds itself out of date.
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

-- Whether `t` holds exactly `n` values.
local function only(t, n)
    local count = 0
    for _ in pairs(t) do count = count + 1 end
    return count == n
end

-- ── The data's format ───────────────────────────────────────────────────────

-- One kind, its places turned from ten-thousandths into map fractions, or nil where it breaks the
-- format.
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

-- The usable zones, by map id. A zone whose list has a hole or a stray key is left out, and so is a
-- kind past the map addon's limits. Nil where nothing is left.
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

-- Nil unless the map addon has both calls.
function F.calls()
    local get = rawget(BBB, "_satelliteCall")
    if not callable(get) then return nil end
    local ok, marks, stop = pcall(function() return get("Marks"), get("MarksStop") end)
    if not (ok and callable(marks) and callable(stop)) then return nil end
    return { marks = marks, stop = stop }
end

function F.deaf()
    local frame = S.frame
    if frame == nil then return end
    pcall(frame.UnregisterEvent, frame, "PLAYER_LOGIN")
    pcall(frame.SetScript, frame, "OnEvent", nil)
    S.frame = nil
end

-- Asked every time, because a realm can turn out to be Hardcore after login.
function F.here()
    local ok, here = pcall(BBB.FarmsOffered, BBB)
    return ok and here == true
end

function BBB:ChestMarksOffered() return S.offered == true and F.here() end

--- `fn` hears "offered" once (at once if that has passed) and "changed" whenever the marks are
--- handed over again.
function BBB:ChestMarksListen(fn)
    if not callable(fn) then return false end
    S.listeners[#S.listeners + 1] = fn
    if BBB:ChestMarksOffered() then pcall(fn, "offered") end
    return true
end

function F.notify(what)
    for _, fn in ipairs(S.listeners) do pcall(fn, what) end
end

--- Every kind once, those anyone can open first, then by name. `locked`: it takes lockpicking.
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

-- The same name can be an open kind and a locked one.
function F.key(name, locked) return (locked and "locked:" or "open:") .. name end

-- Only a stored true hides a kind.
function F.hidden(hidden, name, locked) return hidden[F.key(name, locked == true)] == true end

-- The marks are on until switched off, the locked kinds off until switched on. A key without a
-- prefix hides both kinds of that name and is stored again as two. An unreadable profile shows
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

-- The sets to show now; nil while the marks or Farms are off or withheld.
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

--- Map fractions as x1, y1, x2, y2 and so on, in a new table; nil while the marks are off.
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

--- False once the player hid this kind by itself.
function BBB:ChestKindShown(name, locked)
    name = plain(name)
    if type(name) ~= "string" then return true end
    local _, _, hidden = F.switches()
    return not F.hidden(hidden, name, locked)
end

--- Counts only kinds the data still holds.
function BBB:ChestKindsHidden()
    for _, kind in ipairs(self:ChestMarkKinds()) do
        if not self:ChestKindShown(kind.name, kind.locked) then return true end
    end
    return false
end

--- Hides or shows one kind and hands the marks over again. Answers whether it was set.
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

function F.disarm()
    local handle = S.timer
    S.timer, S.turn = nil, S.turn + 1
    if handle ~= nil then pcall(F.cancel, handle) end
end

-- Keeps one timer at most. Some clients answer no handle, so only a table or userdata counts as
-- one.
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

-- The map addon answers false before its own login, so what it refuses is tried again.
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

--- Stops the sets handed over earlier, then hands over those wanted now. Answers whether the marks
--- are offered.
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

-- Uses the desktop app's copy of the places where one is in use (FarmDocuments.lua), else the
-- shipped file, and none where that reader fails.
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

-- Farms was off at login, so the data is read now. Answers whether it was.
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
            -- Farms is off: leave the data unread until it is switched on, but keep the marks
            -- offered, or their switch would be missing.
            S.waiting, S.offered = { data = data, calls = calls }, true
            pcall(docs.chestsWaiting)
        else
            F.take(data, calls)
        end
    elseif type(docs) == "table" and callable(docs.chestsInUse) then
        -- Not a client that shows chests: let a delivered copy go.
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

-- Hands the marks over again when Farms is switched, and when a ruleset reset may have made the
-- realm Hardcore.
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
