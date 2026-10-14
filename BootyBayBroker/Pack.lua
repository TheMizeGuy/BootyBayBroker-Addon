-- Pack.lua — the one byte codec the live lanes share (pack v1).
--
-- Three lanes move price data without a /reload and without the website
-- (docs/superpowers/specs/2026-10-14-live-lanes.md): the string the desktop app
-- hands the player to paste in game, the scan snapshot one player offers a
-- guildmate over addon messages, and whatever a later lane needs to carry between
-- two BBB codebases. They all spell their payload through THIS file, so the Rust
-- encoder in the helper and the Lua decoder here are held to one byte-level
-- contract, pinned by the hex vectors in addon/tests/test_pack.lua.
--
-- THE SHAPE. A pack is `"BBP1"`, one kind byte, the kind's fields, and a
-- Fletcher-32 trailer over everything before it. Integers are unsigned LEB128
-- varints (7 bits a byte, low group first, continuation bit set on every byte but
-- the last) and are refused above 2^53 - 1, the largest integer a Lua number holds
-- exactly. A string is a varint length then its bytes. Rows are itemId-ascending
-- and the itemId is delta-coded, so a sorted market compresses to a byte or two a
-- row; a zero in any other column means "absent", which is what every price surface
-- already reads a zero as.
--
--   kind 1, a PRICES chunk (what the desktop renders into AppData.lua):
--     key, gameVersion, deliveryMode ("" or "continuous"), downloadTime,
--     expiresAt (0 = absent), observedAt (0 = absent), token ("" = absent),
--     fieldCount, fields (the first is "itemId"), count,
--     count × [ itemIdDelta, (fieldCount - 1) raw columns, observedAgo ]
--     where observedAgo is downloadTime - itemObservedAt + 1, so 1 is an item
--     observed at the download instant and 0 means no stamp at all. observedAt is
--     the chunk's own stamp, the one the file line carries beside downloadTime; token
--     is the desktop app install's paste token (APP_INFO.pasteToken).
--   kind 2, a SCAN snapshot (the scan-fresh source, itemId -> unit buyout):
--     key, gameVersion, scannedAt, count, count × [ itemIdDelta, unitBuyout ]
--
-- TWO TEXT FORMS, because the two transports forbid different bytes. The paste
-- string is `BBB1!` then standard base64 (RFC 4648 alphabet, no padding) of one or
-- more packs back to back; ASCII whitespace (space, tab, LF, VT, FF, CR) anywhere is
-- ignored, so a wrapped paste still decodes. The addon-message form keeps every byte
-- but NUL, which the client refuses: 0x01 becomes 0x01 0x01 and 0x00 becomes 0x01 0x02.
--
-- EVERYTHING FAILS CLOSED. A bad magic, an unknown kind, a varint past the bound, a
-- string past its cap, a row count past the cap, a non-ascending itemId, a short
-- buffer or a trailer mismatch answers nil and a reason; nothing partial is
-- returned. No `bit` library and no multiplication past 2^53: the checksum is
-- Fletcher-32, which is sums only, so it runs identically under LuaJIT, PUC 5.1 and
-- the client.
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

local function decodePrices(s, pos, len)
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
        if b == 61 then
            -- '=' padding: tolerated at the end, never carrying data.
        else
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

-- The pasted string back to pack bytes: prefix required, ASCII whitespace ignored.
-- The six bytes are spelled out rather than `%s`, which follows the C locale, so the
-- helper's mirror (pack.rs `decode_text`) can accept exactly this set.
function Pack.decodeText(text)
    if type(text) ~= "string" then return nil, "type" end
    local body = text:gsub("[ \t\n\v\f\r]+", "")
    if body:sub(1, #Pack.TEXT_PREFIX) ~= Pack.TEXT_PREFIX then return nil, "prefix" end
    body = body:sub(#Pack.TEXT_PREFIX + 1)
    if #body > Pack.MAX_BYTES * 2 then return nil, "size" end
    local bytes = base64Decode(body)
    if not bytes then return nil, "base64" end
    if #bytes == 0 then return nil, "empty" end
    return bytes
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
