-- FarmDocuments.lua — WoW Forever only: the reader of the farm documents the desktop app writes
-- into AppData.lua (FARM_YIELDS, FARM_ROUTES, CHEST_PLACES, FARM_INSTANCES, FARM_OFF), whose text Bridge.lua
-- holds in memory alone. Here: the one envelope every document passes before anything else,
-- the route, chest and off-list decoders, which copy of each document is in use (the delivered
-- one, only beside a delivered off list and where its part is on and its surface can draw,
-- unless the data file beside the addon holds a newer date or the delivered one is refused)
-- and the off list over whichever copy is, which only removes. FarmYields.lua, FarmRoute.lua
-- and ChestMarks.lua each ask for their copy on their own first use, so nothing is decoded at
-- load or earlier than today's code decodes it, and a delivered text is let go once its
-- document is settled; a route document is read at login only as far as its header and where
-- its lines lie, each line decoded when its route is first needed (FarmRoute.lua), so its
-- text stays with the routes. A landmass Ferryman walks otherwise loses its routes alone, and
-- a delivery the desktop app has not refreshed for STALE_SECONDS is used for nothing. /bbb
-- status asks for one row a document. A document reaches it from the login file alone: a
-- farm line once the first reader's login work began is refused as live. It reads no client
-- answer but the game version and the server's clock.
local _, BBB = ...

local type, ipairs, pairs, pcall, tonumber, rawget = type, ipairs, pairs, pcall, tonumber, rawget
local find, sub, byte, char, gmatch = string.find, string.sub, string.byte, string.char, string.gmatch
local concat, floor = table.concat, math.floor

-- The bounds of the four documents, each in one place: the envelope's (the wire's section 1),
-- the route document's (addon/tests/tools/farm_routes/FORMAT.md), the chest document's
-- (addon/tests/tools/chest_marks/README.md) and the off list's.
local D = {
    TYPES = {
        FARM_YIELDS = { magic = "farmyields 1", cap = 1048576 },
        FARM_ROUTES = { magic = "farmroutes 1", cap = 4194304 },
        CHEST_PLACES = { magic = "chestplaces 1", cap = 1048576 },
        FARM_INSTANCES = { magic = "farminstances 1", cap = 1048576 },
        FARM_OFF = { magic = "farmoff 1", cap = 65536 },
    },
    ORDER = { "FARM_YIELDS", "FARM_ROUTES", "CHEST_PLACES", "FARM_INSTANCES", "FARM_OFF" },
    -- Anything but LF and printable ASCII, and the double quote, the backslash and "]": a class
    -- of two items, then the three bytes found plain, faster than one class of them all.
    UNPRINTABLE = "[^\n -~]", PLAIN_FORBIDDEN = { '"', "\\", "]" },
    ID_MAX = 2147483647,
    R = {
        MAGIC = "farmroutes 1", HEADER = { "edition", "generated", "builder", "floor", "walking", "zones", "routes" },
        MAX_BYTES = 4194304, MAX_LINE = 65536, MAX_HEADER = 1024, MAX_ZONES = 200, MAX_LINES = 809,
        MAX_SPOTS = 400, MAX_KINDS = 8, MAX_POINTS = 2000, LAP_MAX = 86400, UNITS_MAX = 1e9, CLEAR_CAP = 999,
        FLOOR = 3, SIZES = { tight = 1, medium = 2, wide = 3 },
    },
    C = {
        MAGIC = "chestplaces 1", HEADER = { "edition", "generated", "builder", "floor", "kinds" },
        MAX_BYTES = 1048576, MAX_LINE = 8192, MAX_HEADER = 1024, SETS_MAX = 200, MAX_LINES = 207,
        SET_MAX = 400, MARKS_MAX = 4000, NAME_MAX = 40, GRID = 10000,
        OPENS = { open = 0, lockpicking = 1 },
    },
    I = {
        MAGIC = "farminstances 1",
        HEADER = { "edition", "generated", "to", "capture", "floor", "rows" },
        MAX_BYTES = 1048576, MAX_LINE = 4096, MAX_ROWS = 512, MAX_LINES = 520,
        GENERATED_MAX = 4102444800, MAP_MAX = 65535, LEVEL_MAX = 255, PACE_MAX = 30000,
        COPPER_MAX = 10000000, UNITS_MAX = 100000000, FLAGS_MAX = 65535,
        STEADY_CAP = 16, RARE_CAP = 4, BOUND_CAP = 48, FIELDS = 14,
        ADJ = { [100] = true, [90] = true, [75] = true, [50] = true },
    },
    O = {
        MAGIC = "farmoff 1", HEADER = { "edition", "generated", "parts", "farms", "routes", "chests" },
        MAX_BYTES = 65536, GENERATED_MAX = 4102444800, FARM_MAP_MAX = 65535,
        PARTS = { yields = 1, routes = 2, chests = 3, page = 4 }, KINDS = { k = true, m = true, h = true },
    },
}

-- A name's bytes that stand as themselves in a chest document: letters, the space, the
-- apostrophe and the hyphen. Every other byte is written %HH.
D.PLAIN = { [32] = true, [39] = true, [45] = true }
for b = 65, 90 do D.PLAIN[b] = true end
for b = 97, 122 do D.PLAIN[b] = true end

-- The hand-off Bridge.lua leaves (the delivered text by type, the word a refused line left,
-- the lines refused as live), taken at load so no other addon finds it.
local bridge = rawget(BBB, "_farmDocumentsBridge")
BBB._farmDocumentsBridge = nil
if type(bridge) ~= "table" then bridge = { held = {}, refused = {}, live = {} } end

-- The decisions made: each document's copy in use, its date and its refusal word.
local S = { status = {}, offRead = false, off = nil }

-- ── Spelling ────────────────────────────────────────────────────────────────

-- A whole number in [lo, hi] spelled as one (no sign, no leading zero but "0", at most ten
-- digits), else nil.
function D.int(text, lo, hi)
    if type(text) ~= "string" or text == "" or #text > 10 or find(text, "[^0-9]") then return nil end
    if #text > 1 and byte(text, 1) == 48 then return nil end
    local n = tonumber(text)
    if n < lo or n > hi then return nil end
    return n
end

-- A figure with one decimal over lo and under hi, kept as written ("61.2"), else nil.
function D.tenths(text, lo, hi)
    if type(text) ~= "string" then return nil end
    local whole = text:match("^([0-9]+)%.[0-9]$")
    if whole == nil or #whole > 10 or (#whole > 1 and byte(whole, 1) == 48) then return nil end
    local v = tonumber(text)
    if not (v > lo and v < hi) then return nil end
    return text
end

-- A comma list of whole numbers in [lo, hi], or nil: the field is read once for its spelling,
-- then its numbers.
function D.ints(field, lo, hi)
    if field == "" then return {} end
    if find(field, "[^0-9,]") or find(field, ",,", 1, true) or byte(field, 1) == 44 or byte(field, -1) == 44
        or find(field, "%f[0-9]0[0-9]") or find(field, "[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]") then
        return nil
    end
    local out, n = {}, 0
    for piece in gmatch(field, "[0-9]+") do
        local v = tonumber(piece)
        if v < lo or v > hi then return nil end
        n = n + 1
        out[n] = v
    end
    return out
end

-- `text` cut at every `sep`, empty pieces kept; with `most`, into that many pieces at most,
-- the last holding the rest, so a field count past it is still told and the rest never cut.
function D.split(text, sep, most)
    local out, from, n = {}, 1, 0
    while true do
        local at = (most == nil or n < most - 1) and find(text, sep, from, true) or nil
        n = n + 1
        if at == nil then
            out[n] = sub(text, from)
            return out
        end
        out[n] = sub(text, from, at - 1)
        from = at + 1
    end
end

-- Whether `s` is `n` lower-case hex digits.
function D.hex(s, n)
    return type(s) == "string" and #s == n and not find(s, "[^0-9a-f]")
end

-- Whether text is a calendar day spelled YYYY-MM-DD.
function D.realDay(text)
    if type(text) ~= "string" then return false end
    local y, m, d = text:match("^([0-9][0-9][0-9][0-9])%-([0-9][0-9])%-([0-9][0-9])$")
    if y == nil then return false end
    y, m, d = tonumber(y), tonumber(m), tonumber(d)
    local feb = (y % 4 == 0 and (y % 100 ~= 0 or y % 400 == 0)) and 29 or 28
    local days = { 31, feb, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 }
    return y >= 1 and m >= 1 and m <= 12 and d >= 1 and d <= days[m]
end

-- The UTC day of a stamp in seconds, YYYY-MM-DD.
function D.day(seconds)
    if type(seconds) ~= "number" then return nil end
    local z = floor(seconds / 86400) + 719468
    local era = floor(z / 146097)
    local doe = z - era * 146097
    local yoe = floor((doe - floor(doe / 1460) + floor(doe / 36524) - floor(doe / 146096)) / 365)
    local doy = doe - (365 * yoe + floor(yoe / 4) - floor(yoe / 100))
    local mp = floor((5 * doy + 2) / 153)
    local m = mp < 10 and mp + 3 or mp - 9
    local y = yoe + era * 400 + (m <= 2 and 1 or 0)
    return ("%04d-%02d-%02d"):format(y, m, doy - floor((153 * mp + 2) / 5) + 1)
end

