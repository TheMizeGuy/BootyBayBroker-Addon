-- GoldSeries.lua — the per-character gold balance series: 168 hourly buckets (a week)
-- and 90 daily ones, written by Gold.lua and Mail.lua and read by the Dashboard, and the
-- chart's four ranges, defined here because each is only as good as the window under it.
--
-- A cell is its bucket's CLOSING balance: `gold + mailGold` when the mailbox sum is
-- whole, else `gold` with the flag array's mail-unknown bit set. `-1` marks a bucket
-- nobody observed, so the graph draws a gap rather than a zero balance.
--
-- The series lives in the per-character SavedVariables file (decision 18), is recorded
-- whatever the player shares, and is never uploaded: the helper reads none of it. Its one
-- client read is the realm's clock, which a reading may not be stamped ahead of.
--
-- On Retail and WoW Forever a second series on the same machinery, `valueSeries`, holds
-- the character's item value (Dashboard.lua samples it), its flag word the VALUE_FLAG bits.

local _, BBB = ...

-- ── Shipped tunables, read at CALL time ─────────────────────────────────────
--
-- AppData.lua loads after this file, so tunables are read through BBB.StoredBound at use
-- and clamped by the structural ceilings below: an override may lower a window, never
-- raise it past what the budget was measured at.

-- The two windows, in buckets. The days stay at ninety although the widest range reads
-- thirty: a store written by the 48-hour build holds ninety days, and a window cut to
-- the month would delete sixty of them on the first write after the upgrade.
BBB.GOLD_SERIES_HOURLY_MAX = BBB.GOLD_SERIES_HOURLY_MAX or 168
BBB.GOLD_SERIES_DAILY_MAX = BBB.GOLD_SERIES_DAILY_MAX or 90

-- Characters the store may hold, evicted least recently written first and never the
-- current one. Nineteen keeps 258 buckets a character inside the 5,000-literal bound on a
-- money-bearing table; a per-character file normally holds one character.
BBB.GOLD_SERIES_MAX_CHARACTERS = BBB.GOLD_SERIES_MAX_CHARACTERS or 19

-- ── Structural ceilings (file-local, deliberately) ──────────────────────────
-- A ceiling published on BBB is one AppData.lua could raise past the measured budget.
local MAX_HOURLY_CELLS = 168
local MAX_DAILY_CELLS = 90
local MAX_SERIES_CHARACTERS = 19

-- The worst case one character's series can cost on disk: the structural sum, which
-- the SavedVariables budget bills.
BBB.GOLD_SERIES_MAX_POINTS = MAX_HOURLY_CELLS + MAX_DAILY_CELLS

-- The not-observed sentinel and the mail-unknown flag bit, published for the renderer.
BBB.GOLD_SERIES_GAP = -1
BBB.GOLD_FLAG_MAIL_UNKNOWN = 1

-- The item value series' flag bits: no bank reading ever taken, no whole mailbox reading,
-- an item held that no price reached, and a sample taken because prices moved.
BBB.VALUE_FLAG_NO_BANK = 1
BBB.VALUE_FLAG_NO_MAIL = 2
BBB.VALUE_FLAG_UNPRICED = 4
BBB.VALUE_FLAG_REPRICED = 8
local VALUE_FLAG_ALL = 15

local GAP = -1
local FLAG_MAIL_UNKNOWN = 1

local HOUR_SECONDS = 60 * 60
local DAY_SECONDS = 24 * HOUR_SECONDS

-- The two scales as data, ordered: `pairs` order is not a property a stored file may
-- depend on.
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
        -- A day is the player's LOCAL day (see bucketIndex), so `index * seconds` is
        -- formatted in UTC ("!") to name its date.
        localDay = true,
    },
}

local SCALE_BY_NAME = {}
for _, scale in ipairs(SCALES) do SCALE_BY_NAME[scale.name] = scale end

-- The chart's RANGES: each is the newest `buckets` cells of one scale, never wider than
-- the scale's window. File-local and handed out only as copies: what the chart offers is
-- not a tunable AppData.lua should reach.
local RANGES = {
    { id = "1d", scale = "hour", buckets = 24 },
    { id = "3d", scale = "hour", buckets = 72 },
    { id = "7d", scale = "hour", buckets = 168 },
    { id = "30d", scale = "day", buckets = 30 },
}

-- The client's offset from UTC at `at`, from its own date() (`*t` against `!*t`). 0
-- wherever the client cannot say, or for an offset no real zone has (beyond ±14 h).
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

-- AN OFFSET HOLDS FOR RUNS OF QUARTER-HOURS: every zone's daylight change falls on a
-- quarter-hour of UTC, and no zone changes twice inside OFFSET_REACH. So two readings
-- that far apart with one offset prove every quarter between them, and an instant inside
-- a known run is answered without date(): a repaint re-reads the same hundreds of
-- stamps, two date tables each. A few runs, never a table per stamp.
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

