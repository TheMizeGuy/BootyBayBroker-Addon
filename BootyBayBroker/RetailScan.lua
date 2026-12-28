-- Retail's local prices and the separate whole-house reading for a signed-in app.
local _, BBB = ...
local R, shared = BBB._retailScan, BBB._scanShared
BBB._retailScan = nil
if not R or not shared then return end
shared.retail = R

local plain, floor = BBB.PlainValue, math.floor
local MAX_COPPER, MAX_KEYS = 10 ^ 12, 50000
local MAX_PENDING = 50000
local KEEP_MARKETS, SEEN_SECONDS = 2, 14 * 86400
local SLOTS, SLOT_BYTES, BOOK_BYTES = 127, 65536, 2 * 1024 * 1024

local function whole(n, limit)
    return type(n) == "number" and n >= 1 and n <= limit and n == floor(n)
end

function R.begin()
    return { row = {}, identity = { bonuses = {}, modifiers = {} }, units = {}, counts = {},
        keys = 0, indexes = {}, items = {}, lows = {}, cursor = 1, waiting = 0, pending = {} }
end

-- The signed-in scan. Only this visit can create one, never an earlier local summary.
local UPLOAD_ROWS = 700000
local UPLOAD_BYTES = 41943040
local UPLOAD_CHUNKS = 168
local INT4 = 2147483647

local function sameGrant(record)
    local notice = BBB:RetailScanCaptureFloor()
    return notice ~= nil and BBB:AppInfoRefusal() == nil and record.noticeAt == notice
        and record.generation == BBB:CollectionGeneration()
        and whole(record.scannedAt, 2 ^ 53 - 1) and record.scannedAt > notice
end

function R.checkStore()
    local g = BBB.db and BBB.db.global
    local held = g and g.retailScanUpload
    if held == nil then return end
    local ok, current = pcall(sameGrant, held)
    if ok and current and held.v == 1 and held.complete == true then return true end
    g.retailScanUpload = nil
end

local function here(visit, record)
    local now = BBB:ServerNow()
    return visit.manual and not visit.foreign and not visit.spoiled and sameGrant(record)
        and visit.startedAt == record.scannedAt and now and now >= visit.startedAt
        and BBB:RetailOwnScanMarket(visit.region) and BBB:GetUploadRegionKey() == visit.region
        and not BBB:RegionUnsettled() and record.region == visit.region:lower()
        and record.realm == BBB.PlausibleRealmName(BBB:GetUploadRealmName())
end

local function start(visit)
    local notice = BBB:RetailScanCaptureFloor()
    if not notice or not visit.startedAt or visit.startedAt <= notice then return end
    local ok, _, build, _, interface = BBB.ClientCallAll(rawget(_G, "GetBuildInfo"))
    if not ok then return end
    build, interface = tonumber(plain(build)), tonumber(plain(interface))
    local realm, version = BBB.PlausibleRealmName(BBB:GetUploadRealmName()), plain(BBB.version)
    if not whole(build, INT4) or not whole(interface, INT4) or interface ~= BBB.INTERFACE
        or type(version) ~= "string" or #version > 32 or not version:match("^%d+%.%d+%.%d+$")
        or not realm then return end
    local record = { v = 1, generation = BBB:CollectionGeneration(), noticeAt = notice,
        scannedAt = visit.startedAt, region = visit.region:lower(), realm = realm, clientBuild = build,
        clientInterface = interface, addonVersion = version, rows = 0, auctions = {}, identities = {} }
    if not here(visit, record) then return end
    visit.retail.capture = { record = record, size = 0, chunks = 0, count = 0, index = {}, delayed = {},
        lots = { bytes = 0, parts = {}, blocks = {} }, versions = { bytes = 0, parts = {}, blocks = {} } }
end

function R.startCapture(visit)
    pcall(start, visit)
end

-- A closed gate can discard this candidate but reopening it cannot start one.
function R.checkCapture(visit)
    local c = visit.retail and visit.retail.capture
    if not c then return end
    local ok, allowed = pcall(here, visit, c.record)
    if not ok or not allowed or visit.listingsSeen > UPLOAD_ROWS then
        visit.retail.capture = nil
        return
    end
    return c
end

