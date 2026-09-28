-- GoldSeries.lua — the per-character gold balance series: 168 hourly buckets (one
-- week) and 90 daily ones, fed by the capture path Gold.lua already owns, read by the
-- Dashboard's graph and by nothing else. The graph's four ranges — 1, 3 and 7 days of
-- hours and 30 days of days (owner 2026-09-25) — are this file's to define, below,
-- because each one is only as good as the window the store keeps under it.
--
-- WHAT A CELL IS. The CLOSING BALANCE of its bucket: `gold + mailGold` when the
-- mailbox sum is known to be whole, `gold` alone with the parallel flag array's
-- mail-unknown bit set when it is not. `-1` is the not-observed sentinel: copper is
-- non-negative, so it is unambiguous, it costs one shared constant in the
-- SavedVariables constant table, and the graph draws a GAP for an hour nobody
-- played rather than a zero balance nobody had. A number cell could not carry the
-- unknown-mail fact at all, which is why the flags ride their own array.
--
-- THIS FILE WRITES INTO THE SECOND SAVEDVARIABLES FILE. Not `db.global`: ruling B.1
-- moved the economy suite's per-character data — ledger rows, the professions store
-- and this series — into `## SavedVariablesPerCharacter: BootyBayBrokerCharDB`,
-- which is its own Lua chunk with its own 262,143-constant budget, because the
-- account-wide file is already at that ceiling at the documented caps
-- (`Collectors.lua` records the measurement, `test_collectors.lua` budgets this
-- table there as `goldSeriesSlots(19, 258)`). Ledger.lua's header argues the split
-- at length; this file inherits it rather than restating it.
--
-- WHAT THE PER-CHARACTER FILE COSTS THE ROLL-UP, said plainly because the shape
-- promises more than the file can hold. A per-character file is loaded only for the
-- character it belongs to, so `chars` normally holds ONE character plus whatever an
-- account rotation left behind — the same thing Ledger.lua's own `chars` interning
-- table holds. The roll-up below is written to sum every RESIDENT character (and
-- the LRU exists to bound them), so it is correct for whatever the file carries and
-- degrades to "this character" where the file carries one. The ACCOUNT-WIDE history
-- the Dashboard draws is Dashboard.lua's: each character, as it leaves the world,
-- packs its own cells into ONE string in the account file (`db.global.dashboard.
-- rollup`), a single constant-table literal whatever it holds, which is what the
-- split's budget can afford where 258 cells per character could not.
--
-- WHY A LAST READING IS CARRIED FORWARD. `PLAYER_MONEY` fires when money MOVES, so
-- a character nobody logged in has no reading in any of those buckets while its
-- gold plainly still exists. Summing only observed readings collapses the total
-- every time a character goes quiet — the site's own gold graph had exactly that
-- bug — so a reading is carried forward for a bounded number of buckets and then
-- LEAVES the total, and the read reports `contributing` / `carried` / `dropped` per
-- bucket so the chart can draw a carried segment differently and the surface can
-- state the rule instead of implying a fact it does not have.
--
-- NOTHING HERE TOUCHES A CLIENT API DIRECTLY. Every reading arrives as an argument
-- or through an addon accessor that is already hardened — `BBB:GetCharacterKey`,
-- `BBB:ServerNow`, `BBB:GetGameVersion` — so there is no global to feature-detect
-- and no call to pcall in this file. The one client fact it consumes is the balance
-- itself, and it is read (and refused) by `Gold.lua` before this file ever sees it.
--
-- RECORDED WHATEVER THE PLAYER SHARES (owner 2026-09-25). Two writers feed it, both
-- in `Gold.lua`: `CaptureGold`, which writes the consented roster row and files the
-- same reading here, and `SampleLocalGold`, which files the history alone on every
-- client — sharing off, the local tier off, the desktop app never installed. The
-- history is local evidence like the ledger's rows; the consent governs only the
-- roster row the helper reads.
--
-- THE SERIES IS NEVER MORE TRUSTING THAN ITS WRITERS. Both apply the same zero-trust
-- gates to a balance: an unreadable `GetMoney`, a NaN, an infinity, a fraction and an
-- unvouched zero all return before the hook, so a value they refused can never reach
-- a bucket. `CaptureGold` passes the record's own stamp (`entry.goldAt`) rather than
-- a second clock read — two clocks are how a cell and the row it came from end up
-- disagreeing.
--
-- NOT UPLOADED, and the helper says so at its own end (`savedvars.rs`: the gold
-- series is deliberately absent from the reader). This is local evidence for a
-- local surface; the site's account-wide graph is fed by the characters lane's own
-- snapshots, which are a different measurement with a different consent.

