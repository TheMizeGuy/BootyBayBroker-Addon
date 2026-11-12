-- Pack.lua — pack v1, the one byte codec the live lanes share (docs/addon-design.md
-- decision 24): "BBP1", a kind byte, the kind's fields and a Fletcher-32 trailer;
-- unsigned LEB128 varints refused above 2^53 - 1; itemId-ascending, delta-coded rows.
-- Kind 1 is a PRICES chunk, kind 2 a scan snapshot. Two text forms: the `BBB1!` base64
-- paste string, and the addon-message escape of 0x00 and 0x01.
-- Invariants: the helper's encoder (pack.rs) and this decoder are one byte contract,
-- pinned by the hex vectors in test_pack.lua; every failure answers nil and a reason and
-- returns nothing partial; the checksum is sums only, identical under LuaJIT, PUC 5.1
-- and the client.
local _, BBB = ...

local Pack = {}
BBB.Pack = Pack

local MAGIC = "BBP1"
Pack.MAGIC = MAGIC
Pack.KIND_PRICES = 1
Pack.KIND_SCAN = 2
Pack.TEXT_PREFIX = "BBB1!"
Pack.MAX_BYTES = 4 * 1024 * 1024
Pack.MAX_STRING = 256
Pack.MAX_FIELDS = 16
Pack.MAX_ROWS = 200000
local MAX_SAFE = 2 ^ 53 - 1

local byte, char, floor = string.byte, string.char, math.floor

-- ── varints ───────────────────────────────────────────────────────────────────

local function isCount(n)
    return type(n) == "number" and n >= 0 and n <= MAX_SAFE and n == floor(n)
end