-- The bucket an instant falls in, on one scale. Hours are absolute. Days are the
-- player's LOCAL day, the offset taken at the reading's own instant, so a daylight change
-- moves the boundary with the clock and today's bar carries today's date.
local function bucketIndex(scale, at)
    if scale.localDay then
        return math.floor((at + utcOffset(at)) / scale.seconds)
    end
    return math.floor(at / scale.seconds)
end

-- The player's local day an instant falls in, published so the ledger's daily net
-- (Ledger.lua LedgerSummary) files a row on the same day this file files a balance on.
-- nil for anything that is not a finite number of seconds.
function BBB.LocalDayIndex(at)
    if type(at) ~= "number" or at ~= at or at == math.huge or at == -math.huge then
        return nil
    end
    return bucketIndex(SCALE_BY_NAME.day, at)
end

--- The player's local block of `seconds` an instant falls in (86400 a day, 21600 a
--- quarter day), on the same offset rule; the Dashboard groups its bars on these. nil for
--- a non-finite instant or a block that is not a positive number of seconds.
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

-- The wire's own Copper, a non-negative safe integer, checked here too because the
-- store has two writers whose sums come from different arithmetic.
local function validCopper(n)
    return type(n) == "number" and n == n and n >= 0 and n < 2 ^ 53
        and n == math.floor(n)
end

-- A bucket index or an epoch: a positive finite integer (0 is a client answering nothing).
local function validIndex(n)
    return type(n) == "number" and n == n and n > 0 and n < math.huge
        and n == math.floor(n)
end

-- A window cap, floored at one bucket (a zero-length window would stop recording) and
-- clamped at the structural ceiling.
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

-- PEEK without creating anything, so drawing a graph never creates bookkeeping. Not
-- scoped to a collection generation: the history is the player's own and outlives every
-- consent era. Strict about every table a reader walks: `pairs()` on a scalar raises
-- inside a frame's OnShow. A corrupt store reads as empty.
local function peekStore(field)
    local db = BBB.CharacterDb()
    if not db then return nil end
    local store = db[field]
    if type(store) ~= "table" then return nil end
    if type(store.chars) ~= "table" then return nil end
    return store
end

-- The writable store, created on first use; a corrupt one is rebuilt by the next capture.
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

-- Drop the oldest cells off the FRONT until at most `cap` remain, in one pass.
local function trimFront(list, cap)
    local excess = #list - cap
    if excess <= 0 then return end
    for i = 1, cap do list[i] = list[i + excess] end
    for i = #list, cap + 1, -1 do list[i] = nil end
end