local ADDON_NAME, BBB = ...

-- ── The per-character SavedVariables file ───────────────────────────────────

-- The global the `## SavedVariablesPerCharacter:` line in every TOC names, and
-- the one Ledger.lua publishes at file scope with the same `or {}`. Published again
-- here rather than assumed: TOC order is not a contract this file may lean on, and
-- `or` makes the second publication a no-op whichever file the client loads first.
local SERIES_SV_GLOBAL = "BootyBayBrokerCharDB"

_G[SERIES_SV_GLOBAL] = _G[SERIES_SV_GLOBAL] or {}

-- ── Shipped tunables, read at CALL time ─────────────────────────────────────
--
-- `AppData.lua` is desktop-written Lua executed as ordinary addon code and loads
-- after this file, so every tunable is read through `BBB.StoredBound` at use rather
-- than captured here, and each is clamped by a file-local structural ceiling below:
-- an override may LOWER a window, never lift it past what the budget was measured
-- at.

-- The two windows, in buckets. A week of hours is the 7-day range at the resolution
-- money actually moves at, with the 1- and 3-day ranges its newest 24 and 72 cells
-- (RANGES, below); it replaced the 48 hours the graph offered before (owner
-- 2026-09-25: "only has 48h and then a useless 90d"). The DAYS stay at ninety although
-- the widest range reads thirty of them: the chart dropped the quarter, the player's
-- history did not. A store the 48-hour build wrote holds ninety days, and a window cut
-- to the month would delete sixty of them on the first write after the upgrade — a
-- balance history nothing can rebuild, lost to a change of chip. The 30-day range
-- reads the newest thirty; the rest stay on disk for a later range to read. Nothing
-- but this addon reads either window: the helper parses none of the series and the
-- site's graph is fed by the characters lane.
BBB.GOLD_SERIES_HOURLY_MAX = BBB.GOLD_SERIES_HOURLY_MAX or 168
BBB.GOLD_SERIES_DAILY_MAX = BBB.GOLD_SERIES_DAILY_MAX or 90

-- Characters the store may hold, evicted least-recently-written first and never the
-- current one — the rule `Collectors.lua:PruneCharacters` already sets for the
-- account-wide roster. Nineteen, not the thirty it was at 48 + 90 cells: a character
-- is one closing balance per bucket, the program bounds a money-bearing table at
-- 5,000 distinct literals by construction, and 168 + 90 = 258 buckets make thirty
-- characters 7,740 of them, twenty 5,160 and nineteen 4,902
-- (`test_savedvars_budget.lua` holds the product). The week of hours is paid for in
-- characters rather than in days because a per-character file is loaded for ONE
-- character: the other slots only ever hold what a rename, a transfer or a re-keyed
-- realm left behind, and nineteen is still far past what a file accumulates. A file
-- that did gather more than nineteen under the thirty-character build gives up its
-- least recently written leftovers on the next write, never the character playing.
BBB.GOLD_SERIES_MAX_CHARACTERS = BBB.GOLD_SERIES_MAX_CHARACTERS or 19

-- How long a reading is carried forward before it leaves the total, per scale. One
-- day on the hourly scale and two weeks on the daily one: "long enough that a
-- character logged out overnight still counts, short enough that a character nobody
-- has played in a month is not still spending its gold on the chart".
BBB.GOLD_CARRY_BUCKETS = BBB.GOLD_CARRY_BUCKETS or { hour = 24, day = 14 }