local function putVarint(out, n)
    if not isCount(n) then return false end
    repeat
        local low = n % 128
        n = (n - low) / 128
        if n > 0 then
            out[#out + 1] = char(low + 128)
        else
            out[#out + 1] = char(low)
        end
    until n == 0
    return true
end

-- Reads one varint at `pos`; answers the value and the next position, or nil.
local function getVarint(s, pos, len)
    local value, scale, i = 0, 1, pos
    while true do
        if i > len then return nil end
        local b = byte(s, i)
        value = value + (b % 128) * scale
        if value > MAX_SAFE then return nil end
        i = i + 1
        if b < 128 then return value, i end
        scale = scale * 128
        if i - pos > 8 then return nil end
    end
end

local function putString(out, s)
    if type(s) ~= "string" or #s > Pack.MAX_STRING then return false end
    if not putVarint(out, #s) then return false end
    out[#out + 1] = s
    return true
end

local function getString(s, pos, len)
    local n, nextPos = getVarint(s, pos, len)
    if not n or n > Pack.MAX_STRING then return nil end
    if nextPos + n - 1 > len then return nil end
    return s:sub(nextPos, nextPos + n - 1), nextPos + n
end

-- ── Fletcher-32 ───────────────────────────────────────────────────────────────
--
-- Words are consecutive byte pairs read big-endian; an odd final byte is the high
-- byte of a word whose low byte is zero. Both sums are reduced modulo 65535 every
-- word, so nothing here ever exceeds 2^17.
local function fletcher32(s, len)
    local s1, s2 = 0, 0
    local i = 1
    while i <= len do
        local hi = byte(s, i)
        local lo = (i + 1 <= len) and byte(s, i + 1) or 0
        s1 = (s1 + hi * 256 + lo) % 65535
        s2 = (s2 + s1) % 65535
        i = i + 2
    end
    return s2, s1
end

local function trailerBytes(s2, s1)
    return char(floor(s2 / 256), s2 % 256, floor(s1 / 256), s1 % 256)
end

local function seal(out)
    local body = table.concat(out)
    local s2, s1 = fletcher32(body, #body)
    return body .. trailerBytes(s2, s1)
end

-- ── encoders ──────────────────────────────────────────────────────────────────

-- Sorted, validated itemId list from a map or a row list; nil when any id is
-- not a positive safe integer or appears twice.
local function sortedIds(ids)
    table.sort(ids)
    local prev = 0
    for i = 1, #ids do
        local id = ids[i]
        if not isCount(id) or id <= 0 or id <= prev then return nil end
        prev = id
    end
    return ids
end

-- A PRICES chunk as the bridge reads it: `{ key=, gameVersion=, deliveryMode=,
-- downloadTime=, expiresAt=, observedAt=, token=, fields={...}, data={{...},...},
-- itemObservedAt={[id]=} }`. `fields[1]` must be "itemId" and every row's first cell
-- that item's id.
function Pack.encodePrices(chunk)
    if type(chunk) ~= "table" then return nil, "shape" end
    local fields = chunk.fields
    if type(fields) ~= "table" or #fields < 1 or #fields > Pack.MAX_FIELDS
        or fields[1] ~= "itemId" then
        return nil, "fields"
    end
    local data = chunk.data
    if type(data) ~= "table" or #data > Pack.MAX_ROWS then return nil, "rows" end
    local downloadTime = chunk.downloadTime
    if not isCount(downloadTime) then return nil, "downloadTime" end
    local expiresAt = chunk.expiresAt or 0
    if not isCount(expiresAt) then return nil, "expiresAt" end
    local observedAt = chunk.observedAt or 0
    if not isCount(observedAt) then return nil, "observedAt" end
    local observed = chunk.itemObservedAt
    if observed ~= nil and type(observed) ~= "table" then return nil, "itemObservedAt" end

    local byId, ids = {}, {}
    for i = 1, #data do
        local row = data[i]
        if type(row) ~= "table" then return nil, "row" end
        local id = row[1]
        if byId[id] ~= nil then return nil, "duplicate" end
        byId[id] = row
        ids[#ids + 1] = id
    end
    if not sortedIds(ids) then return nil, "itemId" end

    local out = { MAGIC, char(Pack.KIND_PRICES) }
    if not (putString(out, chunk.key) and putString(out, chunk.gameVersion or "")
        and putString(out, chunk.deliveryMode or "")
        and putVarint(out, downloadTime) and putVarint(out, expiresAt)
        and putVarint(out, observedAt) and putString(out, chunk.token or "")
        and putVarint(out, #fields)) then
        return nil, "header"
    end
    for i = 1, #fields do
        if not putString(out, fields[i]) then return nil, "fields" end
    end
    if not putVarint(out, #ids) then return nil, "rows" end
    local prev = 0
    for i = 1, #ids do
        local id = ids[i]
        local row = byId[id]
        if not putVarint(out, id - prev) then return nil, "itemId" end
        prev = id
        for f = 2, #fields do
            local cell = row[f]
            if cell == nil then cell = 0 end
            if not isCount(cell) then return nil, "cell" end
            if not putVarint(out, cell) then return nil, "cell" end
        end
        local ago = 0
        local at = observed and observed[id]
        if isCount(at) and at > 0 and at <= downloadTime then ago = downloadTime - at + 1 end
        if not putVarint(out, ago) then return nil, "observed" end
    end
    return seal(out)
end

-- A scan snapshot: `{ key=, gameVersion=, scannedAt=, prices={[itemId]=unitBuyout} }`.
function Pack.encodeScan(snapshot)
    if type(snapshot) ~= "table" then return nil, "shape" end
    local prices = snapshot.prices
    if type(prices) ~= "table" then return nil, "prices" end
    if not isCount(snapshot.scannedAt) then return nil, "scannedAt" end
    local ids = {}
    for id, unit in pairs(prices) do
        if not isCount(unit) or unit <= 0 then return nil, "buyout" end
        ids[#ids + 1] = id
    end
    if #ids > Pack.MAX_ROWS then return nil, "rows" end
    if not sortedIds(ids) then return nil, "itemId" end

    local out = { MAGIC, char(Pack.KIND_SCAN) }
    if not (putString(out, snapshot.key) and putString(out, snapshot.gameVersion or "")
        and putVarint(out, snapshot.scannedAt) and putVarint(out, #ids)) then
        return nil, "header"
    end
    local prev = 0
    for i = 1, #ids do
        local id = ids[i]
        if not (putVarint(out, id - prev) and putVarint(out, prices[id])) then
            return nil, "row"
        end
        prev = id
    end
    return seal(out)
end

-- ── decoders ──────────────────────────────────────────────────────────────────

-- A PRICES pack up to and including its token, ahead of the fields and rows, so a
-- reader can refuse a record by what it names before paying for what it carries.
local function decodePricesHead(s, pos, len)
    local rec = { kind = Pack.KIND_PRICES }
    rec.key, pos = getString(s, pos, len)
    if not rec.key then return nil, "key" end
    rec.gameVersion, pos = getString(s, pos, len)
    if not rec.gameVersion then return nil, "gameVersion" end
    rec.deliveryMode, pos = getString(s, pos, len)
    if not rec.deliveryMode then return nil, "deliveryMode" end
    rec.downloadTime, pos = getVarint(s, pos, len)
    if not rec.downloadTime then return nil, "downloadTime" end
    local expiresAt
    expiresAt, pos = getVarint(s, pos, len)
    if not expiresAt then return nil, "expiresAt" end
    if expiresAt > 0 then rec.expiresAt = expiresAt end
    local observedAt
    observedAt, pos = getVarint(s, pos, len)
    if not observedAt then return nil, "observedAt" end
    if observedAt > 0 then rec.observedAt = observedAt end
    rec.token, pos = getString(s, pos, len)
    if not rec.token then return nil, "token" end
    return rec, pos
end

local function decodePrices(s, pos, len)
    local rec
    rec, pos = decodePricesHead(s, pos, len)
    if not rec then return nil, pos end
    local fieldCount
    fieldCount, pos = getVarint(s, pos, len)
    if not fieldCount or fieldCount < 1 or fieldCount > Pack.MAX_FIELDS then
        return nil, "fields"
    end
    local fields = {}
    for i = 1, fieldCount do
        fields[i], pos = getString(s, pos, len)
        if not fields[i] then return nil, "fields" end
    end
    if fields[1] ~= "itemId" then return nil, "fields" end
    rec.fields = fields
    local count
    count, pos = getVarint(s, pos, len)
    if not count or count > Pack.MAX_ROWS then return nil, "rows" end
    local data, observed, anyObserved = {}, {}, false
    local prev = 0
    for r = 1, count do
        local delta
        delta, pos = getVarint(s, pos, len)
        if not delta or delta <= 0 then return nil, "itemId" end
        local id = prev + delta
        if id > MAX_SAFE then return nil, "itemId" end
        prev = id
        local row = { id }
        for f = 2, fieldCount do
            row[f], pos = getVarint(s, pos, len)
            if not row[f] then return nil, "cell" end
        end
        local ago
        ago, pos = getVarint(s, pos, len)
        if not ago then return nil, "observed" end
        if ago > 0 and ago - 1 <= rec.downloadTime then
            observed[id] = rec.downloadTime - (ago - 1)
            anyObserved = true
        end
        data[r] = row
    end
    rec.data = data
    if anyObserved then rec.itemObservedAt = observed end
    return rec, pos
end

local function decodeScan(s, pos, len)
    local rec = { kind = Pack.KIND_SCAN }
    rec.key, pos = getString(s, pos, len)
    if not rec.key then return nil, "key" end
    rec.gameVersion, pos = getString(s, pos, len)
    if not rec.gameVersion then return nil, "gameVersion" end
    rec.scannedAt, pos = getVarint(s, pos, len)
    if not rec.scannedAt then return nil, "scannedAt" end
    local count
    count, pos = getVarint(s, pos, len)
    if not count or count > Pack.MAX_ROWS then return nil, "rows" end
    local prices, prev = {}, 0
    for _ = 1, count do
        local delta, unit
        delta, pos = getVarint(s, pos, len)
        if not delta or delta <= 0 then return nil, "itemId" end
        unit, pos = getVarint(s, pos, len)
        if not unit or unit <= 0 then return nil, "buyout" end
        local id = prev + delta
        if id > MAX_SAFE then return nil, "itemId" end
        prev = id
        prices[id] = unit
    end
    rec.prices = prices
    rec.count = count
    return rec, pos
end

-- Decodes the ONE pack starting at `pos`; answers the record and the position after
-- its trailer, or nil and a reason.
local function decodeOne(s, pos, len)
    if len - pos + 1 < #MAGIC + 1 + 4 then return nil, "short" end
    if s:sub(pos, pos + #MAGIC - 1) ~= MAGIC then return nil, "magic" end
    local kind = byte(s, pos + #MAGIC)
    local rec, after
    if kind == Pack.KIND_PRICES then
        rec, after = decodePrices(s, pos + #MAGIC + 1, len)
    elseif kind == Pack.KIND_SCAN then
        rec, after = decodeScan(s, pos + #MAGIC + 1, len)
    else
        return nil, "kind"
    end
    if not rec then return nil, after end
    if after + 3 > len then return nil, "short" end
    local s2, s1 = fletcher32(s:sub(pos, after - 1), after - pos)
    if s:sub(after, after + 3) ~= trailerBytes(s2, s1) then return nil, "checksum" end
    return rec, after + 4
end

-- One pack, which must fill the whole string.
function Pack.decode(s)
    if type(s) ~= "string" then return nil, "type" end
    if #s > Pack.MAX_BYTES then return nil, "size" end
    local rec, after = decodeOne(s, 1, #s)
    if not rec then return nil, after end
    if after ~= #s + 1 then return nil, "trailing" end
    return rec
end

-- Every pack in the string, back to back; nil and a reason if any is bad.
function Pack.decodeAll(s)
    if type(s) ~= "string" then return nil, "type" end
    if #s > Pack.MAX_BYTES then return nil, "size" end
    local records, pos, len = {}, 1, #s
    while pos <= len do
        local rec, after = decodeOne(s, pos, len)
        if not rec then return nil, after end
        records[#records + 1] = rec
        pos = after
    end
    if #records == 0 then return nil, "empty" end
    return records
end

-- ── the paste text form ───────────────────────────────────────────────────────

local B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local B64_VALUE = {}
for i = 1, 64 do B64_VALUE[byte(B64, i)] = i - 1 end

local function base64Encode(s)
    local out = {}
    local len = #s
    local i = 1
    while i <= len do
        local a, b, c = byte(s, i, i + 2)
        local n = a * 65536 + (b or 0) * 256 + (c or 0)
        local c1 = floor(n / 262144)
        local c2 = floor(n / 4096) % 64
        local c3 = floor(n / 64) % 64
        local c4 = n % 64
        out[#out + 1] = B64:sub(c1 + 1, c1 + 1) .. B64:sub(c2 + 1, c2 + 1)
        if b then out[#out + 1] = B64:sub(c3 + 1, c3 + 1) end
        if c then out[#out + 1] = B64:sub(c4 + 1, c4 + 1) end
        i = i + 3
    end
    return table.concat(out)
end

local function base64Decode(s)
    local out, acc, bits = {}, 0, 0
    for i = 1, #s do
        local b = byte(s, i)
        -- '=' padding is skipped: tolerated at the end, never carrying data.
        if b ~= 61 then
            local v = B64_VALUE[b]
            if v == nil then return nil end
            acc = acc * 64 + v
            bits = bits + 6
            if bits >= 8 then
                bits = bits - 8
                local scale = 2 ^ bits
                local o = floor(acc / scale)
                out[#out + 1] = char(o)
                acc = acc - o * scale
            end
        end
    end
    return table.concat(out)
end

function Pack.encodeText(bytes)
    if type(bytes) ~= "string" then return nil, "type" end
    return Pack.TEXT_PREFIX .. base64Encode(bytes)
end

-- The pasted string's base64 body: prefix required, ASCII whitespace ignored. The six
-- bytes are spelled out rather than `%s`, which follows the C locale, so the helper's
-- mirror (pack.rs `decode_text`) can accept exactly this set.
local function textBody(text)
    if type(text) ~= "string" then return nil, "type" end
    local body = text:gsub("[ \t\n\v\f\r]+", "")
    if body:sub(1, #Pack.TEXT_PREFIX) ~= Pack.TEXT_PREFIX then return nil, "prefix" end
    body = body:sub(#Pack.TEXT_PREFIX + 1)
    if #body > Pack.MAX_BYTES * 2 then return nil, "size" end
    return body
end

-- The pasted string back to pack bytes.
function Pack.decodeText(text)
    local body, why = textBody(text)
    if not body then return nil, why end
    local bytes = base64Decode(body)
    if not bytes then return nil, "base64" end
    if #bytes == 0 then return nil, "empty" end
    return bytes
end

-- The longest a pack can run before a PRICES record's fields: the magic, the kind
-- byte, four strings and three varints, a varint at the nine bytes the reader allows.
local HEAD_MAX_BYTES = #MAGIC + 1 + 4 * (9 + Pack.MAX_STRING) + 3 * 9

-- The pasted string's FIRST pack by its head alone: its kind and, for a PRICES pack,
-- the record up to its token (decodePricesHead), with no field or row read and no
-- checksum proved; or nil and the reason Pack.decodeAll would give for that head. What
-- a paste is refused by before the rest is decoded.
function Pack.peekText(text)
    local body, why = textBody(text)
    if not body then return nil, why end
    -- The decoder skips `=` wherever it sits, so it is dropped before the cut.
    if body:find("=", 1, true) then body = body:gsub("=+", "") end
    local head = base64Decode(body:sub(1, math.ceil(HEAD_MAX_BYTES / 3) * 4))
    if not head then return nil, "base64" end
    local len = #head
    if len == 0 then return nil, "empty" end
    if len < #MAGIC + 1 + 4 then return nil, "short" end
    if head:sub(1, #MAGIC) ~= MAGIC then return nil, "magic" end
    local kind = byte(head, #MAGIC + 1)
    if kind == Pack.KIND_SCAN then return kind end
    if kind ~= Pack.KIND_PRICES then return nil, "kind" end
    local rec, failed = decodePricesHead(head, #MAGIC + 2, len)
    if not rec then return nil, failed end
    return kind, rec
end

-- ── the addon-message form ────────────────────────────────────────────────────

function Pack.escapeComm(bytes)
    if type(bytes) ~= "string" then return nil, "type" end
    return (bytes:gsub("[%z\1]", { ["\0"] = "\1\2", ["\1"] = "\1\1" }))
end

function Pack.unescapeComm(text)
    if type(text) ~= "string" then return nil, "type" end
    if text:find("%z") then return nil, "nul" end
    local out, i, len = {}, 1, #text
    while i <= len do
        local b = byte(text, i)
        if b == 1 then
            local n = byte(text, i + 1)
            if n == 1 then
                out[#out + 1] = "\1"
            elseif n == 2 then
                out[#out + 1] = "\0"
            else
                return nil, "escape"
            end
            i = i + 2
        else
            out[#out + 1] = char(b)
            i = i + 1
        end
    end
    return table.concat(out)
end

-- Exposed for the tests and for any lane that frames its own bytes.
Pack.fletcher32 = function(s) return fletcher32(s, #s) end
Pack.putVarint = putVarint
Pack.getVarint = function(s, pos) return getVarint(s, pos or 1, #s) end
