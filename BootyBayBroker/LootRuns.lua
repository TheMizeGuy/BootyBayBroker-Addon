-- LootRuns.lua — the farming runs this character finished. LootSession.lua files a session here as it
-- ends (a Reset, or a login more than half an hour after the character was left), with its time, its
-- items at that moment's prices, its coin, the zone most of it was looted in and, where nearly all of it
-- came from there, that zone's map; the loot window (UI/LootSessionFrame.lua) lists them, and
-- BBB:LootRuns hands them to any other page. A run's worth never moves with later prices. Kept in this
-- character's own file alone, never uploaded, the oldest going first. Retail and WoW Forever only:
-- `_Mainline.toc` alone lists this file. It reads no price.

local _, BBB = ...

local shared = BBB._lootSessionShared
if type(shared) ~= "table" then return end

-- The SavedVariables budget reads both off this declaration.
local LOOT_RUNS_MAX = 20
local LOOT_RUNS_ZONE_BYTES = 80

local R = { LEAST_SECONDS = 600, MAX_WHOLE = 2 ^ 31 - 1, MAX_COPPER = 2 ^ 53 - 1, MAX_MAP = 65535 }

function R.whole(value, lo, hi)
    value = tonumber(value)
    if value == nil or value ~= value or value < lo or value > hi or value ~= math.floor(value) then
        return nil
    end
    return value
end

-- ── The store: one line of text a run, the newest last ──────────────────────

function R.store(create)
    if type(BBB.CharacterDb) ~= "function" then return nil end
    local ok, db = pcall(BBB.CharacterDb, create)
    if not ok or type(db) ~= "table" then return nil end
    local store = rawget(db, "lootRuns")
    if store == nil then
        if not create then return nil end
        store = { v = 1, rows = {} }
        db.lootRuns = store
    end
    -- One this build did not write is never written over.
    if type(store) ~= "table" or rawget(store, "v") ~= 1 or type(store.rows) ~= "table" then return nil end
    return store
end

function R.spell(run)
    local zone = type(run.zone) == "string" and run.zone:gsub("%c", "") or ""
    if #zone > LOOT_RUNS_ZONE_BYTES then zone = "" end
    return ("%.0f;%.0f;%.0f;%.0f;%.0f;%s;%s"):format(run.at, run.seconds, run.items, run.market, run.coin,
        run.map ~= nil and ("%.0f"):format(run.map) or "", zone)
end

-- A stored line as a run, or nil where it reads as none. Its `id` is the line itself.
function R.parse(row)
    if type(row) ~= "string" then return nil end
    local at, seconds, items, market, coin, map, zone = row:match("^(%d+);(%d+);(%d+);(%d+);(%d+);(%d*);(.*)$")
    at, seconds = R.whole(at, 1, R.MAX_WHOLE), R.whole(seconds, 1, R.MAX_WHOLE)
    items, market, coin = R.whole(items, 0, R.MAX_COPPER), R.whole(market, 0, R.MAX_COPPER), R.whole(coin, 0, R.MAX_COPPER)
    if at == nil or seconds == nil or items == nil or market == nil or coin == nil then return nil end
    return { id = row, at = at, seconds = seconds, items = items, market = market, coin = coin,
        rate = math.floor((items + coin) * 3600 / seconds), map = R.whole(map, 1, R.MAX_MAP),
        zone = zone ~= "" and zone or nil }
end

-- ── What the session files, and what the window asks ────────────────────────

-- `run` kept, a session of ten active minutes or more that brought something: its id, or nil; and the
-- line that made room for it, where one had to.
function shared.fileRun(run)
    local at, seconds = R.whole(run.at, 1, R.MAX_WHOLE), R.whole(run.seconds, R.LEAST_SECONDS, R.MAX_WHOLE)
    local items, coin = R.whole(run.items, 0, R.MAX_COPPER), R.whole(run.coin, 0, R.MAX_COPPER)
    if at == nil or seconds == nil or items == nil or coin == nil or items + coin <= 0 then return nil end
    local market = R.whole(run.market, 0, R.MAX_COPPER) or items
    local store = R.store(true)
    if store == nil then return nil end
    local row = R.spell({ at = at, seconds = seconds, items = items, market = market, coin = coin,
        map = R.whole(run.map, 1, R.MAX_MAP), zone = run.zone })
    local rows = store.rows
    rows[#rows + 1] = row
    local out
    while #rows > LOOT_RUNS_MAX do out = table.remove(rows, 1) end
    return row, out
end

-- The run `id` names let go, and `out`, the line that made room for it, the oldest again. Answers
-- whether one was.
function shared.dropRun(id, out)
    local store = R.store(false)
    for i = store ~= nil and #store.rows or 0, 1, -1 do
        if store.rows[i] == id then
            table.remove(store.rows, i)
            if out ~= nil then table.insert(store.rows, 1, out) end
            return true
        end
    end
    return false
end

-- Up to `most` runs, those from the zone the player stands in first, the newest first in each part.
function shared.runs(most)
    local zone = shared.here()
    local first, rest = {}, {}
    for _, run in ipairs(BBB:LootRuns()) do
        local into = zone ~= nil and run.zone == zone and first or rest
        into[#into + 1] = run
    end
    for _, run in ipairs(rest) do first[#first + 1] = run end
    for i = #first, most + 1, -1 do first[i] = nil end
    return first
end

--- The runs this character finished, the newest first, or those on `map` (a uiMap id) alone:
--- `{ at, seconds, items, market, coin, rate, map, zone }`, `at` when it ended, `seconds` its active time,
--- `items` in copper at the prices of that moment as the loot window counts them, `market` where market
--- value leads, `coin`, `rate` the window's items and coin an active hour, `zone` where most of it was looted
--- and `map` that zone's where nearly all of it came from there (each nil where the client named none).
function BBB:LootRuns(map)
    local store = R.store(false)
    local out = {}
    for i = store ~= nil and #store.rows or 0, 1, -1 do
        local run = R.parse(store.rows[i])
        if run ~= nil and (map == nil or run.map == map) then out[#out + 1] = run end
    end
    return out
end
