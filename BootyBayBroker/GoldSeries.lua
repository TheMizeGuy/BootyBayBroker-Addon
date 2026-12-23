-- Each character's gold balance over time, and its item value on Retail and WoW Forever. Kept on
-- this computer whatever the player shares, and never uploaded.

local _, BBB = ...

-- `AppData.lua` loads after this file, so read these at call time through `BBB.StoredBound`. An
-- override may lower a window, never raise it past the ceilings below.

-- In buckets. The widest range reads only 30 days, but a shorter daily window would delete days
-- players already have stored.
BBB.GOLD_SERIES_HOURLY_MAX = BBB.GOLD_SERIES_HOURLY_MAX or 168
BBB.GOLD_SERIES_DAILY_MAX = BBB.GOLD_SERIES_DAILY_MAX or 90

-- Nineteen characters of 258 buckets stay under the limit of 5,000 values on a stored table that
-- holds money. The least recently written goes first.
BBB.GOLD_SERIES_MAX_CHARACTERS = BBB.GOLD_SERIES_MAX_CHARACTERS or 19

-- File-local: a ceiling published on `BBB` could be raised from `AppData.lua`.
local MAX_HOURLY_CELLS = 168
local MAX_DAILY_CELLS = 90
local MAX_SERIES_CHARACTERS = 19

-- The most cells one character can store.
BBB.GOLD_SERIES_MAX_POINTS = MAX_HOURLY_CELLS + MAX_DAILY_CELLS

-- A cell is its bucket's closing balance: gold plus mail, or gold alone with the mail-unknown flag.
-- The gap marks a bucket nobody observed.
BBB.GOLD_SERIES_GAP = -1
BBB.GOLD_FLAG_MAIL_UNKNOWN = 1

-- In order: no bank reading ever taken, no whole mailbox reading, an item with no price, a sample
-- taken because prices moved.
BBB.VALUE_FLAG_NO_BANK = 1
BBB.VALUE_FLAG_NO_MAIL = 2
BBB.VALUE_FLAG_UNPRICED = 4
BBB.VALUE_FLAG_REPRICED = 8
local VALUE_FLAG_ALL = 15

local GAP = -1
local FLAG_MAIL_UNKNOWN = 1

local HOUR_SECONDS = 60 * 60
local DAY_SECONDS = 24 * HOUR_SECONDS

-- A list, since the order of `pairs` is not fixed.
local SCALES = {
    {
        name = "hour", seconds = HOUR_SECONDS,
        values = "hourly", flags = "hFlags", last = "lastHour",
        cap = "GOLD_SERIES_HOURLY_MAX", shippedCap = MAX_HOURLY_CELLS,
        ceiling = MAX_HOURLY_CELLS,
    },
    {
        name = "day", seconds = DAY_SECONDS,
        values = "daily", flags = "dFlags", last = "lastDay",
        cap = "GOLD_SERIES_DAILY_MAX", shippedCap = MAX_DAILY_CELLS,
        ceiling = MAX_DAILY_CELLS,
        -- A day is the player's local day, so `index * seconds` is formatted in UTC ("!") to name
        -- its date.
        localDay = true,
    },
}

local SCALE_BY_NAME = {}
for _, scale in ipairs(SCALES) do SCALE_BY_NAME[scale.name] = scale end

-- Each is the newest `buckets` cells of one scale, never more than that scale's window holds.
local RANGES = {
    { id = "1d", scale = "hour", buckets = 24 },
    { id = "3d", scale = "hour", buckets = 72 },
    { id = "7d", scale = "hour", buckets = 168 },
    { id = "30d", scale = "day", buckets = 30 },
}

-- The client's offset from UTC at `at`; 0 where it cannot say, or past the 14 hours no real zone
-- exceeds.
local MAX_UTC_OFFSET = 14 * HOUR_SECONDS

local function wallDifference(wall, utc)
    local days = wall.yday - utc.yday
    if wall.year ~= utc.year then days = (wall.year > utc.year) and 1 or -1 end
    return days * DAY_SECONDS + (wall.hour - utc.hour) * HOUR_SECONDS
        + (wall.min - utc.min) * 60 + (wall.sec - utc.sec)
end