-- ── Structural ceilings (file-local, deliberately) ──────────────────────────
--
-- File-local for the reason Ledger.lua and WorkflowReceipts.lua keep theirs there:
-- a ceiling published on `BBB` is a ceiling `AppData.lua` can raise, and this one
-- is what `test_collectors.lua`'s SavedVariables budget is measured against.
local MAX_HOURLY_CELLS = 168
local MAX_DAILY_CELLS = 90
local MAX_SERIES_CHARACTERS = 19

-- A carry horizon can never usefully exceed the widest window: a reading older than
-- every cell of the window cannot appear in it whatever the horizon says.
local MAX_CARRY_BUCKETS = math.max(MAX_HOURLY_CELLS, MAX_DAILY_CELLS)

-- The worst case one character's series can cost on disk, and the term
-- `test_collectors.lua`'s per-character budget asserts against the moment it
-- exists. The STRUCTURAL sum, not the tunable one, because that is the number a
-- file may actually reach.
BBB.GOLD_SERIES_MAX_POINTS = MAX_HOURLY_CELLS + MAX_DAILY_CELLS

-- The not-observed sentinel and the flag word's one bit, published as read-only
-- mirrors for the renderer: a chart that hardcoded either would drift from the
-- store the day one of them moved.
BBB.GOLD_SERIES_GAP = -1
BBB.GOLD_FLAG_MAIL_UNKNOWN = 1

local GAP = -1
local FLAG_MAIL_UNKNOWN = 1

local HOUR_SECONDS = 60 * 60
local DAY_SECONDS = 24 * HOUR_SECONDS

-- The two scales as data, so the write path, the read path and the roll-up all
-- reason about one description of a bucket rather than three copies of it. Ordered,
-- because `pairs` order is not a property a stored file may depend on.
local SCALES = {
    {
        name = "hour", seconds = HOUR_SECONDS,
        values = "hourly", flags = "hFlags", last = "lastHour",
        cap = "GOLD_SERIES_HOURLY_MAX", shippedCap = MAX_HOURLY_CELLS,
        ceiling = MAX_HOURLY_CELLS, shippedCarry = 24,
    },
    {
        name = "day", seconds = DAY_SECONDS,
        values = "daily", flags = "dFlags", last = "lastDay",
        cap = "GOLD_SERIES_DAILY_MAX", shippedCap = MAX_DAILY_CELLS,
        ceiling = MAX_DAILY_CELLS, shippedCarry = 14,
        -- A DAY is the player's local day (see bucketIndex), so its index names the
        -- local date — formatted as `index * seconds` in UTC ("!"), never in local
        -- time, which would move it back a day everywhere west of UTC.
        localDay = true,
    },
}

local SCALE_BY_NAME = {}
for _, scale in ipairs(SCALES) do SCALE_BY_NAME[scale.name] = scale end

-- The chart's RANGES, as data: each is the newest `buckets` cells of one scale,
-- ordered as a surface offers them. Defined here rather than in the view because the
-- two halves have to agree — a range wider than its scale's window would draw a chart
-- whose oldest part was never kept — and `test_gold_series.lua` holds every one inside
-- its scale's structural ceiling. A range may be NARROWER than its window: the month
-- reads thirty of the ninety days the store keeps. File-local and handed out only as
-- copies (`BBB:GoldSeriesRanges`), like the ceilings above: what the chart offers is
-- not a tunable a desktop-written `AppData.lua` should reach.
local RANGES = {
    { id = "1d", scale = "hour", buckets = 24 },
    { id = "3d", scale = "hour", buckets = 72 },
    { id = "7d", scale = "hour", buckets = 168 },
    { id = "30d", scale = "day", buckets = 30 },
}

local RANGE_BY_ID = {}
for _, range in ipairs(RANGES) do RANGE_BY_ID[range.id] = range end

-- The client's offset from UTC at `at`, in seconds, from its own date() — the local
-- wall clock (`*t`) against the UTC one (`!*t`), field by field, so no `time(table)`
-- round trip is needed. 0 wherever the client cannot say: no date(), a raise, a
-- non-table answer, a field that is not a number, or an offset no real zone has
-- (beyond ±14 h). 0 is exactly the UTC day these buckets were before, so a client
-- that cannot answer keeps the old behaviour rather than a guessed zone.
local MAX_UTC_OFFSET = 14 * HOUR_SECONDS

