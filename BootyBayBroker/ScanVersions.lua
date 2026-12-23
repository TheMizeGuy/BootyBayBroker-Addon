-- What a WoW Forever scan kept on this computer holds beyond one price per item: each version's
-- price ("of the Bear"), and the last price an earlier scan saw of what nobody lists now.
local _, BBB = ...

local shared = BBB._scanShared or {}
local floor, huge = math.floor, math.huge

-- Markets that carry these, version entries per market (the shipped table spells 54,232 item and
-- suffix pairs), plain items last seen, and how long a sighting is kept.
local VERSIONS_KEEP = 2
local VERSION_PAIRS_MAX = 60000
local SEEN_ITEMS_MAX = 4000
local SEEN_DAYS = 14
local SEEN_SECONDS = SEEN_DAYS * 86400
local PACK_PAIRS = 2000
-- The largest figure a price source hands out, and the widest auction count kept.
local MAX_UNIT = 10 ^ 12
local MAX_AUCTIONS = 9999
-- An entry's key is its item id times this plus its bonus list id, as in ReplicateScan.lua.
local VERSION_KEY = 100000
-- Entries are sorted this many item ids at a time, few enough for one turn's sort.
local BUCKET_ITEMS = 256
-- Decoded items kept per kind.
local MEMO_ITEMS = 256
-- After the scans' own logout work and before SavedVarsBudget.lua's.
local LOGOUT_PRIORITY = 50

-- ── The text ────────────────────────────────────────────────────────────────
--
-- Packed, because the saved file can hold only a bounded number of distinct literals. An item, in
-- ascending order, is " <item>;<bonus>:<unit>:<auctions>;..." in `versionsPacked` and "
-- <item>;<bonus>:<unit>:<n>;..." in `seenPacked`. Bonus 0 is the item itself; `n` is the place of
-- its time in `seenTimes`.

local function newEntries() return { units = {}, marks = {}, buckets = {}, n = 0 } end