-- Pack at most 64 KiB of rows at a time. Four blocks share one saved Lua literal.
local function flush(c, bucket, chunks, last)
    local blocks = bucket.blocks
    if bucket.bytes > 0 then
        blocks[#blocks + 1] = table.concat(bucket.parts)
        bucket.parts, bucket.bytes = {}, 0
    end
    if #blocks == 0 or (not last and #blocks < 4) then return true end
    if c.chunks >= UPLOAD_CHUNKS then return false end
    chunks[#chunks + 1] = table.concat(blocks)
    c.chunks, bucket.blocks = c.chunks + 1, {}
    return true
end

local function appendChunk(c, bucket, chunks, text)
    if #text > SLOT_BYTES or c.size + #text > UPLOAD_BYTES then return false end
    if bucket.bytes + #text > SLOT_BYTES and not flush(c, bucket, chunks) then return false end
    bucket.parts[#bucket.parts + 1] = text
    bucket.bytes, c.size = bucket.bytes + #text, c.size + #text
    return true
end

-- Use the actual listing fields, even where two different field sets price the same local key.
local function identityIndex(c, id, v)
    if not v or v.context > 255 then return -1 end
    if id == 82800 and (v.context ~= 0 or #v.bonuses > 0) then return -1 end
    for i = 1, #v.bonuses do if v.bonuses[i] > INT4 then return -1 end end
    local pairsText = {}
    for _, kind in ipairs(id == 82800 and R.petFields or R.gearFields) do
        local value = v.modifiers[kind]
        if value then
            pairsText[#pairsText + 1] = kind
            pairsText[#pairsText + 1] = value
        end
    end
    if v.context == 0 and #v.bonuses == 0 and #pairsText == 0 then return -1 end
    local text = id .. "," .. v.context .. "," .. table.concat(v.bonuses, ":")
        .. "," .. table.concat(pairsText, ":") .. ";"
    -- Avoid a rehash of the whole house in one frame.
    local slot = (id + (v.bonuses[1] or 0) + (v.modifiers[3] or 0)) % 257
    local byText = c.index[slot]
    if not byText then byText = {} c.index[slot] = byText end
    local index = byText[text]
    if index then return index end
    if not appendChunk(c, c.versions, c.record.identities, text) then return nil end
    c.count = c.count + 1
    byText[text] = c.count
    return c.count
end

local function addLot(scan, prefix, id, simple, version)
    local c = scan.capture
    local index = simple and 0 or identityIndex(c, id, version)
    if not index or not appendChunk(c, c.lots, c.record.auctions, prefix .. index .. ";") then
        scan.capture = nil
        return
    end
    c.record.rows = c.record.rows + 1
end

local function price(total, count)
    if not total then return false end
    return total == 0 or whole(floor(total / count), 99999999999)
end

function R.captureLot(scan, bandAt, index, id, count, buyout, bid, simple, version, waiting)
    if not id or not count or count == 0 or not price(buyout, count) or not price(bid, count)
        or (buyout == 0 and bid == 0) then
        scan.capture = nil
        return
    end
    local band = plain(BBB.ClientCall(bandAt, index))
    if not scan.capture or not whole(band, 4) then scan.capture = nil return end
    local text = ("%d,%d,%.0f,%.0f,%d,"):format(id, count, buyout, bid, band)
    if waiting then
        scan.capture.delayed[waiting] = text
    else
        addLot(scan, text, id, simple, version)
    end
end

function R.saveCapture(visit, envelope)
    local c = R.checkCapture(visit)
    if not c or not visit.sent or not visit.readFinished or visit.priceStop ~= "replicate-complete"
        or not visit.readAt or visit.readAt < visit.startedAt or visit.listingsSeen < 1
        or visit.readCursor ~= visit.listingsSeen or c.record.rows ~= visit.listingsSeen
        or BBB.PlausibleRealmName(envelope.realm) ~= c.record.realm or envelope.region ~= visit.region
        or envelope.gameVersion ~= "retail" or not envelope.complete or envelope.origin
        or envelope.scannedAt ~= visit.readAt or envelope.rowCount ~= c.record.rows
        or not flush(c, c.lots, c.record.auctions, true)
        or not flush(c, c.versions, c.record.identities, true) then
        return nil
    end
    local g = BBB.db.global
    local prior = g.retailScanUpload
    if type(prior) == "table" and sameGrant(prior) and prior.scannedAt >= visit.startedAt
        and prior.scannedAt <= BBB:ServerNow() then return nil end
    c.record.complete = true
    g.retailScanUpload = c.record
    return c.record.rows
end

local function exact(scan, key, unit)
    if not key or unit < 1 or unit > MAX_COPPER then return end
    local held = scan.units[key]
    if not held then
        if scan.keys >= MAX_KEYS then return end
        scan.keys = scan.keys + 1
    end
    if not held or unit < held then scan.units[key] = unit end
    scan.counts[key] = (scan.counts[key] or 0) + 1
end

-- Reused by the next listing. The amounts are totals, and a zero buyout means bids only.
function R.fold(visit, row, simple)
    local unit = floor(row[3] / row[2])
    if unit < 1 or unit > MAX_COPPER then return end
    if simple then
        R.keepLow(visit, row[1], unit)
    elseif row[6] then
        exact(visit.retail, row[6].key, unit)
    end
end

local function identity(scan, read, index, id)
    if not read then return nil end
    local ok, link = pcall(read, index)
    if not ok then return nil end
    if type(link) == "nil" then return nil, true end
    return R.identify(plain(link), id, scan.identity, scan.capture ~= nil)
end

function R.withhold(visit, id)
    local scan = visit.retail
    scan.waiting = scan.waiting - (scan.pending[id] or 0)
    scan.pending[id], visit.withheld[id] = nil, true
end

-- Keep the index and price for one later read of a loading link. Never ask the house again.
function R.listing(visit, index, id, count, buyout, bid, simple, linkAt, loaded)
    local scan, version, waiting = visit.retail, nil, nil
    if not simple then
        local loading = loaded == false
        if not loading then version, loading = identity(scan, linkAt, index, id) end
        -- A local price needs every version. The upload can still identify this listing.
        if visit.withheld[id] then return version end
        if not version and buyout > 0 then
            local n = #scan.indexes + 1
            if loading and n <= MAX_PENDING then
                waiting = n
                scan.indexes[n], scan.items[n], scan.lows[n] = index, id, floor(buyout / count)
                scan.waiting = scan.waiting + 1
                scan.pending[id] = (scan.pending[id] or 0) + 1
            else
                R.withhold(visit, id)
            end
        end
    end
    local row = scan.row
    -- The local price needs no time-left band, so it costs no extra client call.
    row[1], row[2], row[3], row[4], row[5], row[6] = id, count, buyout, bid, nil, version
    R.fold(visit, row, simple)
    return version, waiting
end

function R.retry(visit, linkAt)
    local scan = visit.retail
    local n = scan.cursor
    local id, version = scan.items[n], nil
    if not visit.withheld[id] or scan.capture then
        version = identity(scan, linkAt, scan.indexes[n], id)
    end
    if not visit.withheld[id] then
        if version then
            exact(scan, version.key, scan.lows[n])
            scan.waiting, scan.pending[id] = scan.waiting - 1, scan.pending[id] - 1
        else
            R.withhold(visit, id)
        end
    end
    if scan.capture then
        local prefix = scan.capture.delayed[n]
        scan.capture.delayed[n] = nil
        if prefix then addLot(scan, prefix, id, false, version) end
    end
    scan.cursor = n + 1
end

-- A key always goes in the same chunk, so a hover after a reload reads only one short string.
local function slot(key)
    local n = 0
    for i = 1, #key do n = (n * 31 + key:byte(i)) % SLOTS end
    return n + 1
end

local function chunkAt(chunks, index)
    local s = type(chunks) == "table" and rawget(chunks, index)
    if type(s) == "string" and #s <= SLOT_BYTES then return s end
    return ""
end

-- A positive mark counts listings. A negative mark dates an earlier sighting.
local function read(chunks, key)
    local s = chunkAt(chunks, slot(key))
    local _, pos = s:find(";" .. key .. "=", 1, true)
    if not pos then return nil end
    local unit, mark = s:match("^(%d+):(%-?%d+);", pos + 1)
    unit, mark = tonumber(unit), tonumber(mark)
    if whole(unit, MAX_COPPER) and mark then return unit, mark end
end

local function each(chunks, visit)
    if type(chunks) ~= "table" then return end
    local n = 0
    for i = 1, SLOTS do
        local text = chunkAt(chunks, i)
        for key, unit, mark in text:gmatch(";([gp]:[%d:]+)=(%d+):(%-?%d+)") do
            n = n + 1
            if n > MAX_KEYS then return end
            local id = BBB.RetailVariantItemId(key)
            unit, mark = tonumber(unit), tonumber(mark)
            if id and whole(unit, MAX_COPPER) and mark and slot(key) == i then
                visit(key, id, unit, mark)
            end
        end
    end
end

local function index(list, id, key)
    local keys = list[id]
    if not keys then keys = {} list[id] = keys end
    keys[#keys + 1] = key
end

-- A scan with no base-item price can consist entirely of gear and pets.
function R.held(envelope)
    return type(envelope) == "table" and envelope.complete == true and envelope.gameVersion == "retail"
        and type(envelope.retailPrices) == "table" and next(envelope.retailPrices) ~= nil
        and whole(envelope.retailPriced, MAX_KEYS)
end

local lists = setmetatable({}, { __mode = "k" })

local function build(visit, work)
    local scan, parts, sizes, total, kept = visit.retail, {}, {}, 0, 0
    local byItem, chunks = {}, {}
    local function append(key, unit, mark)
        if kept >= MAX_KEYS then return false end
        local i = slot(key)
        local text = (";%s=%.0f:%.0f"):format(key, unit, mark)
        local size = (sizes[i] or 1) + #text
        if size > SLOT_BYTES or total + #text > BOOK_BYTES then return false end
        local bucket = parts[i]
        if not bucket then bucket = {} parts[i] = bucket end
        bucket[#bucket + 1] = text
        sizes[i], total, kept = size, total + #text, kept + 1
        return true
    end
    for key, unit in pairs(scan.units) do
        local id = BBB.RetailVariantItemId(key)
        if id and not visit.withheld[id] and append(key, unit, scan.counts[key]) then
            index(byItem, id, key)
        end
        work()
    end
    scan.priced = kept
    local prior, now = shared.previousRetail(), visit.readAt
    if prior and whole(now, 2 ^ 53 - 1) and prior.scannedAt <= now then
        scan.prior = prior
        each(prior.retailPrices, function(key, id, unit, mark)
            local at = mark > 0 and prior.scannedAt or -mark
            if (not scan.units[key] or visit.withheld[id]) and whole(at, prior.scannedAt)
                and now - at <= SEEN_SECONDS then append(key, unit, -at) end
            work()
        end)
    end
    if kept == 0 then return end
    for i, bucket in pairs(parts) do
        chunks[i] = table.concat(bucket) .. ";"
        work()
    end
    scan.packed, lists[chunks] = chunks, byItem
end

-- Finish both summaries across frames before publishing either one.
function R.packer(visit, base)
    if visit.retail.keys == 0 and not shared.previousRetail() then return base end
    local packer, rows, due, left = {}, true, nil, 0
    local co = coroutine.create(function()
        build(visit, function()
            left = left - 1
            if left <= 0 or (due and left % 16 == 0 and due()) then coroutine.yield() end
        end)
    end)
    function packer:step(budget, overdue)
        if rows then
            if not base:step(budget, overdue) then return false end
            rows = false
            if budget < math.huge then return false end
        end
        left, due = budget, overdue
        local ok, reason = coroutine.resume(co)
        if not ok then
            if BBB.NoteFault then BBB.NoteFault("data", reason, "Retail scan") end
            return true
        end
        return coroutine.status(co) == "dead"
    end
    function packer:chunks() return base:chunks() end
    return packer
end

function shared.keepVersions(key, envelope, replaced, scan)
    if envelope.gameVersion ~= "retail" or not envelope.complete or not scan.packed
        or not shared.localKeyOf(envelope, key) or (scan.prior and not rawequal(replaced, scan.prior)) then
        return
    end
    envelope.retailPrices, envelope.retailPriced = scan.packed, scan.priced
    local saved = {}
    for _, other in pairs(BBB.db.global[shared.LOCAL_SCAN_STORE]) do
        if type(other) == "table" and other.retailPrices then saved[#saved + 1] = other end
    end
    table.sort(saved, function(a, b) return shared.madeAt(a) > shared.madeAt(b) end)
    for i = KEEP_MARKETS + 1, #saved do
        saved[i].retailPrices, saved[i].retailPriced = nil, nil
    end
end

function R.expiry(envelope, ends)
    if not ends or not R.held(envelope) then return nil end
    ends = math.min(ends, envelope.scannedAt + BBB.HELD_VERDICT_MAX_AGE_SECONDS)
    local now = BBB:ServerNow()
    if now and now < ends then return ends end
end

function R.open()
    local envelope, at, ends = shared.openRetail()
    ends = R.expiry(envelope, ends)
    if ends then return envelope.retailPrices, at, ends end
end

function R.price(chunks, key)
    local unit, count = read(chunks, key)
    if whole(count, 2147483647) then return unit, count end
end

function R.lists(chunks)
    if not chunks then return nil end
    local byItem = lists[chunks]
    if not byItem then
        byItem = {}
        each(chunks, function(key, id, _, count)
            if whole(count, 2147483647) then index(byItem, id, key) end
        end)
        lists[chunks] = byItem
    end
    return byItem
end

function R.lastSeen(key)
    local envelope = shared.previousRetail()
    if not envelope then return nil end
    local unit, mark = read(envelope.retailPrices, key)
    if not unit then return nil end
    local at = mark > 0 and envelope.scannedAt or -mark
    local now = BBB:ServerNow()
    if whole(at, envelope.scannedAt) and now and at <= now and now - at <= SEEN_SECONDS then
        return unit, at, true
    end
end