local function utcOffset(at)
    local date = rawget(_G, "date")
    if type(date) ~= "function" then return 0 end
    local okLocal, wall = pcall(date, "*t", at)
    local okUtc, utc = pcall(date, "!*t", at)
    if not okLocal or not okUtc or type(wall) ~= "table" or type(utc) ~= "table" then
        return 0
    end
    local ok, offset = pcall(function()
        local days = wall.yday - utc.yday
        if wall.year ~= utc.year then days = (wall.year > utc.year) and 1 or -1 end
        return days * DAY_SECONDS + (wall.hour - utc.hour) * HOUR_SECONDS
            + (wall.min - utc.min) * 60 + (wall.sec - utc.sec)
    end)
    if not ok or type(offset) ~= "number" or offset ~= offset
        or offset > MAX_UTC_OFFSET or offset < -MAX_UTC_OFFSET then
        return 0
    end
    return offset
end

-- The bucket an instant falls in, on one scale (A4-6). Hours are absolute: every
-- whole-hour zone shares them, and the label reads them in local time. DAYS are the
-- player's LOCAL day, the offset taken at the reading's own instant so a daylight
-- change moves the boundary with the clock: bucketed on the UTC day, a player in
-- the Americas saw today's bar labelled with yesterday's date for most of the day,
-- and one in Australia saw a morning labelled with the day before. A store written
-- before this read its days on UTC; a player west of UTC then sees the current day's
-- cell refused as a backwards write until their local day reaches the stored one —
-- the hourly scale, and every later day, are unaffected.
local function bucketIndex(scale, at)
    if scale.localDay then
        return math.floor((at + utcOffset(at)) / scale.seconds)
    end
    return math.floor(at / scale.seconds)
end

-- The player's local day an instant falls in: the day scale's own index, published
-- so the ledger's daily net (Ledger.lua's `LedgerSummary`) files a row on the day
-- this file files a balance on. The Dashboard draws the two side by side, and a
-- second derivation of the offset is how one evening's sale would come to stand
-- under two dates. Answers nil for anything that is not a finite number of seconds.
function BBB.LocalDayIndex(at)
    if type(at) ~= "number" or at ~= at or at == math.huge or at == -math.huge then
        return nil
    end
    return bucketIndex(SCALE_BY_NAME.day, at)
end

--- The player's local block of `seconds` an instant falls in: a local day for 86400
--- (the day index above), a quarter of the local day for 21600. The Dashboard groups
--- its hourly sales-and-purchases bars on these, so a week's bar is a date the player
--- reads rather than the 24 hours before the current hour. Same offset, same instant
--- rule as the day scale. Answers nil for anything that is not a finite number of
--- seconds, or a block that is not a positive number of them.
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