local function readOffset(at)
    local date = rawget(_G, "date")
    if type(date) ~= "function" then return 0 end
    local okLocal, wall = pcall(date, "*t", at)
    local okUtc, utc = pcall(date, "!*t", at)
    if not okLocal or not okUtc or type(wall) ~= "table" or type(utc) ~= "table" then
        return 0
    end
    local ok, offset = pcall(wallDifference, wall, utc)
    if not ok or type(offset) ~= "number" or offset ~= offset
        or offset > MAX_UTC_OFFSET or offset < -MAX_UTC_OFFSET then
        return 0
    end
    return offset
end

-- Caches offsets as runs of quarter-hours. Every zone changes its clock on a quarter-hour of UTC
-- and none changes twice within `OFFSET_REACH`, so two equal readings that far apart hold for all
-- between them. Saves a repaint two date tables for each of hundreds of stamps.
local OFFSET_QUARTER = 900
local OFFSET_REACH = 3 * 24 * 4
local OFFSET_RUNS = 4
local offsetRuns = { next = 1 }

local function utcOffset(at)
    local q = math.floor(at / OFFSET_QUARTER)
    for i = 1, OFFSET_RUNS do
        local run = offsetRuns[i]
        if run ~= nil and q >= run.lo and q <= run.hi then return run.offset end
    end
    local offset = readOffset(at)
    local lo, hi = q, q
    if readOffset((q - OFFSET_REACH) * OFFSET_QUARTER) == offset then lo = q - OFFSET_REACH end
    if readOffset((q + OFFSET_REACH) * OFFSET_QUARTER) == offset then hi = q + OFFSET_REACH end
    local slot = offsetRuns.next
    offsetRuns[slot] = { lo = lo, hi = hi, offset = offset }
    offsetRuns.next = slot % OFFSET_RUNS + 1
    return offset
end

-- The offset is taken at the reading's own instant, so the day's boundary moves with daylight
-- saving.
local function bucketIndex(scale, at)
    if scale.localDay then
        return math.floor((at + utcOffset(at)) / scale.seconds)
    end
    return math.floor(at / scale.seconds)
end

-- The ledger's daily net uses this too, so both file an instant on the same day.
function BBB.LocalDayIndex(at)
    if type(at) ~= "number" or at ~= at or at == math.huge or at == -math.huge then
        return nil
    end
    return bucketIndex(SCALE_BY_NAME.day, at)
end

--- The player's local block of `seconds` (86400 a day, 21600 a quarter day).
function BBB.LocalBlockIndex(at, seconds)
    if type(at) ~= "number" or at ~= at or at == math.huge or at == -math.huge then
        return nil
    end
    if type(seconds) ~= "number" or seconds ~= seconds or seconds <= 0
        or seconds == math.huge then
        return nil
    end
    return math.floor((at + utcOffset(at)) / seconds)
end

-- ── Validity ────────────────────────────────────────────────────────────────

local function validCopper(n)
    return type(n) == "number" and n == n and n >= 0 and n < 2 ^ 53
        and n == math.floor(n)
end

-- 0 is a client that answered nothing.
local function validIndex(n)
    return type(n) == "number" and n == n and n > 0 and n < math.huge
        and n == math.floor(n)
end

-- At least one bucket: a window of none would stop recording.
local function capFor(scale)
    local cap = math.floor(BBB.StoredBound(BBB[scale.cap], scale.shippedCap))
    if cap < 1 then cap = scale.shippedCap end
    if cap > scale.ceiling then cap = scale.ceiling end
    return cap
end

local function characterCap()
    local cap = math.floor(BBB.StoredBound(BBB.GOLD_SERIES_MAX_CHARACTERS,
        MAX_SERIES_CHARACTERS))
    if cap < 1 then cap = MAX_SERIES_CHARACTERS end
    if cap > MAX_SERIES_CHARACTERS then cap = MAX_SERIES_CHARACTERS end
    return cap
end

-- ── The store ───────────────────────────────────────────────────────────────

-- Creates nothing, so drawing a graph never writes. Checks every table on the way, since `pairs` on
-- a corrupt store would raise in a frame's `OnShow`.
local function peekStore(field)
    local db = BBB.CharacterDb()
    if not db then return nil end
    local store = db[field]
    if type(store) ~= "table" then return nil end
    if type(store.chars) ~= "table" then return nil end
    return store
end