-- Whether `a` comes before `b` byte by byte (the client's string order is its locale's).
function D.less(a, b)
    for i = 1, (#a < #b and #a or #b) do
        local x, y = byte(a, i), byte(b, i)
        if x ~= y then return x < y end
    end
    return #a < #b
end

-- The characters of strict UTF-8 `s` (no overlong form, surrogate or code past U+10FFFF), or nil.
function D.utf8(s)
    local i, n, count = 1, #s, 0
    while i <= n do
        local c = byte(s, i)
        local need
        local lo, hi = 0x80, 0xBF
        if c < 0x80 then
            need = 0
        elseif c >= 0xC2 and c <= 0xDF then
            need = 1
        elseif c >= 0xE0 and c <= 0xEF then
            need = 2
            if c == 0xE0 then lo = 0xA0 elseif c == 0xED then hi = 0x9F end
        elseif c >= 0xF0 and c <= 0xF4 then
            need = 3
            if c == 0xF0 then lo = 0x90 elseif c == 0xF4 then hi = 0x8F end
        else
            return nil
        end
        for k = 1, need do
            local x = byte(s, i + k)
            if x == nil or x < (k == 1 and lo or 0x80) or x > (k == 1 and hi or 0xBF) then return nil end
        end
        i, count = i + need + 1, count + 1
    end
    return count
end

-- A kind's name as the map addon takes a label and the builder writes one: 1 to NAME_MAX
-- characters of UTF-8 with no control byte, no "|", no digit and no space at either end.
function D.plainName(name)
    local chars = D.utf8(name)
    if chars == nil or chars < 1 or chars > D.C.NAME_MAX then return false end
    if find(name, "[%z\1-\31\127|0-9]") then return false end
    return byte(name, 1) ~= 32 and byte(name, -1) ~= 32
end

-- A name field back to the name, or nil: a byte that may stand plain written %HH, a misspelt
-- %HH, bytes that are no UTF-8 or a name that is no plain label are refused, so a name has one
-- spelling. A field longer than the longest name spelt (NAME_MAX characters of four bytes,
-- each written %HH) is refused before it is read.
function D.nameRead(text)
    if #text > D.C.NAME_MAX * 12 then return nil end
    local raw, i, n = {}, 1, #text
    while i <= n do
        local c = byte(text, i)
        if c == 37 then
            local h = sub(text, i + 1, i + 2)
            if not find(h, "^[0-9A-F][0-9A-F]$") then return nil end
            local v = tonumber(h, 16)
            if D.PLAIN[v] then return nil end
            raw[#raw + 1] = char(v)
            i = i + 3
        elseif D.PLAIN[c] then
            raw[#raw + 1] = char(c)
            i = i + 1
        else
            return nil
        end
    end
    local name = concat(raw)
    return D.plainName(name) and name or nil
end

-- `text`'s lines, the final LF its last line's end (the caller has found it): nil and
-- "lines" past `maxLines` lines, or "character" at an empty line or one ending in a space, whichever
-- comes first.
function D.cut(text, maxLines)
    local out, from, last = {}, 1, #text - 1
    while true do
        local at = find(text, "\n", from, true)
        if at == nil or at > last then at = last + 1 end
        local line = sub(text, from, at - 1)
        if #out >= maxLines then return nil, "lines" end
        if line == "" or byte(line, -1) == 32 then return nil, "character" end
        out[#out + 1] = line
        if at > last then return out end
        from = at + 1
    end
end

-- The header lines after the magic, each "key=value" in `keys`' order, or nil.
function D.header(lines, keys, maxHeader)
    local head = {}
    for i, key in ipairs(keys) do
        local line = lines[i + 1] or ""
        local eq = find(line, "=", 1, true)
        if (maxHeader and #line > maxHeader) or not eq or sub(line, 1, eq - 1) ~= key then return nil end
        head[key] = sub(line, eq + 1)
    end
    return head
end

-- Whether `text` holds a byte the envelope refuses.
function D.forbidden(text)
    if find(text, D.UNPRINTABLE) then return true end
    for _, b in ipairs(D.PLAIN_FORBIDDEN) do
        if find(text, b, 1, true) then return true end
    end
    return false
end

-- The whole-document rules every document shares, before its lines: nil and the word, or the
-- lines.
function D.lines(text, maxBytes, maxLines, magic)
    if type(text) ~= "string" then return nil, "magic" end
    if #text > maxBytes then return nil, "size" end
    if D.forbidden(text) then return nil, "character" end
    if byte(text, -1) ~= 10 then return nil, "end" end
    local lines, why = D.cut(text, maxLines)
    if lines == nil then return nil, why end
    if lines[1] ~= magic then return nil, "magic" end
    return lines
end

-- ── The envelope ────────────────────────────────────────────────────────────

--- The envelope of the wire's section 1, the same for the four types: true, or false and the
--- word ("size", "character", "magic", "edition"). Pure.
function D.envelope(dataType, text)
    local t = D.TYPES[dataType]
    if t == nil or type(text) ~= "string" then return false, "magic" end
    if #text > t.cap then return false, "size" end
    if D.forbidden(text) then return false, "character" end
    local first = find(text, "\n", 1, true)
    if sub(text, 1, (first or #text + 1) - 1) ~= t.magic then return false, "magic" end
    local second = first and sub(text, first + 1, (find(text, "\n", first + 1, true) or #text + 1) - 1)
    if second ~= "edition=forever" then return false, "edition" end
    return true
end

-- ── The route document ──────────────────────────────────────────────────────

-- A walking header, "<landmass>:<digest>" rising by landmass, as { [landmass] = digest }, or nil.
function D.walkingOf(text)
    local walking, last = {}, nil
    if text == "" then return walking end
    for _, part in ipairs(D.split(text, ",")) do
        local m, digest = part:match("^([01]):(.*)$")
        m = tonumber(m)
        if m == nil or not D.hex(digest, 64) or (last ~= nil and m <= last) then return nil end
        walking[m], last = digest, m
    end
    return walking
end

-- A spot's ores, "+"-joined item ids: the first MAX_KINDS of them, whether any piece is
-- misspelt, how many pieces there are and whether one is twice. Every piece is read for its
-- spelling before the count is held to its bound, as the builder reads it; past the bound none
-- is kept.
function D.kinds(field)
    local kinds, seen, bad, twice, n, from = {}, {}, false, false, 0, 1
    if field == "" then return kinds, false, 0, false end
    while from do
        local at = find(field, "+", from, true)
        local v = D.int(sub(field, from, at and at - 1 or #field), 1, D.ID_MAX)
        n = n + 1
        if v == nil then
            bad = true
        else
            if seen[v] then twice = true end
            seen[v] = true
            if n <= D.R.MAX_KINDS then kinds[n] = v end
        end
        from = at and at + 1
    end
    return kinds, bad, n, twice
end

-- One route line's fields into its record, or nil and why it is dropped: range, cap, shape or
-- yield, as the builder's own decoder answers it.
function D.route(f)
    local R = D.R
    local lap, clearance = D.tenths(f[4], 0, R.LAP_MAX), D.int(f[5], 0, R.CLEAR_CAP)
    if lap == nil or clearance == nil then return nil, "range" end
    local entries = f[6] ~= "" and D.split(f[6], ",", R.MAX_SPOTS + 1) or {}
    if #entries > R.MAX_SPOTS then return nil, "cap" end
    local spots, named, places, twoOnOne = {}, {}, {}, false
    for i, e in ipairs(entries) do
        local p = D.split(e, ":", 4)
        if #p ~= 3 then return nil, "range" end
        local x, y = D.int(p[1], 0, 10000), D.int(p[2], 0, 10000)
        local kinds, bad, count, twice = D.kinds(p[3])
        if x == nil or y == nil or bad then return nil, "range" end
        if count > R.MAX_KINDS then return nil, "cap" end
        if count == 0 or twice then return nil, "shape" end
        local key = x * 10001 + y
        if places[key] then twoOnOne = true end
        places[key] = true
        for _, v in ipairs(kinds) do named[v] = true end
        spots[i] = { x = x, y = y, kinds = kinds }
    end
    local trail = D.ints(f[7], 0, 10000)
    if trail == nil then return nil, "range" end
    if #trail > 2 * R.MAX_POINTS then return nil, "cap" end
    local n = floor(#trail / 2)
    local at, stops = D.ints(f[8], 1, n > 1 and n or 1), D.ints(f[9], 1, n - 1 > 1 and n - 1 or 1)
    if at == nil or stops == nil then return nil, "range" end
    if #spots < 2 or #trail % 2 ~= 0 or n < 3 or trail[1] ~= trail[#trail - 1] or trail[2] ~= trail[#trail]
        or #at ~= #spots or at[1] ~= 1 or twoOnOne or #stops < 2 or stops[1] ~= 1 or stops[#stops] > n - 1 then
        return nil, "shape"
    end
    local isStop = {}
    for k = 1, #stops do
        if k > 1 and stops[k] <= stops[k - 1] then return nil, "shape" end
        isStop[stops[k]] = true
    end
    for k, spot in ipairs(spots) do
        local a = at[k]
        if (k > 1 and a <= at[k - 1]) or trail[2 * a - 1] ~= spot.x or trail[2 * a] ~= spot.y or not isStop[a] then
            return nil, "shape"
        end
    end
    local units = {}
    for _, e in ipairs(f[10] ~= "" and D.split(f[10], ",") or {}) do
        local p = D.split(e, ":", 3)
        local item = #p == 2 and D.int(p[1], 1, D.ID_MAX) or nil
        local u = item ~= nil and D.tenths(p[2], 0, R.UNITS_MAX) or nil
        if u == nil or not named[item] or (#units > 0 and item <= units[#units][1]) then return nil, "yield" end
        units[#units + 1] = { item, u }
    end
    if #units == 0 then return nil, "yield" end
    return { id = f[3], lap = lap, clearance = clearance, spots = spots, trail = trail, at = at, stops = stops,
        yield = units }
end

--- Decode a route document: { generated, floor, walking = { [landmass] = digest }, zones = {
--- { uiMap, landmass, routes } }, dropped, reasons }, or nil and the refusal's word, the rules
--- and words of the builder's own decoder (addon/tests/tools/farm_routes/FORMAT.md).
function D.routes(text)
    local R = D.R
    local lines, why = D.lines(text, R.MAX_BYTES, R.MAX_LINES, R.MAGIC)
    if lines == nil then return nil, why end
    local head = D.header(lines, R.HEADER, R.MAX_HEADER)
    if head == nil then return nil, "header" end
    if head.edition ~= "forever" then return nil, "edition" end
    local floorOf = D.int(head.floor, R.FLOOR, D.ID_MAX)
    local nz, nr = D.int(head.zones, 0, R.MAX_ZONES), D.int(head.routes, 0, 3 * R.MAX_ZONES)
    local walking = D.walkingOf(head.walking)
    if walking == nil or not D.realDay(head.generated) or not D.hex(head.builder, 16)
        or floorOf == nil or nz == nil or nr == nil then
        return nil, "header"
    end
    if nr > 3 * nz then return nil, "count" end
    local first = #R.HEADER + 2
    local last = first + nz + nr
    if #lines ~= last then return nil, "count" end
    if sub(lines[last], 1, 4) ~= "end " then return nil, "end" end
    if D.int(sub(lines[last], 5), 0, R.MAX_LINES) ~= nz + nr then return nil, "count" end
    local zones, by, used = {}, {}, {}
    for i = first, first + nz - 1 do
        local f = D.split(lines[i], ";", 4)
        local ui = (#f == 3 and f[1] == "z") and D.int(f[2], 1, D.ID_MAX) or nil
        local land = ui ~= nil and D.int(f[3], 0, 1) or nil
        if land == nil or walking[land] == nil then return nil, "zone" end
        if #zones > 0 and ui <= zones[#zones].uiMap then return nil, "order" end
        local zone = { uiMap = ui, landmass = land, routes = {} }
        by[ui], used[land] = zone, true
        zones[#zones + 1] = zone
    end
    for m in pairs(walking) do
        if not used[m] then return nil, "header" end
    end
    local dropped, reasons, seen, prev = 0, {}, {}, nil
    for i = first + nz, last - 1 do
        local line = lines[i]
        -- The tag, the zone and the size alone, for the order of the lines; the fields only once
        -- the line is within its bound.
        local f = D.split(line, ";", 4)
        local ui = (#f > 2 and f[1] == "r") and D.int(f[2], 1, D.ID_MAX) or nil
        if ui ~= nil and by[ui] == nil then return nil, "zone" end
        local rank = ui ~= nil and R.SIZES[f[3]] or nil
        if rank ~= nil then
            local key = ui * 4 + rank
            if seen[key] then return nil, "duplicate" end
            if prev ~= nil and key < prev then return nil, "order" end
            seen[key], prev = true, key
        end
        local route, dropWhy
        if #line > R.MAX_LINE then
            dropWhy = "length"
        elseif rank == nil then
            dropWhy = "fields"
        else
            f = D.split(line, ";", 11)
            if #f ~= 10 then
                dropWhy = "fields"
            else
                route, dropWhy = D.route(f)
            end
        end
        if route == nil then
            dropped = dropped + 1
            reasons[dropWhy] = (reasons[dropWhy] or 0) + 1
        else
            local held = by[ui].routes
            held[#held + 1] = route
        end
    end
    return { generated = head.generated, floor = floorOf, walking = walking, zones = zones, dropped = dropped,
        reasons = reasons }
end

-- A route document's header alone, read before its lines and held to the decoder's header
-- rules: { generated, walking, routes }, or nil where it does not read.
function D.routeHead(text)
    local R = D.R
    local nl = find(text, "\n", 1, true)
    if nl == nil or sub(text, 1, nl - 1) ~= R.MAGIC then return nil end
    local head, from = {}, nl + 1
    for _, key in ipairs(R.HEADER) do
        nl = find(text, "\n", from, true)
        if nl == nil then return nil end
        local line = sub(text, from, nl - 1)
        local eq = find(line, "=", 1, true)
        if #line > R.MAX_HEADER or not eq or sub(line, 1, eq - 1) ~= key then return nil end
        head[key], from = sub(line, eq + 1), nl + 1
    end
    local walking = D.walkingOf(head.walking)
    local nz, nr = D.int(head.zones, 0, R.MAX_ZONES), D.int(head.routes, 0, 3 * R.MAX_ZONES)
    if head.edition ~= "forever" or walking == nil or not D.realDay(head.generated)
        or not D.hex(head.builder, 16) or D.int(head.floor, R.FLOOR, D.ID_MAX) == nil
        or nz == nil or nr == nil or nr > 3 * nz then
        return nil
    end
    return { generated = head.generated, walking = walking, routes = nr }
end

-- The landmasses a route document walks, by the number its walking header gives them.
D.LANDMASS = { [0] = "Eastern Kingdoms", [1] = "Kalimdor" }

--- A route document's lines found and held to every rule D.routes holds the whole document to,
--- no route line decoded: { generated, floor, walking, zones = { { uiMap, landmass, routes =
--- { { id, from, to } } } }, routes, dropped } (a route line by its first and last byte; `routes`
--- the route lines it holds, `dropped` those left out for their length or their fields, as
--- D.routes drops them), or nil and the word D.routes refuses the document with. Read only off
--- a text the envelope passed: the characters are not read again.
function D.routeIndex(text)
    local R = D.R
    if type(text) ~= "string" then return nil, "magic" end
    if #text > R.MAX_BYTES then return nil, "size" end
    if byte(text, -1) ~= 10 then return nil, "end" end
    local starts, ends, n, from = {}, {}, 0, 1
    while from <= #text do
        local at = find(text, "\n", from, true)
        if n >= R.MAX_LINES then return nil, "lines" end
        if at == from or byte(text, at - 1) == 32 then return nil, "character" end
        n = n + 1
        starts[n], ends[n] = from, at - 1
        from = at + 1
    end
    local function line(i) return sub(text, starts[i], ends[i]) end
    if line(1) ~= R.MAGIC then return nil, "magic" end
    local lines = {}
    for i = 1, math.min(n, #R.HEADER + 1) do lines[i] = line(i) end
    local head = D.header(lines, R.HEADER, R.MAX_HEADER)
    if head == nil then return nil, "header" end
    if head.edition ~= "forever" then return nil, "edition" end
    local floorOf = D.int(head.floor, R.FLOOR, D.ID_MAX)
    local nz, nr = D.int(head.zones, 0, R.MAX_ZONES), D.int(head.routes, 0, 3 * R.MAX_ZONES)
    local walking = D.walkingOf(head.walking)
    if walking == nil or not D.realDay(head.generated) or not D.hex(head.builder, 16)
        or floorOf == nil or nz == nil or nr == nil then
        return nil, "header"
    end
    if nr > 3 * nz then return nil, "count" end
    local first = #R.HEADER + 2
    local last = first + nz + nr
    if n ~= last then return nil, "count" end
    local tail = line(last)
    if sub(tail, 1, 4) ~= "end " then return nil, "end" end
    if D.int(sub(tail, 5), 0, R.MAX_LINES) ~= nz + nr then return nil, "count" end
    local zones, by, used = {}, {}, {}
    for i = first, first + nz - 1 do
        local f = D.split(line(i), ";", 4)
        local ui = (#f == 3 and f[1] == "z") and D.int(f[2], 1, D.ID_MAX) or nil
        local land = ui ~= nil and D.int(f[3], 0, 1) or nil
        if land == nil or walking[land] == nil then return nil, "zone" end
        if #zones > 0 and ui <= zones[#zones].uiMap then return nil, "order" end
        local zone = { uiMap = ui, landmass = land, routes = {} }
        by[ui], used[land] = zone, true
        zones[#zones + 1] = zone
    end
    for m in pairs(walking) do
        if not used[m] then return nil, "header" end
    end
    local seen, prev, dropped = {}, nil, 0
    for i = first + nz, last - 1 do
        local s, e = starts[i], ends[i]
        -- The tag, the zone and the size alone, off the line's head: none is longer than this.
        local f = D.split(sub(text, s, s + 63 < e and s + 63 or e), ";", 4)
        local ui = (#f > 2 and f[1] == "r") and D.int(f[2], 1, D.ID_MAX) or nil
        if ui ~= nil and by[ui] == nil then return nil, "zone" end
        local rank = ui ~= nil and R.SIZES[f[3]] or nil
        if rank ~= nil then
            local key = ui * 4 + rank
            if seen[key] then return nil, "duplicate" end
            if prev ~= nil and key < prev then return nil, "order" end
            seen[key], prev = true, key
        end
        if e - s + 1 > R.MAX_LINE or rank == nil then
            dropped = dropped + 1
        else
            local fields, at = 1, find(text, ";", s, true)
            while at ~= nil and at <= e and fields <= 10 do
                fields = fields + 1
                at = find(text, ";", at + 1, true)
            end
            if fields ~= 10 then
                dropped = dropped + 1
            else
                local held = by[ui].routes
                held[#held + 1] = { id = f[3], from = s, to = e }
            end
        end
    end
    return { generated = head.generated, floor = floorOf, walking = walking, zones = zones, routes = nr,
        dropped = dropped }
end

--- One route line's ranked fields, read off bytes `from` to `to` of `text` (a line D.routeIndex
--- found) with neither its spots nor its trail decoded: { lap (as written), clearance, count (its
--- spots, as many as its spots' trail points), units ({ item, units }, rising) }, or nil and why,
--- under the rules D.route holds those fields to. A line it takes may still fail D.route.
function D.routeSmall(text, from, to)
    local R = D.R
    local cuts, at = {}, from - 1
    for i = 1, 9 do
        at = find(text, ";", at + 1, true)
        if at == nil or at > to then return nil, "fields" end
        cuts[i] = at
    end
    local lap = D.tenths(sub(text, cuts[3] + 1, cuts[4] - 1), 0, R.LAP_MAX)
    local clearance = D.int(sub(text, cuts[4] + 1, cuts[5] - 1), 0, R.CLEAR_CAP)
    if lap == nil or clearance == nil then return nil, "range" end
    -- The spots counted by their trail points, a shorter field than theirs: D.route holds the two
    -- to one count.
    local points = sub(text, cuts[7] + 1, cuts[8] - 1)
    local count = points == "" and 0 or #string.gsub(points, "[^,]+", "") + 1
    if count > R.MAX_SPOTS then return nil, "cap" end
    if count < 2 then return nil, "shape" end
    local units = {}
    local field = sub(text, cuts[9] + 1, to)
    for _, e in ipairs(field ~= "" and D.split(field, ",") or {}) do
        local p = D.split(e, ":", 3)
        local item = #p == 2 and D.int(p[1], 1, D.ID_MAX) or nil
        local u = item ~= nil and D.tenths(p[2], 0, R.UNITS_MAX) or nil
        if u == nil or (#units > 0 and item <= units[#units][1]) then return nil, "yield" end
        units[#units + 1] = { item, u }
    end
    if #units == 0 then return nil, "yield" end
    return { lap = lap, clearance = clearance, count = count, units = units }
end

--- One route line, bytes `from` to `to` of `text` (a line D.routeIndex found), decoded whole:
--- D.route's record, or nil and why.
function D.routeLine(text, from, to)
    local f = D.split(sub(text, from, to), ";", 11)
    if #f ~= 10 then return nil, "fields" end
    return D.route(f)
end

--- A decoded route document on the table FarmRouteData_Camelot.lua sets: format 1, its day as
--- the cut, its floor, its one landmass's digest (none where it walks two), the ores its routes
--- name, rising, and each zone by uiMap with its landmass and its routes, a spot's kinds as
--- indexes into the ores and a route's yield by item.
function D.routeData(raw)
    local ores, index = {}, {}
    for _, z in ipairs(raw.zones) do
        for _, r in ipairs(z.routes) do
            for _, spot in ipairs(r.spots) do
                for _, o in ipairs(spot.kinds) do
                    if not index[o] then
                        index[o] = true
                        ores[#ores + 1] = o
                    end
                end
            end
        end
    end
    table.sort(ores)
    for i, o in ipairs(ores) do index[o] = i end
    local zones = {}
    for _, z in ipairs(raw.zones) do
        local routes = {}
        for i, r in ipairs(z.routes) do
            local spots, yield = {}, {}
            for k, spot in ipairs(r.spots) do
                local kinds = {}
                for j, o in ipairs(spot.kinds) do kinds[j] = index[o] end
                spots[k] = { x = spot.x, y = spot.y, kinds = kinds }
            end
            for _, pair in ipairs(r.yield) do yield[pair[1]] = tonumber(pair[2]) end
            routes[i] = { id = r.id, lap = tonumber(r.lap), clearance = r.clearance, spots = spots, trail = r.trail,
                at = r.at, stops = r.stops, yield = yield }
        end
        zones[z.uiMap] = { landmass = z.landmass, routes = routes }
    end
    local walking, count = nil, 0
    for _, digest in pairs(raw.walking) do walking, count = digest, count + 1 end
    return { format = 1, cut = raw.generated, floor = raw.floor, walking = count == 1 and walking or nil,
        ores = ores, zones = zones }
end

-- ── The chest document ──────────────────────────────────────────────────────

-- One kind line's places, or nil and why it is dropped: range or shape. A line whose places
-- would take the document past `left` answers their count alone, none of them built.
function D.kindPlaces(f, left)
    local vals = D.ints(f[5], 0, D.C.GRID)
    if vals == nil or #vals == 0 or #vals % 2 ~= 0 or #vals / 2 > D.C.SET_MAX then return nil, "range" end
    for i = 3, #vals, 2 do
        local x, y, px, py = vals[i], vals[i + 1], vals[i - 2], vals[i - 1]
        if x < px or (x == px and y <= py) then return nil, "shape" end
    end
    if left ~= nil and #vals / 2 > left then return #vals / 2 end
    local places = {}
    for i = 1, #vals, 2 do places[#places + 1] = { vals[i], vals[i + 1] } end
    return places
end

--- Decode a chest document: { generated, floor, zones = { { uiMap, kinds = { { name, opens,
--- places = { { x, y } } } } } }, dropped, reasons }, or nil and the refusal's word, the rules
--- and words of the builder's own decoder (addon/tests/tools/chest_marks/README.md).
function D.chests(text)
    local C = D.C
    local lines, why = D.lines(text, C.MAX_BYTES, C.MAX_LINES, C.MAGIC)
    if lines == nil then return nil, why end
    local head = D.header(lines, C.HEADER, C.MAX_HEADER)
    if head == nil then return nil, "header" end
    if head.edition ~= "forever" then return nil, "edition" end
    local floorOf, n = D.int(head.floor, 0, D.ID_MAX), D.int(head.kinds, 0, C.SETS_MAX)
    if not D.realDay(head.generated) or not D.hex(head.builder, 16)
        or floorOf == nil or n == nil then
        return nil, "header"
    end
    local first = #C.HEADER + 2
    if #lines ~= first + n then return nil, "count" end
    if sub(lines[#lines], 1, 4) ~= "end " then return nil, "end" end
    if D.int(sub(lines[#lines], 5), 0, C.SETS_MAX) ~= n then return nil, "count" end
    local zones, dropped, reasons, seen, prev, total = {}, 0, {}, {}, nil, 0
    for i = first, first + n - 1 do
        local line = lines[i]
        local f = D.split(line, ";", 6)
        local ui = (#f == 5 and f[1] == "c") and D.int(f[2], 1, D.ID_MAX) or nil
        local how = ui ~= nil and C.OPENS[f[3]] ~= nil and f[3] or nil
        local name = how ~= nil and D.nameRead(f[4]) or nil
        if name ~= nil then
            local rank = C.OPENS[how]
            if seen[ui .. ";" .. name] then return nil, "duplicate" end
            if prev ~= nil and (ui < prev[1] or (ui == prev[1] and (rank < prev[2]
                or (rank == prev[2] and D.less(name, prev[3]))))) then
                return nil, "order"
            end
            seen[ui .. ";" .. name], prev = true, { ui, rank, name }
        end
        local places, dropWhy
        if total > C.MARKS_MAX then
            -- Past the cap the document is refused whole: a later line is read for its order alone.
            places = 0
        elseif #line > C.MAX_LINE then
            dropWhy = "length"
        elseif how == nil then
            dropWhy = "fields"
        elseif name == nil then
            dropWhy = "name"
        else
            places, dropWhy = D.kindPlaces(f, C.MARKS_MAX - total)
        end
        if places == nil then
            dropped = dropped + 1
            reasons[dropWhy] = (reasons[dropWhy] or 0) + 1
        elseif type(places) == "number" then
            total = total + places
        else
            total = total + #places
            if #zones == 0 or zones[#zones].uiMap ~= ui then zones[#zones + 1] = { uiMap = ui, kinds = {} } end
            local kinds = zones[#zones].kinds
            kinds[#kinds + 1] = { name = name, opens = how, places = places }
        end
    end
    if total > C.MARKS_MAX then return nil, "places" end
    return { generated = head.generated, floor = floorOf, zones = zones, dropped = dropped, reasons = reasons }
end

--- A decoded chest document on the table ChestData_Camelot.lua sets: format 1 and each zone by
--- uiMap with its kinds, each a name, how it opens and its places flat.
function D.chestData(raw)
    local zones = {}
    for _, zone in ipairs(raw.zones) do
        local kinds = {}
        for i, kind in ipairs(zone.kinds) do
            local flat = {}
            for _, p in ipairs(kind.places) do
                flat[#flat + 1] = p[1]
                flat[#flat + 1] = p[2]
            end
            kinds[i] = { name = kind.name, opens = kind.opens, places = flat }
        end
        zones[zone.uiMap] = kinds
    end
    return { format = 1, zones = zones }
end

-- ── The instances document ──────────────────────────────────────────────────

local function twoFigures(n)
    if n == 0 then return true end
    while n % 10 == 0 do n = n / 10 end
    return n < 100
end

local function parseCapture(text)
    local out = {}
    if text == "" then return out end
    local prevRev, prevBuild = nil, nil
    for i, pair in ipairs(D.split(text, ",")) do
        local p = D.split(pair, ":", 3)
        if #p ~= 2 then return nil end
        local rev, build = D.int(p[1], 0, D.ID_MAX), D.int(p[2], 0, D.ID_MAX)
        if rev == nil or build == nil then return nil end
        if prevRev ~= nil and (rev < prevRev or (rev == prevRev and build <= prevBuild)) then
            return nil
        end
        prevRev, prevBuild = rev, build
        out[i] = { rev = rev, build = build }
    end
    return out
end

-- Check the three lists across all entries in contract § 1.6 rule order:
-- cap, fields, range, figures, order, twice.
local function parseInstanceLists(f10, f11, f12)
    local I = D.I
    local specs = {
        { field = f10, cap = I.STEADY_CAP, need = 3, scale = 10000 },
        { field = f11, cap = I.RARE_CAP, need = 3, scale = 1000000 },
        { field = f12, cap = I.BOUND_CAP, need = 5, scale = 10000 },
    }
    local raw = {}
    for k = 1, 3 do
        local sp = specs[k]
        local entries = sp.field ~= "" and D.split(sp.field, ",", sp.cap + 1) or {}
        if #entries > sp.cap then return nil, nil, nil, "cap" end
        raw[k] = entries
    end
    local split = { {}, {}, {} }
    for k = 1, 3 do
        local need, dst = specs[k].need, split[k]
        for i, entry in ipairs(raw[k]) do
            local p = D.split(entry, ":", need + 1)
            if #p ~= need then return nil, nil, nil, "fields" end
            dst[i] = p
        end
    end
    local parsed = { {}, {}, {} }
    for k = 1, 3 do
        local isBound, dst = k == 3, parsed[k]
        for i, p in ipairs(split[k]) do
            local item = D.int(p[1], 1, D.ID_MAX)
            local units = D.int(p[2], 1, I.UNITS_MAX)
            local vendor = nil
            if p[3] ~= "" then
                vendor = D.int(p[3], 0, I.COPPER_MAX)
                if vendor == nil then return nil, nil, nil, "range" end
            end
            if item == nil or units == nil then return nil, nil, nil, "range" end
            if isBound then
                local mat = D.int(p[4], 0, D.ID_MAX)
                local matUnits = D.int(p[5], 0, I.UNITS_MAX)
                if mat == nil or matUnits == nil or (mat == 0) ~= (matUnits == 0) then
                    return nil, nil, nil, "range"
                end
                dst[i] = { item = item, units = units, vendor = vendor, mat = mat, matUnits = matUnits }
            else
                dst[i] = { item = item, units = units, vendor = vendor }
            end
        end
    end
    for k = 1, 3 do
        for _, e in ipairs(parsed[k]) do
            if not twoFigures(e.units) or (k == 3 and not twoFigures(e.matUnits)) then
                return nil, nil, nil, "figures"
            end
        end
    end
    for k = 1, 3 do
        local list = parsed[k]
        for i = 2, #list do
            if list[i].item <= list[i - 1].item then return nil, nil, nil, "order" end
        end
    end
    local seen, out = {}, { {}, {}, {} }
    for k = 1, 3 do
        local scale, dst = specs[k].scale, out[k]
        for i, e in ipairs(parsed[k]) do
            if seen[e.item] then return nil, nil, nil, "twice" end
            seen[e.item] = true
            if k == 3 then
                dst[i] = {
                    item = e.item, units = e.units / scale, vendor = e.vendor,
                    material = e.mat ~= 0 and e.mat or nil, materialUnits = e.matUnits / scale,
                }
            else
                dst[i] = { item = e.item, units = e.units / scale, vendor = e.vendor }
            end
        end
    end
    return out[1], out[2], out[3]
end

local function parseInstanceLine(f, id, inst, meth)
    local I = D.I
    if #f ~= I.FIELDS then return nil, "fields" end
    if f[1] ~= "d" then return nil, "kind" end
    local level = D.int(f[4], 1, I.LEVEL_MAX)
    local paceX10 = D.int(f[5], 1, I.PACE_MAX)
    local adjPct = D.int(f[6], 0, 100)
    local coin = D.int(f[7], 0, I.COPPER_MAX)
    local grey = D.int(f[8], 0, I.COPPER_MAX)
    local gear = D.int(f[9], 0, I.COPPER_MAX)
    local flags = D.int(f[13], 0, I.FLAGS_MAX)
    local uiMap = D.int(f[14], 0, I.MAP_MAX)
    if inst == nil or meth == nil or level == nil or paceX10 == nil or adjPct == nil
        or not I.ADJ[adjPct] or coin == nil or grey == nil or gear == nil
        or flags == nil or uiMap == nil then
        return nil, "range"
    end
    if not (twoFigures(paceX10) and twoFigures(coin) and twoFigures(grey) and twoFigures(gear)) then
        return nil, "figures"
    end
    local steady, rare, bound, why = parseInstanceLists(f[10], f[11], f[12])
    if steady == nil then return nil, why end
    return {
        id = id, kind = "d", instance = inst, method = meth,
        level = level, lvlMin = level, lvlMax = level,
        pace = paceX10 / 10, adjPct = adjPct, coin = coin, grey = grey, gear = gear,
        steady = steady, rare = rare, bound = bound,
        flags = flags, uiMap = uiMap, map = "i:" .. inst, x = 0, y = 0,
    }
end

--- Decode a dungeon farms document (`farminstances 1`): { generated, to, floor, capture,
--- farms, dropped, reasons }, or nil and the refusal's word.
function D.instances(text)
    local I = D.I
    local ok, why = D.envelope("FARM_INSTANCES", text)
    if not ok then return nil, why end
    if byte(text, -1) ~= 10 then return nil, "end" end
    local lines, cutWhy = D.cut(text, I.MAX_LINES)
    if lines == nil then return nil, cutWhy end
    local head = D.header(lines, I.HEADER, I.MAX_LINE)
    -- In rules 7, 9 and 10, the end line is the text's last line, whatever it holds.
    if head == nil or #lines[#lines] > I.MAX_LINE then return nil, "header" end
    local generated = D.int(head.generated, 0, I.GENERATED_MAX)
    local capture = parseCapture(head.capture)
    local floorOf = D.int(head.floor, 0, D.ID_MAX)
    local rows = D.int(head.rows, 0, I.MAX_ROWS)
    if generated == nil or not D.realDay(head.to) or capture == nil or floorOf == nil or rows == nil
        or (rows > 0 and #capture == 0) then
        return nil, "header"
    end
    local first = #I.HEADER + 2
    if #lines ~= first + rows then return nil, "count" end
    local ending = lines[#lines]
    if sub(ending, 1, 4) ~= "end " then return nil, "end" end
    if D.int(sub(ending, 5), 0, I.MAX_ROWS) ~= rows then return nil, "count" end
    local farms, dropped, reasons = {}, 0, {}
    local seen, prev, dup, outOfOrder = {}, nil, false, false
    for i = first, first + rows - 1 do
        local line = lines[i]
        local farm, dropWhy
        if #line > I.MAX_LINE then
            dropWhy = "length"
        else
            local f = D.split(line, ";", I.FIELDS + 1)
            local inst = #f >= 3 and f[1] == "d" and D.int(f[2], 1, I.MAP_MAX) or nil
            local meth = inst ~= nil and D.int(f[3], 1, 2) or nil
            local id = nil
            if meth ~= nil then
                id = "d:" .. inst .. ":" .. meth
                if seen[id] then dup = true end
                if prev ~= nil and not D.less(prev, id) then outOfOrder = true end
                seen[id], prev = true, id
            end
            farm, dropWhy = parseInstanceLine(f, id, inst, meth)
        end
        if farm ~= nil then
            farms[#farms + 1] = farm
        else
            dropped = dropped + 1
            reasons[dropWhy] = (reasons[dropWhy] or 0) + 1
        end
    end
    if dup then return nil, "duplicate" end
    if outOfOrder then return nil, "order" end
    return { generated = generated, to = head.to, floor = floorOf, capture = capture, farms = farms,
        dropped = dropped, reasons = reasons }
end

local function instancesHeaderRows(text)
    if type(text) ~= "string" then return nil end
    local I, from = D.I, 1
    for i = 0, #I.HEADER do
        local at = find(text, "\n", from, true)
        if at == nil then return nil end
        local line = sub(text, from, at - 1)
        if i == 0 then
            if line ~= I.MAGIC then return nil end
        else
            if #line > I.MAX_LINE then return nil end
            local key = I.HEADER[i]
            if sub(line, 1, #key + 1) ~= key .. "=" then return nil end
            if key == "rows" then return D.int(sub(line, #key + 2), 0, I.MAX_ROWS) end
        end
        from = at + 1
    end
    return nil
end

-- ── The off list ────────────────────────────────────────────────────────────

-- A farm id (`<kind>:<map>:<key>`: a kill area names its creature, a gathering farm 0).
function D.farmId(id)
    local p = D.split(id, ":")
    if #p ~= 3 or not D.O.KINDS[p[1]] or D.int(p[2], 1, D.O.FARM_MAP_MAX) == nil then return false end
    local key = D.int(p[3], 0, D.ID_MAX)
    if p[1] == "k" then return key ~= nil and key > 0 end
    return key == 0
end

--- Decode an off list (`farmoff 1`) toward removing: { generated (nil where it is no stamp), parts,
--- partList, farms, farmList, routes = { [uiMap] = { [size] = true } }, routeList, chests =
--- { [uiMap] = { [name] = true } }, chestList, dropped }, or nil and the word. An entry line that
--- is malformed or of a type the list has not is dropped and counted and the rest kept, a
--- repeated one is one, order is not read, a word of the parts it does not know is counted with
--- them and an empty piece of the parts passed over; it is refused whole only on the envelope
--- ("size", "character", "magic", "edition"), an empty line or one ending in a space
--- ("character", as D.cut refuses one), a space in the parts ("character"), a header line
--- missing, repeated or out of order or a count that is no number ("header"), or entry lines
--- that differ from the counts or the end line, a document cut short ("count", "end"). A chest
--- kind is its name as the chest document writes the name field.
function D.off(text)
    local O = D.O
    local ok, why = D.envelope("FARM_OFF", text)
    if not ok then return nil, why end
    local lines, cut = D.cut(byte(text, -1) == 10 and text or text .. "\n", O.MAX_BYTES)
    if lines == nil then return nil, cut end
    local head = D.header(lines, O.HEADER)
    if head == nil then return nil, "header" end
    -- No part word holds a space: a parts line with one could switch nothing off unseen.
    if find(head.parts, " ", 1, true) then return nil, "character" end
    local nf, nr, nc = D.int(head.farms, 0, O.MAX_BYTES), D.int(head.routes, 0, O.MAX_BYTES),
        D.int(head.chests, 0, O.MAX_BYTES)
    if nf == nil or nr == nil or nc == nil then return nil, "header" end
    local first, last = #O.HEADER + 2, #lines
    if last < first or sub(lines[last], 1, 4) ~= "end " then return nil, "end" end
    if last - first ~= nf + nr + nc or D.int(sub(lines[last], 5), 0, O.MAX_BYTES) ~= nf + nr + nc then
        return nil, "count"
    end
    local off = { generated = D.int(head.generated, 0, O.GENERATED_MAX), parts = {}, partList = {}, farms = {},
        farmList = {}, routes = {}, routeList = {}, chests = {}, chestList = {}, dropped = 0 }
    for _, part in ipairs(D.split(head.parts, ",")) do
        if O.PARTS[part] then
            off.parts[part] = true
        elseif part ~= "" then
            off.dropped = off.dropped + 1
        end
    end
    for _, part in ipairs({ "yields", "routes", "chests", "page" }) do
        if off.parts[part] then off.partList[#off.partList + 1] = part end
    end
    for i = first, last - 1 do
        local f = D.split(lines[i], ";", 4)
        local map = #f == 3 and D.int(f[2], 1, D.ID_MAX) or nil
        local name = map ~= nil and f[1] == "c" and D.nameRead(f[3]) or nil
        if f[1] == "f" and #f == 2 and D.farmId(f[2]) then
            if not off.farms[f[2]] then
                off.farms[f[2]] = true
                off.farmList[#off.farmList + 1] = f[2]
            end
        elseif f[1] == "r" and map ~= nil and D.R.SIZES[f[3]] then
            local held = off.routes[map] or {}
            if not held[f[3]] then
                held[f[3]], off.routes[map] = true, held
                off.routeList[#off.routeList + 1] = { map, f[3] }
            end
        elseif name ~= nil then
            local held = off.chests[map] or {}
            if not held[name] then
                held[name], off.chests[map] = true, held
                off.chestList[#off.chestList + 1] = { map, name }
            end
        else
            off.dropped = off.dropped + 1
        end
    end
    return off
end

-- ── Which copy is in use ────────────────────────────────────────────────────

-- The contributor floor a delivered yields or chests document states at least (a route
-- document's decoder holds its own); the data files beside the addon may state any.
D.FLOOR = 3

-- Whether this client may use a farm document at all: the page's own test (Farms.lua's
-- BBB:FarmsOffered), WoW Forever and not its Hardcore ruleset.
function D.here()
    local fn = rawget(BBB, "FarmsOffered")
    if type(fn) ~= "function" then return false end
    local ok, here = pcall(fn, BBB)
    return ok and here == true
end

-- The window in which a farm line is taken closes at the first reader's login work, whichever
-- frame the game hands PLAYER_LOGIN first: from then the Bridge refuses one as live.
function D.close() bridge.closed = true end

-- The decision made for `dataType`: the copy in use, its date and the word it refused a
-- delivery with. The delivered text is let go: nothing reads it again.
local function settle(dataType, st)
    S.status[dataType] = st
    bridge.held[dataType] = nil
    return st
end

-- Off the client that may use one: nothing of either copy, a delivered one said off-client. A
-- document settled so already keeps its word.
local function elsewhere(dataType, text)
    if text == nil and S.status[dataType] ~= nil then return end
    settle(dataType, { copy = "none", word = text ~= nil and "off-client" or nil })
end

--- The off list in use, or nil: the delivered one where it reads (D.off). Settled once the
--- window has closed; before that, read once a text.
function D.offInUse()
    -- Kept for a reading that turns back, and applied to nothing while the client may use none.
    if S.offRead then return D.here() and S.off or nil end
    local text = bridge.held.FARM_OFF
    if bridge.closed and not D.here() then
        S.offRead, S.off = true, nil
        elsewhere("FARM_OFF", text)
        return nil
    end
    if text ~= S.offText then S.offText, S.offParsed = text, text and D.off(text) or nil end
    local off = S.offParsed
    if bridge.closed then
        local st = { copy = "none" }
        if text ~= nil then
            if off == nil then
                st.word = "decode"
            else
                st.copy, st.date, st.dropped = "delivered", D.day(off.generated), off.dropped
            end
        end
        S.offRead, S.off, S.offText, S.offParsed = true, off, nil, nil
        settle("FARM_OFF", st)
    end
    return off
end

--- Whether the off list in use turns part `part` off ("yields", "routes", "chests" or "page").
function D.partOff(part)
    local off = D.offInUse()
    return off ~= nil and off.parts[part] == true
end

--- Whether the off list in use names the page: the Farm routes row, the chest button and every
--- mark are taken down as Farms switched off takes them.
function D.withheld() return D.partOff("page") end

--- Whether the delivered yields document's header lists a farm, where it may be used at all:
--- beside a delivered off list that leaves the yields on. Nothing is decoded.
function D.yieldsListed()
    local off = D.offInUse()
    local text = bridge.held.FARM_YIELDS
    local Y = BBB.FarmYields
    if off == nil or off.parts.yields or off.parts.page or text == nil or type(Y) ~= "table" then return false end
    if bridge.closed and D.stale(text) then return false end
    return (Y.headerRows(text) or 0) > 0
end

--- Whether a usable delivered instances document lists a farm (`rows=` above 0), read off its
--- header without decoding until instancesInUse settles it.
function D.instancesListed()
    if not D.here() then return false end
    if S.instancesRead then return S.instances ~= nil and #S.instances.farms > 0 end
    local off = D.offInUse()
    local text = bridge.held.FARM_INSTANCES
    if off == nil or off.parts.page or text == nil then return false end
    if bridge.closed and D.stale(text) then return false end
    return (instancesHeaderRows(text) or 0) > 0
end

-- The committed yields file's own text: a document with no farm, for a part the off list empties.
D.NO_YIELDS = "farmyields 1\nedition=forever\ngenerated=0\nto=1970-01-01\ncapture=\nfloor=3\nnodes=0\nrows=0\naddons=0\nend 0\n"

-- A delivery stands this long past the desktop app's last write of AppData.lua: the off list
-- reaches a game through that write alone.
D.STALE_SECONDS = 7 * 86400

--- The first second, UTC, of a day spelled YYYY-MM-DD (D.realDay), or nil: D.day's inverse.
function D.epochOf(day)
    if not D.realDay(day) then return nil end
    local y, m, d = tonumber(sub(day, 1, 4)), tonumber(sub(day, 6, 7)), tonumber(sub(day, 9, 10))
    if m <= 2 then y = y - 1 end
    local era = floor(y / 400)
    local yoe = y - era * 400
    local doy = floor((153 * ((m + 9) % 12) + 2) / 5) + d - 1
    local doe = yoe * 365 + floor(yoe / 4) - floor(yoe / 100) + doy
    return (era * 146097 + doe - 719468) * 86400
end

--- When a delivered document was made, in seconds, off its own `generated=` line (the third): a
--- stamp in seconds as it stands, a day as its last second; nil where that line does not read or
--- states a time past GENERATED_MAX.
function D.generatedOf(text)
    if type(text) ~= "string" then return nil end
    local value = string.match(text, "^[^\n]*\n[^\n]*\ngenerated=([0-9-]+)\n")
    if value == nil then return nil end
    local seconds = D.int(value, 0, D.O.GENERATED_MAX)
    if seconds ~= nil then return seconds end
    local first = D.epochOf(value)
    return first ~= nil and first <= D.O.GENERATED_MAX and first + 86399 or nil
end

--- Whether the delivered document `text` has gone unrefreshed: APP_INFO's lastSync (the desktop
--- app's last write) more than STALE_SECONDS before the server's clock (one ahead of the clock is
--- fresh); where lastSync is 0 or none (an install written before its first sync), the
--- document's own generated stamp so long past instead; and always where the client gives no
--- clock. Asked afresh each time.
function D.stale(text)
    local okNow, now = pcall(BBB.ServerNow, BBB)
    if not (okNow and type(now) == "number") then return true end
    local info = rawget(BBB, "appInfo")
    local last = type(info) == "table" and rawget(info, "lastSync") or nil
    if type(last) == "number" and last > 0 and last < 2 ^ 53 then return now - last > D.STALE_SECONDS end
    local made = D.generatedOf(text)
    return made == nil or now - made > D.STALE_SECONDS
end

-- Why the delivered document `text` cannot stand before it is read, or nil: no off list delivered
-- and read beside it, the delivery gone stale, or the surface it feeds unable to draw.
local function barred(off, draws, text)
    if off == nil then return "no-off-list" end
    if D.stale(text) then return "stale" end
    if draws == false then return "ferryman" end
    return nil
end

--- The yields document in use, given the data file's (FarmYields.lua's first use): the
--- delivered copy where it may stand and decodes whole, every farm line read once to know it
--- does, unless the file lists a farm and holds a newer stamp; the off list's farms then left
--- out, and none at all where the off list turns the yields off.
function D.yieldsInUse(fileDoc, fileWhy)
    D.close()
    local Y = BBB.FarmYields
    local off = D.offInUse()
    local text = bridge.held.FARM_YIELDS
    if not D.here() then
        elsewhere("FARM_YIELDS", text)
        return Y.open(D.NO_YIELDS)
    end
    local holds = type(fileDoc) == "table" and type(fileDoc.count) == "number" and fileDoc.count > 0
        and type(fileDoc.generated) == "number"
    local st, doc, why = { copy = "none" }, fileDoc, fileWhy
    if off ~= nil and (off.parts.yields or off.parts.page) then
        if text ~= nil or S.yieldsGone ~= nil then st.word = "part-off" elseif holds then st.held = true end
        settle("FARM_YIELDS", st)
        return Y.open(D.NO_YIELDS)
    end
    if holds then st.copy, st.date = "file", D.day(fileDoc.generated) end
    if text ~= nil then st.word = barred(off, nil, text) else st.word = S.yieldsGone end
    if text ~= nil and st.word == nil then
        local delivered = Y.open(text)
        if delivered == nil or type(delivered.generated) ~= "number" then
            st.word = "decode"
        elseif type(delivered.floor) ~= "number" or delivered.floor < D.FLOOR then
            st.word = "floor"
        elseif holds and fileDoc.generated > delivered.generated then
            st.word = "older"
        else
            delivered.off = off.farms
            Y.allFarms(delivered)
            if delivered.dropped > 0 then
                st.word = "decode"
            else
                doc, why, st.copy, st.date = delivered, nil, "delivered", D.day(delivered.generated)
            end
        end
    end
    settle("FARM_YIELDS", st)
    if type(doc) == "table" then doc.off = off and off.farms or nil end
    return doc, why
end

--- The delivered instances document in use, or nil and the refusal's word; decoded once and
--- kept. No shipped copy or file fallback.
function D.instancesInUse()
    if S.instancesRead then
        if not D.here() then return nil, S.instances ~= nil and "off-client" or S.instancesWhy end
        return S.instances, S.instancesWhy
    end
    D.close()
    local off = D.offInUse()
    local text = bridge.held.FARM_INSTANCES
    if not D.here() then
        elsewhere("FARM_INSTANCES", text)
        local why = S.status.FARM_INSTANCES and S.status.FARM_INSTANCES.word or nil
        S.instancesRead, S.instances, S.instancesWhy = true, nil, why
        return nil, why
    end
    local st, doc = { copy = "none" }, nil
    if text ~= nil then
        if off == nil then
            st.word = "no-off-list"
        elseif off.parts.page then
            st.word = "part-off"
        elseif D.stale(text) then
            st.word = "stale"
        else
            local delivered = D.instances(text)
            if delivered == nil then
                st.word = "decode"
            elseif delivered.floor < D.FLOOR then
                st.word = "floor"
            elseif delivered.dropped > 0 then
                st.word = "decode"
            else
                doc, st.copy, st.date = delivered, "delivered", D.day(delivered.generated)
            end
        end
    end
    S.instancesRead, S.instances, S.instancesWhy = true, doc, st.word
    settle("FARM_INSTANCES", st)
    return doc, st.word
end

--- The disenchant yield the dungeon farms document in use states for a bound drop: its
--- material's item id and how many of it one disenchant brings; nil where no document is in
--- use, none lists the item with a material, or two listings disagree. Reads no price. Before
--- the farm window has closed (PLAYER_LOGIN) it answers nil and settles nothing; with
--- `noDecode`, so does it while the document has not been read yet.
function D.disenchantYield(itemId, noDecode)
    if not bridge.closed or (noDecode and not S.instancesRead) then return nil end
    local doc = D.instancesInUse()
    if doc ~= S.deDoc then
        local index = {}
        for _, farm in ipairs(doc and doc.farms or {}) do
            for _, drop in ipairs(farm.bound or {}) do
                if drop.material ~= nil and drop.materialUnits > 0 then
                    local had = index[drop.item]
                    if had == nil then
                        index[drop.item] = { drop.material, drop.materialUnits }
                    elseif had and (had[1] ~= drop.material or had[2] ~= drop.materialUnits) then
                        index[drop.item] = false
                    end
                end
            end
        end
        S.deDoc, S.deIndex = doc, index
    end
    local entry = S.deIndex and S.deIndex[itemId]
    if not entry then return nil end
    return entry[1], entry[2]
end

-- Whether a data file's table holds a route, or a place; a table that cannot be read so (a
-- client's secret in it) holds nothing here, and its own reader judges it.
local function holdsAny(data, inner)
    local ok, holds = pcall(function()
        if type(data) ~= "table" or type(data.zones) ~= "table" then return false end
        for _, zone in pairs(data.zones) do
            local list = inner and type(zone) == "table" and zone[inner] or zone
            if type(list) == "table" and #list > 0 then return true end
        end
        return false
    end)
    return ok and holds == true
end

--- Of the landmasses `walking` (landmass -> digest) names, those the installed Ferryman states the
--- same digest for through `stated(landmass)`, as a set, and the lowest it states otherwise (nil
--- where none); nil where it states the same for none of them, or, for a document that names
--- none, where it states no digest at all. Each landmass is judged on its own.
function D.walked(walking, stated)
    local kept, any, other = {}, false, nil
    for m, digest in pairs(walking) do
        if stated(m) == digest then
            kept[m], any = true, true
        elseif other == nil or m < other then
            other = m
        end
    end
    if any then return kept, other end
    if other == nil and (stated(0) ~= nil or stated(1) ~= nil) then return kept end
    return nil
end

--- Why routes the routes copy held back would have offered are not offered: "ferryman" (no
--- Ferryman with the route calls), "walking" (one that walks other data than they were made
--- on), "stale" or "no-off-list"; nil where none was held back, or for another word.
function D.routesWithheld()
    local st = S.status.FARM_ROUTES
    local word = st ~= nil and st.withheld and st.word or nil
    if type(word) ~= "string" then return nil end
    if sub(word, 1, 7) == "walking" then return "walking" end
    if word == "ferryman" or word == "stale" or word == "no-off-list" then return word end
    return nil
end

--- How many delivered routes failed their line when first read, each dropped alone.
function D.routeDropped()
    local st = S.status.FARM_ROUTES
    if st ~= nil then st.dropped = (st.dropped or 0) + 1 end
end

--- Whether the Bridge's hold still keeps the delivered text of `dataType`.
function D.holds(dataType) return bridge.held[dataType] ~= nil end

--- The route data in use, given the data file's table (FarmRoute.lua's PLAYER_LOGIN),
--- `stated(landmass)`, the walking digest the installed Ferryman states (nil where it states none),
--- and `draws` (Ferryman has the calls a route needs): the data file's table, or nil; or, for the
--- delivered document, { lazy, text, format, cut, floor, zones = { [uiMap] = { landmass, routes =
--- { { id, from, to } } } } }, its lines found and none decoded, only the zones of the landmasses
--- Ferryman walks on its digest. The off list's routes are left out, and none at all stand where
--- the off list turns the routes or the page off.
function D.routesInUse(fileData, stated, draws)
    D.close()
    local off = D.offInUse()
    local text = bridge.held.FARM_ROUTES
    if not D.here() then
        elsewhere("FARM_ROUTES", text)
        return nil
    end
    local st, data = { copy = "none" }, nil
    local fileHolds = holdsAny(fileData, "routes")
    if off ~= nil and (off.parts.routes or off.parts.page) then
        if text ~= nil then st.word = "part-off" elseif fileHolds then st.held = true end
        settle("FARM_ROUTES", st)
        return nil
    end
    -- The file is a copy where it holds a route and Ferryman states no other digest for a
    -- landmass one of its routes stands on; one that cannot be read so goes to its own reader.
    local fileOk = fileHolds
    if fileOk then
        for _, zone in pairs(fileData.zones) do
            if type(zone) == "table" and type(zone.routes) == "table" and #zone.routes > 0
                and type(zone.landmass) == "number" then
                local digest = stated(zone.landmass)
                if digest ~= nil and digest ~= fileData.walking then fileOk = false end
            end
        end
    end
    local fileDay = fileOk and D.realDay(fileData.cut) and fileData.cut or nil
    if fileOk then st.copy, st.date = "file", fileDay end
    if fileOk or not fileHolds then data = fileData end
    st.word = text ~= nil and barred(off, draws ~= false, text) or nil
    if st.word ~= nil then
        local head = D.routeHead(text)
        st.withheld = head ~= nil and head.routes > 0
    end
    -- A file Ferryman walks otherwise, with nothing delivered in its place and no word the Bridge
    -- left for a line it refused, says why it is not used.
    if text == nil and fileHolds and not fileOk and bridge.refused.FARM_ROUTES == nil then
        st.word, st.withheld = "walking", true
    end
    if text ~= nil and st.word == nil then
        local head = D.routeHead(text)
        local kept, other
        if head ~= nil then kept, other = D.walked(head.walking, stated) end
        if head == nil then
            st.word = "decode"
        elseif kept == nil then
            st.word, st.withheld = "walking", head.routes > 0
        elseif fileDay ~= nil and D.less(head.generated, fileDay) then
            st.word = "older"
        else
            local index = D.routeIndex(text)
            if index == nil then
                st.word = "decode"
            else
                data = { lazy = true, text = text, format = 1, cut = index.generated, floor = index.floor, zones = {} }
                for _, zone in ipairs(index.zones) do
                    if kept[zone.landmass] then
                        data.zones[zone.uiMap] = { landmass = zone.landmass, routes = zone.routes }
                    elseif #zone.routes > 0 then
                        st.withheld = true
                    end
                end
                st.copy, st.date, st.routes = "delivered", index.generated, index.routes
                if index.dropped > 0 then st.dropped = index.dropped end
                if other ~= nil then st.word = ("walking (%s)"):format(D.LANDMASS[other] or other) end
            end
        end
    end
    settle("FARM_ROUTES", st)
    if data == nil then return nil end
    for uiMap, gone in pairs(off and off.routes or {}) do
        local zone = data.zones[uiMap]
        if type(zone) == "table" and type(zone.routes) == "table" then
            local kept = {}
            for _, r in ipairs(zone.routes) do
                if not (type(r) == "table" and gone[r.id]) then kept[#kept + 1] = r end
            end
            zone.routes = kept
        end
    end
    return data
end

--- The chest data in use, given the data file's table (ChestMarks.lua's PLAYER_LOGIN) and
--- `draws` (the map addon takes marks): the delivered document on that table where it may stand
--- and decodes whole, the file holding no date to be newer by, else the file; the off list's
--- kinds left out by zone and name, and none at all where the off list turns the chests off.
function D.chestsInUse(fileData, draws)
    D.close()
    local off = D.offInUse()
    local text = bridge.held.CHEST_PLACES
    if not D.here() then
        elsewhere("CHEST_PLACES", text)
        return nil
    end
    local st = { copy = "none" }
    local fileHolds = holdsAny(fileData)
    if off ~= nil and (off.parts.chests or off.parts.page) then
        if text ~= nil then st.word = "part-off" elseif fileHolds then st.held = true end
        settle("CHEST_PLACES", st)
        return nil
    end
    if fileHolds then st.copy = "file" end
    local data = fileData
    st.word = text ~= nil and barred(off, draws ~= false, text) or nil
    if text ~= nil and st.word == nil then
        local raw = D.chests(text)
        if raw == nil or raw.dropped > 0 then
            st.word = "decode"
        elseif raw.floor < D.FLOOR then
            st.word = "floor"
        else
            data, st.copy, st.date = D.chestData(raw), "delivered", raw.generated
        end
    end
    settle("CHEST_PLACES", st)
    if data == nil then return nil end
    for uiMap, gone in pairs(off and off.chests or {}) do
        local list = data.zones[uiMap]
        if type(list) == "table" then
            local kept = {}
            for _, kind in ipairs(list) do
                if not (type(kind) == "table" and gone[kind.name]) then kept[#kept + 1] = kind end
            end
            data.zones[uiMap] = kept
        end
    end
    return data
end

--- Whether the chest data ChestMarks.lua's login would read holds a place, judged before
--- anything is decoded: a data file holding one, or a delivered document that may stand. Its
--- offer while Farms is switched off, when the reading waits for the switch. A delivered document
--- that cannot stand beside a data file that holds a place is settled now with its reason, its
--- text let go, and the reason kept for the file's row once it is read.
function D.chestsPending(fileData)
    if not D.here() then return false end
    D.close()
    local off = D.offInUse()
    if off ~= nil and (off.parts.chests or off.parts.page) then return false end
    local text = bridge.held.CHEST_PLACES
    local why = text ~= nil and barred(off, true, text) or nil
    if holdsAny(fileData) then
        if why ~= nil then
            bridge.refused.CHEST_PLACES = why
            settle("CHEST_PLACES", { copy = "none", word = why })
        end
        return true
    end
    return text ~= nil and why == nil
end

--- The chest row while ChestMarks.lua's reading waits for Farms to be switched on: nothing in use
--- yet, a delivered text kept for then.
function D.chestsWaiting()
    if bridge.held.CHEST_PLACES ~= nil then S.status.CHEST_PLACES = { copy = "none", word = "farms-off" } end
end

--- How many farm lines of `dataType` the Bridge refused as live.
function D.liveRefused(dataType) return bridge.live[dataType] or 0 end

-- ── /bbb status ─────────────────────────────────────────────────────────────

local PART = {
    FARM_YIELDS = function() return BBB.LocaleLabel("CMD_STATUS_FARM_YIELDS", "yields") end,
    FARM_ROUTES = function() return BBB.LocaleLabel("CMD_STATUS_FARM_ROUTES", "routes") end,
    CHEST_PLACES = function() return BBB.LocaleLabel("CMD_STATUS_FARM_CHESTS", "chests") end,
    FARM_INSTANCES = function() return BBB.LocaleLabel("CMD_STATUS_FARM_INSTANCES", "dungeons") end,
    FARM_OFF = function() return BBB.LocaleLabel("CMD_STATUS_FARM_OFF", "off list") end,
}

--- /bbb status's rows, one a document in the order yields, routes, chests, off list: the copy
--- in use, its date (a delivered route document's with the routes it holds, its date the day
--- of the data they were made from), the word a refused delivery left (a route file Ferryman
--- walks otherwise: walking), and a data file the off list holds back with nothing delivered
--- for its part. Nil where no document was delivered and no data file holds one, so a client the
--- desktop app writes no farm line for says nothing. Off the client that may use one (D.here) nothing is
--- decoded, and a line held or a copy decided before says off-client.
function BBB:FarmDocumentsStatusRows()
    local forever = D.here()
    if forever then
        D.close()
        pcall(D.offInUse)
        local Y = rawget(BBB, "FarmYields")
        if S.status.FARM_YIELDS == nil and type(Y) == "table" and type(Y.shipped) == "function" then pcall(Y.shipped) end
        if S.status.FARM_INSTANCES == nil then pcall(D.instancesInUse) end
    end
    local rows, any = {}, false
    for _, dataType in ipairs(D.ORDER) do
        local decided = S.status[dataType] or { copy = "none" }
        local st = { copy = decided.copy, date = decided.date, routes = decided.routes, dropped = decided.dropped,
            held = decided.held, word = decided.word or bridge.refused[dataType] }
        if not forever and (bridge.held[dataType] ~= nil or st.word ~= nil or st.copy ~= "none" or st.held) then
            st = { copy = "none", word = "off-client" }
        end
        if st.copy ~= "none" or st.word ~= nil or st.held then any = true end
        local what
        if st.copy == "delivered" and st.date ~= nil and st.routes ~= nil then
            what = BBB.FormatLabel("CMD_STATUS_FARM_ROUTES_DELIVERED", "%d delivered, from data of %s", st.routes,
                st.date)
        elseif st.copy == "delivered" and st.date ~= nil then
            what = BBB.FormatLabel("CMD_STATUS_FARM_DELIVERED", "delivered %s", st.date)
        elseif st.copy == "delivered" then
            what = BBB.LocaleLabel("CMD_STATUS_FARM_DELIVERED_UNDATED", "delivered")
        elseif st.copy == "file" and st.date ~= nil then
            what = BBB.FormatLabel("CMD_STATUS_FARM_FILE", "addon's file %s", st.date)
        elseif st.copy == "file" then
            what = BBB.LocaleLabel("CMD_STATUS_FARM_FILE_UNDATED", "addon's file")
        else
            what = BBB.LocaleLabel("CMD_STATUS_FARM_NONE", "none")
        end
        local row = BBB.FormatLabel("CMD_STATUS_FARM_ROW", "Farm data, %s: %s", PART[dataType](), what)
        if (st.dropped or 0) > 0 then
            row = BBB.FormatLabel("CMD_STATUS_FARM_DROPPED", "%s · dropped: %d", row, st.dropped)
        end
        -- A held part has no copy in use, so its row is the part and its state alone.
        if st.held then row = BBB.FormatLabel("CMD_STATUS_FARM_HELD", "Farm %s: switched off", PART[dataType]()) end
        if st.word ~= nil then row = BBB.FormatLabel("CMD_STATUS_FARM_REFUSED", "%s · refused: %s", row, st.word) end
        rows[#rows + 1] = row
    end
    return any and rows or nil
end

-- The Bridge asks the envelope of every string it holds; its window closes at the first
-- reader's login work or at PLAYER_LOGIN, whichever comes first (Bridge.lua).
bridge.envelope = D.envelope
do
    local create = rawget(_G, "CreateFrame")
    local ok, frame = false, nil
    if type(create) == "function" then ok, frame = pcall(create, "Frame") end
    if ok and type(frame) == "table" then
        pcall(frame.SetScript, frame, "OnEvent", function(self)
            D.close()
            -- Off the client that may use one, every delivered text is settled and let go now;
            -- with the off list's page off, the yields' too (the routes' and the chests' go at
            -- their own readers' login work).
            if not D.here() then
                pcall(D.offInUse)
                for _, dataType in ipairs(D.ORDER) do elsewhere(dataType, bridge.held[dataType]) end
                S.instancesRead = true
                S.instances = nil
                S.instancesWhy = S.status.FARM_INSTANCES and S.status.FARM_INSTANCES.word or nil
            else
                if bridge.held.FARM_YIELDS ~= nil and D.withheld() then
                    local Y = rawget(BBB, "FarmYields")
                    if type(Y) == "table" and type(Y.shipped) == "function" then pcall(Y.shipped) end
                elseif bridge.held.FARM_YIELDS ~= nil then
                    -- No off list read beside the yields, or one that turns them off: nothing can
                    -- use them this session, so their text goes now and their row keeps the word.
                    local okOff, off = pcall(D.offInUse)
                    if okOff and (off == nil or off.parts.yields) then
                        S.yieldsGone = off == nil and "no-off-list" or "part-off"
                        bridge.held.FARM_YIELDS = nil
                    end
                end
                if bridge.held.FARM_INSTANCES ~= nil then
                    local okOff, off = pcall(D.offInUse)
                    if okOff then
                        local why = off == nil and "no-off-list" or (off.parts.page and "part-off")
                            or (D.stale(bridge.held.FARM_INSTANCES) and "stale") or nil
                        if why ~= nil then
                            S.instancesRead, S.instances, S.instancesWhy = true, nil, why
                            settle("FARM_INSTANCES", { copy = "none", word = why })
                        end
                    end
                end
            end
            pcall(self.UnregisterEvent, self, "PLAYER_LOGIN")
        end)
        pcall(frame.RegisterEvent, frame, "PLAYER_LOGIN")
    end
end

BBB.FarmDocuments = D