-- The wire's own Copper: a non-negative safe integer. The NaN and infinity clauses
-- are the shape `BBB:CaptureGold` (Gold.lua) already refuses a balance on, restated here
-- because this file has a SECOND caller (Mail.lua's sweep) whose sums come from a
-- different arithmetic, and a store that trusted its callers would be trusting the
-- one that has not been written yet.
local function validCopper(n)
    return type(n) == "number" and n == n and n >= 0 and n < 2 ^ 53
        and n == math.floor(n)
end

-- A bucket index or an epoch: a positive finite integer. Zero is refused on both —
-- an epoch of 0 is the client answering nothing rather than 1970, and a bucket
-- index of 0 could only come from one.
local function validIndex(n)
    return type(n) == "number" and n == n and n > 0 and n < math.huge
        and n == math.floor(n)
end

-- A window cap: the tunable, floored at one bucket and clamped by the structural
-- ceiling. `BBB.StoredBound` has already refused a NaN, an infinity and a
-- non-number and answered the shipped value instead, so what is left to decide here
-- is only the two BOUNDS — a zero-length window would silently stop recording, and
-- a raised one would break the budget the file is measured against.
local function capFor(scale)
    local cap = math.floor(BBB.StoredBound(BBB[scale.cap], scale.shippedCap))
    if cap < 1 then cap = scale.shippedCap end
    if cap > scale.ceiling then cap = scale.ceiling end
    return cap
end

local function carryFor(scale)
    local configured = BBB.GOLD_CARRY_BUCKETS
    configured = type(configured) == "table" and configured[scale.name] or nil
    local carry = math.floor(BBB.StoredBound(configured, scale.shippedCarry))
    -- Zero IS a legal horizon here, unlike a window: it says "carry nothing", which
    -- is a coherent (if bleak) reading of the total and not a stalled collector.
    if carry < 0 then carry = scale.shippedCarry end
    if carry > MAX_CARRY_BUCKETS then carry = MAX_CARRY_BUCKETS end
    return carry
end

local function characterCap()
    local cap = math.floor(BBB.StoredBound(BBB.GOLD_SERIES_MAX_CHARACTERS,
        MAX_SERIES_CHARACTERS))
    if cap < 1 then cap = MAX_SERIES_CHARACTERS end
    if cap > MAX_SERIES_CHARACTERS then cap = MAX_SERIES_CHARACTERS end
    return cap
end

-- ── The store ───────────────────────────────────────────────────────────────

local function characterDb()
    local db = _G[SERIES_SV_GLOBAL]
    if type(db) ~= "table" then
        db = {}
        _G[SERIES_SV_GLOBAL] = db
    end
    -- The per-character file's own DB-root shape stamp, the twin of Core.lua's
    -- `db.global.svSchema` and the same line Ledger.lua writes. Two writers, one
    -- stamp: whichever store reaches the file first states its shape, and the
    -- helper refuses a plausible stamp above what it understands rather than
    -- half-reading a file it does not know.
    db.svSchema = BBB.SV_SCHEMA
    return db
end

-- PEEK at the store without creating anything. Every read goes through here, so
-- drawing a graph never CREATES bookkeeping in SavedVariables for an install that has
-- recorded nothing.
--
-- NOT SCOPED TO A COLLECTION GENERATION ANY MORE (owner 2026-09-25: "gold recorded
-- locally even with sharing off"). The generation is the helper's consent era, and it
-- rotates on a sign-out, an account switch and a token expiry; the series used to be
-- reset with it and to record nothing at all on an install the desktop app had never
-- written. Neither protected anything: the helper reads none of this file's cells
-- (savedvars.rs names no gold series), and a character's balance is the same balance
-- whichever website account the desktop app is signed in to. So the history is the
-- player's own, like the ledger's rows, and outlives every era. A `generation` field
-- an older build stamped is left where it is and read by nothing.
--
-- Strict about the tables a reader walks, and the strictness is the point rather
-- than tidiness: `pairs()` on a scalar RAISES, and a raise inside a frame's OnShow
-- takes the surface down. A corrupt store reads as an EMPTY one.
local function peekStore(self)
    local db = _G[SERIES_SV_GLOBAL]
    if type(db) ~= "table" then return nil end
    local store = db.goldSeries
    if type(store) ~= "table" then return nil end
    if type(store.chars) ~= "table" then return nil end
    return store
end

-- The writable store, created on first use. A first use and a corrupt store are the
-- same branch: a store whose character table cannot be walked holds nothing a reader
-- could have shown, and the series rebuilds itself from the next capture.
local function seriesStore(self)
    local db = characterDb()
    local store = db.goldSeries
    if type(store) ~= "table" then
        store = {}
        db.goldSeries = store
    end
    if type(store.chars) ~= "table" then store.chars = {} end
    return store
end

-- Bound the store to its character cap, evicting the least recently written first
-- and NEVER `keepKey` — the shape `Collectors.lua:PruneCharacters` uses on the
-- account-wide roster, for the same reason: the character whose capture just ran is
-- the one a graph is about to be drawn for, and an LRU that ordered on `at` alone
-- would evict exactly that one on a client whose stored stamps run ahead of it.
local function pruneCharacters(store, keepKey)
    local cap = characterCap()
    local n = 0
    for _ in pairs(store.chars) do n = n + 1 end
    while n > cap do
        local oldestKey, oldestAt
        for key, entry in pairs(store.chars) do
            if key ~= keepKey then
                local at = BBB.NormalizeStamp(entry, "at")
                if not oldestKey or at < oldestAt then
                    oldestKey, oldestAt = key, at
                end
            end
        end
        if not oldestKey then break end -- only the current character remains
        store.chars[oldestKey] = nil
        n = n - 1
    end
end

-- ── The buckets ─────────────────────────────────────────────────────────────

-- Drop the oldest cells off the FRONT until at most `cap` remain, in one pass.
-- `table.remove(list, 1)` in a loop is O(n * k) inside the same turn a capture
-- already spends, and this runs on every roll of a bucket.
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
    -- A first write, and every unreadable state, start the array over. The three
    -- tables are only meaningful TOGETHER — a cell's absolute index is derived from
    -- `last` and the array's own length — so a row whose parts disagree cannot be
    -- extended, only rebuilt.
    if type(values) ~= "table" or type(flags) ~= "table" or #values == 0
            or #flags ~= #values or not validIndex(last) then
        entry[scale.values] = { value }
        entry[scale.flags] = { flag }
        entry[scale.last] = index
        return
    end
    if index == last then
        -- The bucket is still open: its cell is the CLOSING balance, so the later
        -- reading replaces the earlier one rather than appending beside it. Nothing
        -- is trimmed here: a write that closes no bucket adds no cell, so it has none
        -- to take back, and a row longer than the window (an older build's, or one
        -- written before an `AppData.lua` override lowered it) is brought inside it by
        -- the next roll, which is the one write that has to. A read answers only the
        -- newest `cap` cells meanwhile (`pointsFor`), so nothing extra reaches a surface.
        values[#values] = value
        flags[#flags] = flag
        return
    end
    -- A clock that went BACKWARDS (a realm-time correction, a host clock
    -- adjustment) lands on a bucket this array has already closed. Refuse it: the
    -- array is ordered by construction, and rewriting a closed cell would put a
    -- later reading behind an earlier one with nothing able to tell.
    if index < last then return end
    local gap = index - last
    if gap >= cap then
        -- Every stored cell is older than the window this sample opens. Filling the
        -- gap would be a year of table writes to produce a window of sentinels and
        -- one value; the shape says the same thing in one cell.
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

-- One cell's flag word as a reader may use it: a non-negative integer, and 0 for
-- anything a stored file cannot answer that with. A flag is a rendering HINT (this
-- cell's mail component is unknown), so an unreadable one degrades to "nothing
-- special about this cell" rather than to a refusal — unlike the cell itself, where
-- an unreadable value becomes a visible gap.
local function readFlag(flags, j)
    if type(flags) ~= "table" then return 0 end
    local flag = tonumber(flags[j])
    if not flag or flag ~= flag or flag < 0 or flag >= math.huge then return 0 end
    return math.floor(flag)
end

-- The observed readings of one scale as absolute (index, value) pairs, oldest
-- first. Sentinels and unreadable cells are omitted rather than repaired: a gap is
-- a fact about the series, and a cell nobody can read is the same fact.
local function pointsFor(entry, scale)
    local values = entry and entry[scale.values]
    local last = entry and entry[scale.last]
    if type(values) ~= "table" or not validIndex(last) then return nil end
    local n = #values
    -- A hand-edited or older-build file may hold more cells than this build's
    -- window; only the newest `cap` of them are inside it.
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

-- Record one balance reading. Called from exactly two places, both one guarded
-- line: the end of `BBB:CaptureGold` (`Gold.lua`, immediately after the record's
-- own `goldAt` stamp) and the end of `Mail.lua`'s successful sweep write, so a
-- mailbox visit reaches the graph without waiting for the next money change.
--
-- `mailCopper` is the mailbox sum and `mailTruncated` says it does not cover every
-- mail this character holds. A truncated sum contributes NOTHING to the cell: a
-- partial mail total added to gold is a WRONG balance, where gold alone is a
-- known-smaller one, and the flag is what tells the surface which it is looking at.
function BBB:RecordGoldSample(copper, at, mailCopper, mailTruncated)
    if not validCopper(copper) then return nil end
    if not validIndex(at) then return nil end
    local key = self:GetCharacterKey()
    if not key then return nil end
    local store = seriesStore(self)
    if not store then return nil end

    local value, flag = copper, FLAG_MAIL_UNKNOWN
    if mailTruncated ~= true and validCopper(mailCopper) then
        local sum = copper + mailCopper
        -- The sum, not just its parts: two safe integers can add up to one that is
        -- not, and a balance the wire's own Copper cannot carry is not a balance.
        if validCopper(sum) then
            value, flag = sum, 0
        end
    end

    local entry = store.chars[key]
    if type(entry) ~= "table" then
        entry = {}
        store.chars[key] = entry
    end
    for _, scale in ipairs(SCALES) do
        writeCell(entry, scale, bucketIndex(scale, at), value, flag)
    end
    -- The LRU stamp, and it only ever moves FORWARD: a backwards clock refused the
    -- cell above, and letting it drag the stamp back would age a live character
    -- toward eviction on the strength of the same bad reading.
    local stamped = BBB.NormalizeStamp(entry, "at")
    if at > stamped then entry.at = at end
    -- The game version this character's gold is denominated in, stamped at write
    -- time because the roll-up groups by it and gold does not move between them.
    entry.gv = self:GetGameVersion()
    pruneCharacters(store, key)
    -- An open Dashboard redraws its gold on the next debounce. Feature-detected and
    -- contained: this runs inside the capture's bare timer, where a raise from the view
    -- would reach WoW's global error handler.
    if type(self.NotifyDashboardSeries) == "function" then
        pcall(self.NotifyDashboardSeries, self)
    end
    return true
end

-- ── The reads ───────────────────────────────────────────────────────────────

-- One character's series on one scale, as a bounded COPY: a caller that edited the
-- table it was handed would be editing SavedVariables, and every consumer here is a
-- surface rather than a writer. The Dashboard draws the roll-up below; this
-- per-character read is the one the suites and an in-client check (through the
-- AceAddon registry — `BBB` is never a global) inspect a single row by.
function BBB:GoldSeries(charKey, scale)
    scale = SCALE_BY_NAME[scale]
    if not scale then return nil end
    local store = peekStore(self)
    if not store then return nil end
    local key = charKey or self:GetCharacterKey()
    if type(key) ~= "string" then return nil end
    local entry = store.chars[key]
    if type(entry) ~= "table" then return nil end
    local points, last = pointsFor(entry, scale)
    if not points then return nil end

    local values, flags = entry[scale.values], entry[scale.flags]
    local n = #values
    -- A row whose array is empty carries no window at all, whatever its `last`
    -- says. The writer cannot produce one; a hand-edited file can, and answering an
    -- object with zero cells and a first bucket AFTER its last one would hand the
    -- renderer an interval that runs backwards.
    if n == 0 then return nil end
    local first = math.max(1, n - capFor(scale) + 1)
    local out = {
        scale = scale.name, seconds = scale.seconds, lastBucket = last,
        -- True where a bucket's `index * seconds` must be formatted in UTC ("!") to
        -- name its date: the day scale, whose index already IS the local day.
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

-- How many of a scale's newest buckets a roll-up spans: the whole window when no
-- span is asked for, and never MORE than the window, since a bucket the store does
-- not keep cannot be summed — a lowered `AppData.lua` window narrows a range rather
-- than padding it with invented gaps. A span that is not a finite number of at least
-- one is refused: a caller that asked for nothing sensible gets nothing rather than
-- the whole window it did not ask for.
local function spanFor(scale, span)
    local cap = capFor(scale)
    if span == nil then return cap end
    if type(span) ~= "number" or span ~= span or span < 1 or span == math.huge then
        return nil
    end
    span = math.floor(span)
    if span > cap then span = cap end
    return span
end

-- The roll-up the graph draws: one summed series PER GAME VERSION across every
-- resident character, with the carry rule applied per character and per bucket,
-- over the newest `span` buckets of the scale (the whole window when omitted).
--
-- THERE IS NO CROSS-VERSION TOTAL, deliberately. Gold does not move between game
-- versions, so one number across them is a figure the player cannot spend; the
-- site's own account endpoint carries the same rule.
function BBB:GoldSeriesTotals(scale, span)
    scale = SCALE_BY_NAME[scale]
    if not scale then return nil end
    local size = spanFor(scale, span)
    if not size then return nil end
    local store = peekStore(self)
    if not store then return nil end
    local carry = carryFor(scale)

    local resident, newest = {}, nil
    for key, entry in pairs(store.chars) do
        if type(entry) == "table" then
            local points, last = pointsFor(entry, scale)
            if points and #points > 0 then
                resident[#resident + 1] = {
                    key = key, points = points,
                    gv = type(entry.gv) == "string" and entry.gv or nil,
                }
                if not newest or last > newest then newest = last end
            end
        end
    end
    if #resident == 0 then return nil end

    -- Anchored at the client's own bucket, but never BEHIND the newest fact the
    -- store holds: a stored reading ahead of the clock (a realm-time correction
    -- between sessions) would otherwise fall outside the window that is supposed to
    -- end at "now", and the newest balance is the one the surface is about.
    local now = self:ServerNow()
    local anchor = validIndex(now) and bucketIndex(scale, now) or nil
    if not anchor or (newest and newest > anchor) then anchor = newest end
    if not anchor then return nil end
    local first = anchor - size + 1

    local versions = {}
    for _, series in ipairs(resident) do
        -- A character whose row never recorded a version is this client's own: a
        -- per-character file belongs to one character on one client.
        local gv = series.gv or self:GetGameVersion() or "unknown"
        local bucketSeries = versions[gv]
        if not bucketSeries then
            bucketSeries = {
                values = {}, contributing = {}, carried = {}, dropped = {},
                characters = 0,
                coverage = { contributing = 0, carried = 0, dropped = 0 },
            }
            for i = 1, size do
                bucketSeries.values[i] = GAP
                bucketSeries.contributing[i] = 0
                bucketSeries.carried[i] = 0
                bucketSeries.dropped[i] = 0
            end
            versions[gv] = bucketSeries
        end
        bucketSeries.characters = bucketSeries.characters + 1

        -- One walk per character, the pointer advancing with the window rather than
        -- a search per bucket: the readings are already ordered, and a 168-cell
        -- window over a 19-character store is drawn on a frame budget.
        local p = 0
        for i = 1, size do
            local bucket = first + i - 1
            while p < #series.points and series.points[p + 1].index <= bucket do
                p = p + 1
            end
            local point = p > 0 and series.points[p] or nil
            local class
            if point and point.index == bucket then
                class = "contributing"
            elseif point and bucket - point.index <= carry then
                class = "carried"
            else
                -- Resident but contributing nothing to THIS bucket: either the
                -- reading has aged past the horizon, or the character had not been
                -- observed yet when this bucket closed. Both are the same fact for
                -- a total — a balance nobody can vouch for is not in it.
                class = "dropped"
            end
            bucketSeries[class][i] = bucketSeries[class][i] + 1
            bucketSeries.coverage[class] = bucketSeries.coverage[class] + 1
            if class ~= "dropped" then
                local current = bucketSeries.values[i]
                bucketSeries.values[i] =
                    (current == GAP) and point.value or (current + point.value)
            end
        end
    end

    return {
        scale = scale.name, seconds = scale.seconds, size = size, carry = carry,
        labelUtc = scale.localDay or nil,
        firstBucket = first, lastBucket = anchor, characters = #resident,
        versions = versions,
    }
end

-- ── The ranges ──────────────────────────────────────────────────────────────

-- The ranges a surface may offer, in order, as a fresh copy per call: each names its
-- scale, how many of that scale's newest buckets it spans and how wide one of them
-- is. Answered whatever the store holds — what the chart offers does not depend on
-- whether anything has been recorded yet.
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

-- One range's roll-up: `GoldSeriesTotals` over that range's scale and span, named
-- with the range it answers for. Nil for an id this build does not offer — the
-- retired "48 hours" and "90 days" among them — and wherever the roll-up is nil.
function BBB:GoldSeriesRangeTotals(id)
    local range = type(id) == "string" and RANGE_BY_ID[id] or nil
    if not range then return nil end
    local totals = self:GoldSeriesTotals(range.scale, range.buckets)
    if totals then totals.range = range.id end
    return totals
end