local function seriesStore(field)
    local db = BBB.CharacterDb(true)
    local store = db[field]
    if type(store) ~= "table" then
        store = {}
        db[field] = store
    end
    if type(store.chars) ~= "table" then store.chars = {} end
    return store
end

-- ── The buckets ─────────────────────────────────────────────────────────────

local function trimFront(list, cap)
    local excess = #list - cap
    if excess <= 0 then return end
    for i = 1, cap do list[i] = list[i + excess] end
    for i = #list, cap + 1, -1 do list[i] = nil end
end

local function writeCell(entry, scale, index, value, flag)
    local values = entry[scale.values]
    local flags = entry[scale.flags]
    local last = entry[scale.last]
    local cap = capFor(scale)
    -- A cell's index follows from `last` and the array's length, so arrays that disagree cannot be
    -- extended: start over.
    if type(values) ~= "table" or type(flags) ~= "table" or #values == 0
            or #flags ~= #values or not validIndex(last) then
        entry[scale.values] = { value }
        entry[scale.flags] = { flag }
        entry[scale.last] = index
        return
    end
    if index == last then
        -- A cell is the closing balance, so a later reading replaces it.
        values[#values] = value
        flags[#flags] = flag
        return
    end
    -- The clock went backwards. The cells must stay in order, so refuse.
    if index < last then return end
    local gap = index - last
    if gap >= cap then
        -- Every stored cell is older than the window, so one cell says as much as a window of gaps.
        entry[scale.values] = { value }
        entry[scale.flags] = { flag }
        entry[scale.last] = index
        return
    end
    for _ = 1, gap - 1 do
        values[#values + 1] = GAP
        flags[#flags + 1] = 0
    end
    values[#values + 1] = value
    flags[#flags + 1] = flag
    entry[scale.last] = index
    trimFront(values, cap)
    trimFront(flags, cap)
end

local function readFlag(flags, j)
    if type(flags) ~= "table" then return 0 end
    local flag = tonumber(flags[j])
    if not flag or flag ~= flag or flag < 0 or flag >= math.huge then return 0 end
    return math.floor(flag)
end

local function pointsFor(entry, scale)
    local values = entry and entry[scale.values]
    local last = entry and entry[scale.last]
    if type(values) ~= "table" or not validIndex(last) then return nil end
    local n = #values
    -- The store may hold more cells than the window.
    local first = math.max(1, n - capFor(scale) + 1)
    local points = {}
    for j = first, n do
        local value = values[j]
        if validCopper(value) then
            points[#points + 1] = { index = last - (n - j), value = value }
        end
    end
    return points, last
end

-- ── The writer ──────────────────────────────────────────────────────────────

-- How far past the realm's clock a reading may be stamped.
local CLOCK_LEAD_SECONDS = 60

-- Not `BBB:ServerNow`, which falls back to the PC's clock: a stamp days ahead would move `last`
-- past every later reading, and each of those would be refused.
local function realmClock()
    local seconds = BBB.PlainValue(BBB.ClientCall(rawget(_G, "GetServerTime")))
    if type(seconds) == "number" and seconds > 0 and seconds < math.huge then return seconds end
    return nil
end

-- On Retail and WoW Forever the realm may be known before an upload may be keyed by it. This
-- history never leaves the computer, so it takes that realm.
local function seriesKey(self)
    local key = self:GetCharacterKey()
    if key or BBB.FIRST_OPEN ~= true then return key end
    local okRegion, region = pcall(self.GetUploadRegionKey, self)
    local okRealm, realm = pcall(self.GetKnownRealmName, self)
    local okName, name = pcall(self.GetPlayerName, self)
    if not (okRegion and okRealm and okName) then return nil end
    if type(region) ~= "string" or type(realm) ~= "string" or realm == ""
        or type(name) ~= "string" or name == "" then
        return nil
    end
    return region .. "/" .. realm .. "/" .. name
end

local function fileSample(self, field, value, flag, at)
    if not validCopper(value) or not validIndex(at) then return nil end
    local realm = realmClock()
    if not realm or at > realm + CLOCK_LEAD_SECONDS then return nil end
    local key = seriesKey(self)
    if not key then return nil end
    local store = seriesStore(field)
    if not store then return nil end

    local entry = store.chars[key]
    if type(entry) ~= "table" then
        entry = {}
        store.chars[key] = entry
    end
    for _, scale in ipairs(SCALES) do
        writeCell(entry, scale, bucketIndex(scale, at), value, flag)
    end
    -- Only forward: a clock set back must not age a live character toward eviction.
    local stamped = BBB.NormalizeStamp(entry, "at")
    if at > stamped then entry.at = at end
    entry.gv = self:GetGameVersion()
    BBB.EvictOldest(store.chars, characterCap(), "at", key)
    -- Contained, since this runs inside a bare timer.
    if type(self.NotifyDashboardSeries) == "function" then
        pcall(self.NotifyDashboardSeries, self)
    end
    return true
end

-- A truncated mail sum is left out: gold plus part of the mail is a wrong balance, while gold alone
-- is flagged as incomplete.
function BBB:RecordGoldSample(copper, at, mailCopper, mailTruncated)
    if not validCopper(copper) then return nil end
    local value, flag = copper, FLAG_MAIL_UNKNOWN
    if mailTruncated ~= true and validCopper(mailCopper) then
        local sum = copper + mailCopper
        -- Two safe integers can add up to one that is not.
        if validCopper(sum) then
            value, flag = sum, 0
        end
    end
    return fileSample(self, "goldSeries", value, flag, at)
end

--- `flags` is a sum of the `VALUE_FLAG` bits.
function BBB:RecordItemValueSample(copper, at, flags)
    if BBB.FIRST_OPEN ~= true then return nil end
    copper, at, flags = BBB.PlainValue(copper), BBB.PlainValue(at), BBB.PlainValue(flags)
    local flag = 0
    if type(flags) == "number" and flags == flags and flags >= 0 and flags <= VALUE_FLAG_ALL then
        flag = math.floor(flags)
    end
    return fileSample(self, "valueSeries", copper, flag, at)
end

--- A mailbox visit's balance while no realm keys an upload. Answers whether a cell was written.
function BBB:RecordUnkeyedGoldVisit(mailCopper, mailTruncated)
    if BBB.FIRST_OPEN ~= true or type(self.LocalGoldNow) ~= "function" then return nil end
    local ok, copper, at = pcall(self.LocalGoldNow, self)
    if not ok then return nil end
    return self:RecordGoldSample(copper, at, mailCopper, mailTruncated)
end

-- ── The reads ───────────────────────────────────────────────────────────────

-- Answers a copy, so a caller cannot edit the saved data.
local function readSeries(self, field, charKey, scale)
    scale = SCALE_BY_NAME[scale]
    if not scale then return nil end
    local store = peekStore(field)
    if not store then return nil end
    local key = charKey or seriesKey(self)
    if type(key) ~= "string" then return nil end
    local entry = store.chars[key]
    if type(entry) ~= "table" then return nil end
    local points, last = pointsFor(entry, scale)
    if not points then return nil end

    local values, flags = entry[scale.values], entry[scale.flags]
    local n = #values
    -- An empty array would give the chart an interval that runs backwards.
    if n == 0 then return nil end
    local first = math.max(1, n - capFor(scale) + 1)
    local out = {
        scale = scale.name, seconds = scale.seconds, lastBucket = last,
        -- The day index is already local, so it is labelled in UTC.
        labelUtc = scale.localDay or nil,
        gameVersion = type(entry.gv) == "string" and entry.gv or nil,
        at = BBB.NormalizeStamp(entry, "at"),
        values = {}, flags = {},
    }
    for j = first, n do
        local value = values[j]
        out.values[#out.values + 1] = validCopper(value) and value or GAP
        out.flags[#out.flags + 1] = readFlag(flags, j)
    end
    out.firstBucket = last - (#out.values - 1)
    return out
end

function BBB:GoldSeries(charKey, scale)
    return readSeries(self, "goldSeries", charKey, scale)
end

function BBB:ItemValueSeries(charKey, scale)
    return readSeries(self, "valueSeries", charKey, scale)
end

-- ── The ranges ──────────────────────────────────────────────────────────────

function BBB:GoldSeriesRanges()
    local out = {}
    for i, range in ipairs(RANGES) do
        out[i] = {
            id = range.id, scale = range.scale, buckets = range.buckets,
            seconds = SCALE_BY_NAME[range.scale].seconds,
        }
    end
    return out
end