-- Write `value` into `index`'s cell of one scale, filling any skipped buckets with
-- the not-observed sentinel and trimming the window from the front.
local function writeCell(entry, scale, index, value, flag)
    local values = entry[scale.values]
    local flags = entry[scale.flags]
    local last = entry[scale.last]
    local cap = capFor(scale)
    -- A first write, or any unreadable state, starts the array over: a cell's absolute
    -- index is derived from `last` and the array length, so parts that disagree cannot
    -- be extended.
    if type(values) ~= "table" or type(flags) ~= "table" or #values == 0
            or #flags ~= #values or not validIndex(last) then
        entry[scale.values] = { value }
        entry[scale.flags] = { flag }
        entry[scale.last] = index
        return
    end
    if index == last then
        -- The open bucket's cell is the CLOSING balance, so a later reading replaces it.
        -- Nothing is trimmed: a row longer than a lowered window is brought inside it by
        -- the next roll, and reads answer only the newest `cap` cells meanwhile.
        values[#values] = value
        flags[#flags] = flag
        return
    end
    -- A clock that went BACKWARDS lands on a closed bucket: refused, since the array is
    -- ordered by construction.
    if index < last then return end
    local gap = index - last
    if gap >= cap then
        -- Every stored cell is older than the window: one cell says the same as a
        -- window of sentinels.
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

-- One cell's flag word, or 0 for anything unreadable: a flag is a rendering hint, so it
-- degrades to "nothing special" rather than to a refusal.
local function readFlag(flags, j)
    if type(flags) ~= "table" then return 0 end
    local flag = tonumber(flags[j])
    if not flag or flag ~= flag or flag < 0 or flag >= math.huge then return 0 end
    return math.floor(flag)
end

-- The observed readings of one scale as absolute (index, value) pairs, oldest first;
-- sentinels and unreadable cells are omitted.
local function pointsFor(entry, scale)
    local values = entry and entry[scale.values]
    local last = entry and entry[scale.last]
    if type(values) ~= "table" or not validIndex(last) then return nil end
    local n = #values
    -- An older build or a hand edit may hold more cells than the window.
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

-- How far a reading may be stamped past the realm's clock as it is filed.
local CLOCK_LEAD_SECONDS = 60

-- The realm's own clock (GetServerTime), or nil where it answers nothing usable. Not
-- BBB:ServerNow, which falls back to the PC's clock: a reading that clock stamped days ahead
-- would move `last` past every later reading, and writeCell refuses each of those.
local function realmClock()
    local seconds = BBB.PlainValue(BBB.ClientCall(rawget(_G, "GetServerTime")))
    if type(seconds) == "number" and seconds > 0 and seconds < math.huge then return seconds end
    return nil
end

-- The character's series key: GetCharacterKey's, else on Retail and WoW Forever the same
-- spelling under the known realm. The series is this computer's own history and never
-- uploaded, so a realm the session knows without keying an upload by it may key a cell.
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

-- File one cell's value and flag word on both scales of `field`'s store, under the
-- clock and key rules every series shares.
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
    -- The LRU stamp only moves forward: a backwards clock must not age a live character
    -- toward eviction.
    local stamped = BBB.NormalizeStamp(entry, "at")
    if at > stamped then entry.at = at end
    -- The game version this gold is denominated in.
    entry.gv = self:GetGameVersion()
    -- Least recently written first, and never the character whose graph is next drawn.
    BBB.EvictOldest(store.chars, characterCap(), "at", key)
    -- An open Dashboard redraws; contained, since this runs inside a bare timer.
    if type(self.NotifyDashboardSeries) == "function" then
        pcall(self.NotifyDashboardSeries, self)
    end
    return true
end

-- Record one balance reading, from Gold.lua's CaptureGold and SampleLocalGold and
-- Mail.lua's sweep. A truncated mail sum contributes NOTHING to the cell: gold plus part
-- of the mail is a wrong balance, gold alone a known-smaller one, and the flag says which.
function BBB:RecordGoldSample(copper, at, mailCopper, mailTruncated)
    if not validCopper(copper) then return nil end
    local value, flag = copper, FLAG_MAIL_UNKNOWN
    if mailTruncated ~= true and validCopper(mailCopper) then
        local sum = copper + mailCopper
        -- The sum too: two safe integers can add up to one that is not.
        if validCopper(sum) then
            value, flag = sum, 0
        end
    end
    return fileSample(self, "goldSeries", value, flag, at)
end

--- Record the character's item value (Dashboard.lua's sampler), on Retail and WoW Forever
--- only: `flags` a sum of the VALUE_FLAG bits. A secret input files nothing.
function BBB:RecordItemValueSample(copper, at, flags)
    if BBB.FIRST_OPEN ~= true then return nil end
    copper, at, flags = BBB.PlainValue(copper), BBB.PlainValue(at), BBB.PlainValue(flags)
    local flag = 0
    if type(flags) == "number" and flags == flags and flags >= 0 and flags <= VALUE_FLAG_ALL then
        flag = math.floor(flags)
    end
    return fileSample(self, "valueSeries", copper, flag, at)
end

--- A mailbox visit's balance where no character record keys one (Mail.lua, on Retail and
--- WoW Forever while no realm keys an upload): the live balance with the mail the sweep
--- read, under the known realm (seriesKey). Answers whether a cell was written.
function BBB:RecordUnkeyedGoldVisit(mailCopper, mailTruncated)
    if BBB.FIRST_OPEN ~= true or type(self.LocalGoldNow) ~= "function" then return nil end
    local ok, copper, at = pcall(self.LocalGoldNow, self)
    if not ok then return nil end
    return self:RecordGoldSample(copper, at, mailCopper, mailTruncated)
end

-- ── The reads ───────────────────────────────────────────────────────────────

-- One character's series on one scale out of `field`'s store, as a bounded COPY: a caller
-- editing it must not edit SavedVariables.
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
    -- An empty array carries no window whatever `last` says (a hand edit), and answering
    -- one would hand the renderer an interval that runs backwards.
    if n == 0 then return nil end
    local first = math.max(1, n - capFor(scale) + 1)
    local out = {
        scale = scale.name, seconds = scale.seconds, lastBucket = last,
        -- The day scale's index is already the local day, so it is labelled in UTC.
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

--- The item value series (RecordItemValueSample) on one scale, in GoldSeries' shape.
function BBB:ItemValueSeries(charKey, scale)
    return readSeries(self, "valueSeries", charKey, scale)
end

-- ── The ranges ──────────────────────────────────────────────────────────────

-- The ranges a surface may offer, in order, as a fresh copy per call, whatever the store
-- holds.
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