local function file(entries, key, unit, mark)
    local bucket = floor(key / (BUCKET_ITEMS * VERSION_KEY))
    local keys = entries.buckets[bucket]
    if keys == nil then
        keys = {}
        entries.buckets[bucket] = keys
    end
    keys[#keys + 1] = key
    entries.units[key], entries.marks[key] = unit, mark
    entries.n = entries.n + 1
end

-- Nil for none. An item is never cut between two chunks, because a read looks in only one.
local function pack(entries, spent)
    local order, chunks, parts, held, last = {}, {}, {}, 0, nil
    for bucket in pairs(entries.buckets) do order[#order + 1] = bucket end
    table.sort(order)
    for _, bucket in ipairs(order) do
        local keys = entries.buckets[bucket]
        table.sort(keys)
        for _, key in ipairs(keys) do
            local id = floor(key / VERSION_KEY)
            if id ~= last then
                if held >= PACK_PAIRS then
                    chunks[#chunks + 1] = table.concat(parts)
                    parts, held = {}, 0
                end
                parts[#parts + 1] = (" %d"):format(id)
                last = id
            end
            parts[#parts + 1] = (";%d:%.0f:%d"):format(key - id * VERSION_KEY,
                entries.units[key], entries.marks[key])
            held = held + 1
            spent()
        end
    end
    if held > 0 then chunks[#chunks + 1] = table.concat(parts) end
    return chunks[1] and chunks or nil
end

-- Text that is no entry is skipped.
local function eachEntry(chunks, visit)
    if type(chunks) ~= "table" then return end
    for i = 1, #chunks do
        local chunk = type(chunks[i]) == "string" and chunks[i] or ""
        for id, list in chunk:gmatch(" (%d+);([^ ]+)") do
            for bonus, unit, mark in list:gmatch("(%d+):(%d+):(%d+)") do
                visit(tonumber(id) * VERSION_KEY + tonumber(bonus), tonumber(unit), tonumber(mark))
            end
        end
    end
end

local function timesOf(envelope)
    local times = {}
    if type(envelope.seenTimes) == "string" then
        for at in envelope.seenTimes:gmatch("%d+") do times[#times + 1] = tonumber(at) end
    end
    return times
end

-- ── The pass after a store ──────────────────────────────────────────────────

local function newest(keys, seenAt, max, spent)
    if #keys <= max then return keys end
    local share, order, left, kept = {}, {}, max, {}
    for _, key in ipairs(keys) do
        local at = seenAt[key]
        if share[at] == nil then order[#order + 1], share[at] = at, 0 end
        share[at] = share[at] + 1
        spent()
    end
    table.sort(order, function(a, b) return a > b end)
    for _, at in ipairs(order) do
        share[at] = math.min(share[at], left)
        left = left - share[at]
    end
    for _, key in ipairs(keys) do
        local at = seenAt[key]
        if share[at] > 0 then
            share[at] = share[at] - 1
            kept[#kept + 1] = key
        end
        spent()
    end
    return kept
end

-- Reads ScanStore.lua's packed summary.
local function eachSummary(chunks, visit)
    for _, chunk in ipairs(type(chunks) == "table" and chunks or {}) do
        for id, unit in tostring(chunk):gmatch("(%d+):(%d+)") do visit(tonumber(id), tonumber(unit)) end
    end
end

-- What the replaced scan held that this one has no price for, each at its own scan's time. An item
-- whose min buyout was set aside as far too cheap counts at the level it was valued by.
local function lastSeen(job, current)
    local replaced, seen, times = job.replaced, newEntries(), {}
    local now = job.envelope.scannedAt
    local units, seenAt, items, versions = {}, {}, {}, {}
    local function keep(key, unit, at)
        job.spent()
        if type(at) ~= "number" or at > now or now - at > SEEN_SECONDS then return end
        if not (unit >= 1 and unit <= MAX_UNIT) then return end
        local id = floor(key / VERSION_KEY)
        if key == id * VERSION_KEY then
            -- An item that comes in versions is seen version by version.
            if job.prices[id] ~= nil or BBB:ItemRollsSuffixes(id) then return end
        elseif current.units[key] ~= nil then
            return
        end
        if units[key] == nil then
            local list = key == id * VERSION_KEY and items or versions
            list[#list + 1] = key
        elseif seenAt[key] >= at then
            return
        end
        units[key], seenAt[key] = unit, at
    end
    local scannedAt, levels = replaced.scannedAt, {}
    eachSummary(replaced.lowLevelsPacked, function(id, level) levels[id] = level end)
    eachSummary(replaced.priceSummaryPacked, function(id, unit)
        keep(id * VERSION_KEY, levels[id] or unit, scannedAt)
    end)
    eachEntry(replaced.versionsPacked, function(key, unit) keep(key, unit, scannedAt) end)
    local earlier = timesOf(replaced)
    eachEntry(replaced.seenPacked, function(key, unit, n) keep(key, unit, earlier[n]) end)

    local place = {}
    for _, keys in ipairs({ newest(items, seenAt, SEEN_ITEMS_MAX, job.spent),
        newest(versions, seenAt, math.max(0, VERSION_PAIRS_MAX - current.n), job.spent) }) do
        for _, key in ipairs(keys) do
            local at = seenAt[key]
            if place[at] == nil then
                times[#times + 1] = ("%.0f"):format(at)
                place[at] = #times
            end
            file(seen, key, units[key], place[at])
            job.spent()
        end
    end
    return seen, times
end

-- One entry's unit price and auctions in this scan, or nil. No version counts when one listing of
-- the item could not be read or the item's own price was withheld.
local function readOf(job, key)
    local unit, id = job.scan.units[key], floor(key / VERSION_KEY)
    if unit == nil or unit > MAX_UNIT or job.scan.gone[id] or job.prices[id] == nil then
        return nil
    end
    return unit, math.min(job.scan.counts[key] or 1, MAX_AUCTIONS)
end

-- Runs in the job's coroutine and writes into the envelope only at the end, if the store still
-- holds it.
local function build(job)
    local envelope, current = job.envelope, newEntries()
    for key in pairs(job.scan.units) do
        local unit, auctions = readOf(job, key)
        if unit and current.n < VERSION_PAIRS_MAX then file(current, key, unit, auctions) end
        job.spent()
    end
    local versionsPacked = pack(current, job.spent)
    local seenPacked, seenTimes = nil, nil
    if job.replaced then
        local seen, times = lastSeen(job, current)
        seenPacked = pack(seen, job.spent)
        seenTimes = seenPacked and table.concat(times, ",") or nil
    end
    local key = shared.localKeyOf(envelope, job.key)
    if key == nil then return end
    envelope.versionsPacked, envelope.seenPacked, envelope.seenTimes =
        versionsPacked, seenPacked, seenTimes
    local held = {}
    for _, each in pairs(BBB.db.global[shared.LOCAL_SCAN_STORE]) do
        if type(each) == "table" and (each.versionsPacked ~= nil or each.seenPacked ~= nil) then
            held[#held + 1] = each
        end
    end
    table.sort(held, function(a, b)
        return BBB.NormalizeStamp(a, "scannedAt") > BBB.NormalizeStamp(b, "scannedAt")
    end)
    for i = VERSIONS_KEEP + 1, #held do
        held[i].versionsPacked, held[i].seenPacked, held[i].seenTimes = nil, nil, nil
    end
    shared.scanVersionsStored(key, envelope)
end

-- The pass in flight, or nil. A newer store replaces it; a logout or /reload finishes it.
local running = nil

local function turn(job)
    if running ~= job then return end
    local clock = rawget(_G, "debugprofilestop")
    local startedAt = type(clock) == "function" and BBB.PlainValue(clock()) or nil
    job.count, job.clock, job.startedAt = 0, type(startedAt) == "number" and clock or nil, startedAt
    local ok, err = coroutine.resume(job.co)
    if not ok or coroutine.status(job.co) == "dead" then
        running = nil
        if not ok and type(BBB.NoteFault) == "function" then
            BBB.NoteFault("data", err, "scan versions")
        end
        return
    end
    if job.unbounded or not BBB.ClientAfter(0, function() turn(job) end) then
        job.unbounded = true
        return turn(job)
    end
end

--- Keeps the versions a scan read, and what `replaced` held that nothing prices now. Works in turns
--- of SCAN_WORK_BUDGET_MS; until the last one, the reads below answer from `scan` itself.
function shared.keepVersions(key, envelope, replaced, scan, prices)
    if type(envelope) ~= "table" or envelope.gameVersion ~= "forever" or type(prices) ~= "table"
        or shared.localKeyOf(envelope, key) == nil then
        return
    end
    local job = { key = key, envelope = envelope, replaced = replaced, scan = scan,
        prices = prices }
    local rowBudget = 4 * math.max(1, BBB.StoredBound(BBB.SCAN_ROWS_PER_TICK, 500))
    local budgetMs = BBB.StoredBound(BBB.SCAN_WORK_BUDGET_MS, 2)
    function job.spent()
        job.count = job.count + 1
        if job.unbounded then return end
        if job.count >= rowBudget then return coroutine.yield() end
        if job.clock and job.count % 32 == 0 then
            local now = BBB.PlainValue(job.clock())
            if type(now) ~= "number" or now - job.startedAt >= budgetMs then coroutine.yield() end
        end
    end
    job.co = coroutine.create(function() build(job) end)
    running = job
    if type(BBB.AddEventListener) == "function" then
        pcall(BBB.AddEventListener, BBB, "PLAYER_LOGOUT", "OnScanVersionsLogout", LOGOUT_PRIORITY)
    end
    if not BBB.ClientAfter(0, function() turn(job) end) then
        job.unbounded = true
        turn(job)
    end
end

--- /reload fires PLAYER_LOGOUT too.
function BBB:OnScanVersionsLogout()
    local job = running
    if job == nil then return end
    job.unbounded = true
    turn(job)
end

-- ── The reads ───────────────────────────────────────────────────────────────

-- The first item of each chunk. Weak keys, so no list is kept alive.
local firstItems = setmetatable({}, { __mode = "k" })

local function textOf(chunks, itemId)
    local first = firstItems[chunks]
    if first == nil then
        first = {}
        for i = 1, #chunks do
            first[i] = type(chunks[i]) == "string" and tonumber(chunks[i]:match("^ (%d+);")) or huge
        end
        firstItems[chunks] = first
    end
    local at = nil
    for i = 1, #first do
        if first[i] <= itemId then at = i end
    end
    local chunk = at and chunks[at]
    local _, from = (chunk or ""):find((" %d;"):format(itemId), 1, true)
    if not from then return nil end
    local stop = chunk:find(" ", from + 1, true)
    return chunk:sub(from + 1, (stop or #chunk + 1) - 1)
end

-- One item's `{ unit, mark }` by bonus list, decoded once while the list stands.
local memos = { versions = {}, seen = {} }
local function entriesOf(kind, chunks, itemId)
    if type(chunks) ~= "table" or type(itemId) ~= "number" or itemId < 1 or itemId >= 2 ^ 31
        or itemId ~= floor(itemId) then
        return nil
    end
    local memo = memos[kind]
    if not rawequal(memo.chunks, chunks) or memo.n >= MEMO_ITEMS then
        memo.chunks, memo.items, memo.n = chunks, {}, 0
    end
    local entries = memo.items[itemId]
    if entries == nil then
        local text = textOf(chunks, itemId)
        entries = text and {} or false
        for bonus, unit, mark in (text or ""):gmatch("(%d+):(%d+):(%d+)") do
            unit, mark = tonumber(unit), tonumber(mark)
            if unit >= 1 and unit <= MAX_UNIT and mark >= 1 then
                entries[tonumber(bonus)] = { unit, mark }
            end
        end
        memo.items[itemId], memo.n = entries, memo.n + 1
    end
    return entries or nil
end

-- The cheapest buyout of one version and its auctions, or nil.
function shared.versionPrice(envelope, itemId, bonus)
    if type(itemId) ~= "number" or type(bonus) ~= "number" then return nil end
    if running and rawequal(running.envelope, envelope) then
        return readOf(running, itemId * VERSION_KEY + bonus)
    end
    local entries = entriesOf("versions", envelope.versionsPacked, itemId)
    local entry = entries and entries[bonus]
    if entry == nil or bonus == 0 then return nil end
    return entry[1], entry[2]
end

-- Appends the bonus lists that have a price to `into` after `n`; answers the new length.
function shared.versionIds(envelope, itemId, into, n)
    if running and rawequal(running.envelope, envelope) then
        local suffixes = {}
        for i = 1, BBB:ItemSuffixList(itemId, suffixes) do
            local bonus = BBB:ItemSuffixBonus(itemId, suffixes[i])
            if bonus and readOf(running, itemId * VERSION_KEY + bonus) then
                n = n + 1
                into[n] = bonus
            end
        end
        return n
    end
    for bonus in pairs(entriesOf("versions", envelope.versionsPacked, itemId) or {}) do
        n = n + 1
        into[n] = bonus
    end
    return n
end

-- Packed, or in the pass still packing it.
function shared.versionsHeld(envelope)
    if running and rawequal(running.envelope, envelope) then
        for key in pairs(running.scan.units) do
            if readOf(running, key) then return true end
        end
        return false
    end
    return type(envelope.versionsPacked) == "table" and envelope.versionsPacked[1] ~= nil
end

-- The last price seen of one version and when. With `bonus` nil it is the item itself, from earlier
-- scans only. Nil past SEEN_SECONDS.
function shared.lastSeenPrice(envelope, itemId, bonus)
    local unit, at = bonus and shared.versionPrice(envelope, itemId, bonus), envelope.scannedAt
    if not unit then
        local entries = entriesOf("seen", envelope.seenPacked, itemId)
        local entry = entries and entries[bonus or 0]
        if entry == nil then return nil end
        local memo = memos.seen
        if memo.times == nil or not rawequal(memo.timesFor, envelope.seenTimes) then
            memo.times, memo.timesFor = timesOf(envelope), envelope.seenTimes
        end
        unit, at = entry[1], memo.times[entry[2]]
    end
    local now = BBB:ServerNow()
    if type(at) ~= "number" or type(now) ~= "number" or at > now or now - at > SEEN_SECONDS then
        return nil
    end
    return unit, at
end
