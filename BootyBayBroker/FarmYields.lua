-- WoW Forever only: the strict decoder of the farm yields document, which says what a farm's unit
-- (a kill or a node) yields and how many an active hour gets through. Nothing is decoded at load:
-- the first use opens the document, and each map's farms wait for that map.
local _, BBB = ...

local tonumber, type, ipairs = tonumber, type, ipairs
local find, sub, byte = string.find, string.sub, string.byte

-- The website writes the document to these same limits.
local Y = {
    MAGIC = "farmyields 1",
    HEADER = { "edition", "generated", "to", "capture", "floor", "nodes", "rows", "addons" },
    MAX_BYTES = 1048576, MAX_LINES = 3000, MAX_LINE = 1024,
    ID_MAX = 2147483647, MAP_MAX = 65535, LEVEL_MAX = 255, PACE_MAX = 30000,
    SKILL_MAX = 1000, COPPER_MAX = 10000000, UNITS_MAX = 100000000, FLAGS_MAX = 65535,
    STEADY_CAP = 16, JACKPOT_CAP = 4, MIX_CAP = 8,
    ADJ = { [100] = true, [90] = true, [75] = true, [50] = true },
    KINDS = { k = true, m = true, h = true },
    RESERVED = { f = true, c = true },
    PROF = { m = "m", h = "h" },
    FARM_FIELDS = 16, NODE_FIELDS = 6, ADDON_FIELDS = 5,
}

-- A whole number in [lo, hi] with no sign and no leading zero, else nil.
function Y.int(text, lo, hi)
    if type(text) ~= "string" or not find(text, "^%d+$") then return nil end
    if #text > 1 and sub(text, 1, 1) == "0" then return nil end
    if #text > 10 then return nil end
    local n = tonumber(text)
    if n == nil or n < lo or n > hi then return nil end
    return n
end

-- At most two significant figures.
function Y.twoFigures(n)
    if n == 0 then return true end
    while n % 10 == 0 do n = n / 10 end
    return n < 100
end

-- Empty pieces are kept. With `most`, the last piece holds the rest uncut, so a line with too many
-- fields is noticed without splitting all of it.
function Y.split(text, sep, most)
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

-- Anything but LF and printable ASCII, and also `]`, `"` and `\`.
Y.FORBIDDEN = "[^\n !#-[^-~]"

-- `item:units:vendor` entries. `units` is written as a whole number of 1/`scale`; `vendor` is
-- copper, empty where unknown and 0 where no vendor buys the item.
function Y.items(field, cap, scale)
    local out = {}
    if field == "" then return out end
    local entries = Y.split(field, ",", cap + 1)
    if #entries > cap then return nil, "cap" end
    for i, entry in ipairs(entries) do
        local parts = Y.split(entry, ":", 4)
        if #parts ~= 3 then return nil, "fields" end
        local item = Y.int(parts[1], 1, Y.ID_MAX)
        local units = Y.int(parts[2], 0, Y.UNITS_MAX)
        if item == nil or units == nil then return nil, "range" end
        if not Y.twoFigures(units) then return nil, "figures" end
        local vendor = nil
        if parts[3] ~= "" then
            vendor = Y.int(parts[3], 0, Y.COPPER_MAX)
            if vendor == nil then return nil, "range" end
        end
        out[i] = { item = item, units = units / scale, vendor = vendor }
    end
    return out
end

function Y.node(fields)
    if #fields ~= Y.NODE_FIELDS then return nil, "fields" end
    local prof = Y.PROF[fields[2]]
    local object = Y.int(fields[3], 1, Y.ID_MAX)
    local skill = Y.int(fields[4], 0, Y.SKILL_MAX)
    if prof == nil or object == nil or skill == nil then return nil, "range" end
    local steady, why = Y.items(fields[5], Y.STEADY_CAP, 10000)
    if steady == nil then return nil, why end
    local jackpot, whyJackpot = Y.items(fields[6], Y.JACKPOT_CAP, 1000000)
    if jackpot == nil then return nil, whyJackpot end
    return { prof = prof, object = object, reqSkill = skill, steady = steady, jackpot = jackpot }
end

-- `id:pct` entries that sum to 100 or less.
function Y.mix(field)
    local out = {}
    if field == "" then return out end
    local entries = Y.split(field, ",", Y.MIX_CAP + 1)
    if #entries > Y.MIX_CAP then return nil, "cap" end
    local sum = 0
    for i, entry in ipairs(entries) do
        local parts = Y.split(entry, ":", 3)
        if #parts ~= 2 then return nil, "fields" end
        local id, pct = Y.int(parts[1], 1, Y.ID_MAX), Y.int(parts[2], 0, 100)
        if id == nil or pct == nil then return nil, "range" end
        sum = sum + pct
        out[i] = { id = id, pct = pct }
    end
    if sum > 100 then return nil, "range" end
    return out
end

-- Read before the farm line is decoded, because a mix that names an object with no node line
-- refuses the whole document. nil where the field does not read.
function Y.mixObjects(fields)
    if fields[1] ~= "m" and fields[1] ~= "h" then return {} end
    local mix = Y.mix(fields[14] or "")
    if mix == nil then return nil end
    local out = {}
    for i, entry in ipairs(mix) do out[i] = entry.id end
    return out
end

function Y.farm(fields, nodes)
    if #fields ~= Y.FARM_FIELDS then return nil, "fields" end
    local kind = fields[1]
    if Y.RESERVED[kind] or not Y.KINDS[kind] then return nil, "kind" end
    local gathering = kind ~= "k"
    if gathering then
        -- A gathering farm leaves its kill fields empty; even a 0 there refuses the line.
        for i = 9, 13 do
            if fields[i] ~= "" then return nil, "kind" end
        end
    end
    local map = Y.int(fields[2], 1, Y.MAP_MAX)
    local key = Y.int(fields[3], 0, Y.ID_MAX)
    local lvlMin, lvlMax = Y.int(fields[4], 0, Y.LEVEL_MAX), Y.int(fields[5], 0, Y.LEVEL_MAX)
    local elite = Y.int(fields[6], 0, 100)
    local pace = Y.int(fields[7], 0, Y.PACE_MAX)
    local adj = Y.int(fields[8], 0, 100)
    local coin, grey, gear = 0, 0, 0
    if not gathering then
        coin = Y.int(fields[9], 0, Y.COPPER_MAX)
        grey = Y.int(fields[10], 0, Y.COPPER_MAX)
        gear = Y.int(fields[11], 0, Y.COPPER_MAX)
    end
    local flags = Y.int(fields[16], 0, Y.FLAGS_MAX)
    if not (map and key and lvlMin and lvlMax and elite and pace and adj and coin and grey
        and gear and flags) or not Y.ADJ[adj] then
        return nil, "range"
    end
    local centre = Y.split(fields[15], ":", 3)
    local x, y = Y.int(centre[1], 0, 100), Y.int(centre[2] or "", 0, 100)
    if #centre ~= 2 or x == nil or y == nil then return nil, "range" end
    local steady, why = Y.items(fields[12], Y.STEADY_CAP, 10000)
    if steady == nil then return nil, why end
    local jackpot, whyJackpot = Y.items(fields[13], Y.JACKPOT_CAP, 1000000)
    if jackpot == nil then return nil, whyJackpot end
    local mix, whyMix = Y.mix(fields[14])
    if mix == nil then return nil, whyMix end
    if not gathering then
        -- A level floor needs a top at or above it; 0 means not stated.
        if key == 0 or (lvlMin > 0 and (lvlMax == 0 or lvlMin > lvlMax)) then return nil, "range" end
    else
        -- A gathering farm names no creature, and its mix names only its own profession's nodes.
        if key ~= 0 or lvlMin ~= 0 then return nil, "kind" end
        for _, entry in ipairs(mix) do
            local node = nodes[entry.id]
            if node == nil then return nil, "node" end
            if node.prof ~= kind then return nil, "kind" end
        end
    end
    return { id = kind .. ":" .. map .. ":" .. key, kind = kind, map = map, key = key,
        lvlMin = lvlMin, lvlMax = lvlMax, elitePct = elite, pace = pace / 10, adjPct = adj,
        coin = coin, grey = grey, gear = gear, steady = steady, jackpot = jackpot, mix = mix,
        x = x, y = y, flags = flags }
end

-- Stops at line MAX_LINES + 1, so an oversized document is never cut whole. One final LF is
-- allowed.
function Y.lines(text)
    if find(text, Y.FORBIDDEN) then return nil, "character" end
    local out, from, last = {}, 1, #text
    if byte(text, last) == 10 then last = last - 1 end
    while true do
        local at = find(text, "\n", from, true)
        if at == nil or at > last then at = last + 1 end
        local line = sub(text, from, at - 1)
        if line == "" or byte(line, -1) == 32 then return nil, "character" end
        if #out >= Y.MAX_LINES then return nil, "lines" end
        out[#out + 1] = line
        if at > last then return out end
        from = at + 1
    end
end

--- Tests every rule that refuses the whole document and decodes the node lines; the farm lines wait
--- for their map. Answers the document, or nil and one word for the refusal.
function Y.open(text)
    if type(text) ~= "string" then return nil, "magic" end
    if #text > Y.MAX_BYTES then return nil, "size" end
    local lines, why = Y.lines(text)
    if lines == nil then return nil, why end
    if #lines > Y.MAX_LINES then return nil, "lines" end
    if lines[1] ~= Y.MAGIC then return nil, "magic" end
    local header = {}
    for i, key in ipairs(Y.HEADER) do
        local line = lines[i + 1]
        local at = line and #line <= Y.MAX_LINE and find(line, "=", 1, true)
        if not at or sub(line, 1, at - 1) ~= key then return nil, "header" end
        header[key] = sub(line, at + 1)
    end
    if header.edition ~= "forever" then return nil, "edition" end
    local doc = { header = header, nodes = {}, farms = {}, maps = {}, byMap = {}, dropped = 0,
        reasons = {}, decoded = {} }
    doc.generated = Y.int(header.generated, 0, 4102444800)
    doc.floor = Y.int(header.floor, 0, Y.ID_MAX)
    local nodes = Y.int(header.nodes, 0, Y.MAX_LINES)
    local rows = Y.int(header.rows, 0, Y.MAX_LINES)
    local addons = Y.int(header.addons, 0, Y.MAX_LINES)
    if doc.generated == nil or doc.floor == nil or not find(header.to, "^%d%d%d%d%-%d%d%-%d%d$") then
        return nil, "header"
    end
    doc.capture = {}
    if header.capture ~= "" then
        for i, pair in ipairs(Y.split(header.capture, ",")) do
            local parts = Y.split(pair, ":")
            local rev, build = Y.int(parts[1], 0, Y.ID_MAX), Y.int(parts[2] or "", 0, Y.ID_MAX)
            if #parts ~= 2 or rev == nil or build == nil then return nil, "header" end
            doc.capture[i] = { rev = rev, build = build }
        end
    end
    if nodes == nil or rows == nil or addons == nil then return nil, "header" end
    if rows > 0 and #doc.capture == 0 then return nil, "header" end
    local first = #Y.HEADER + 2
    local last = first + nodes + rows + addons
    if #lines ~= last then return nil, "count" end
    local ending = lines[last]
    local total = ending and Y.int(sub(ending, 5), 0, Y.MAX_LINES * 3)
    if sub(ending or "", 1, 4) ~= "end " then return nil, "end" end
    if total ~= nodes + rows + addons then return nil, "count" end
    doc.to = header.to
    -- A refused node line still counts its object as present, so only the farms whose mix names it
    -- are dropped, not the document.
    local present = {}
    for i = first, first + nodes - 1 do
        local line = lines[i]
        local fields = Y.split(line, ";", Y.NODE_FIELDS + 1)
        local object = Y.int(fields[3] or "", 1, Y.ID_MAX)
        if object ~= nil then
            if present[object] then return nil, "duplicate" end
            present[object] = true
        end
        local node, whyNode
        if #line > Y.MAX_LINE then
            whyNode = "length"
        elseif fields[1] ~= "n" then
            whyNode = "fields"
        else
            node, whyNode = Y.node(fields)
        end
        if node ~= nil then
            doc.nodes[node.object] = node
        else
            Y.drop(doc, whyNode)
        end
    end
    local ids = {}
    for i = first + nodes, first + nodes + rows - 1 do
        local line = lines[i]
        local fields = Y.split(line, ";", Y.FARM_FIELDS + 1)
        -- Only a line whose id reads can be a duplicate; two broken lines are each dropped instead.
        if find(fields[1] or "", "^%l$") and Y.int(fields[2] or "", 1, Y.MAP_MAX)
            and Y.int(fields[3] or "", 0, Y.ID_MAX) then
            local id = fields[1] .. ":" .. fields[2] .. ":" .. fields[3]
            if ids[id] then return nil, "duplicate" end
            ids[id] = true
        end
        local objects = #fields == Y.FARM_FIELDS and Y.mixObjects(fields) or {}
        for _, object in ipairs(objects or {}) do
            if not present[object] then return nil, "mix" end
        end
        local map = Y.int(fields[2] or "", 1, Y.MAP_MAX)
        if #line > Y.MAX_LINE then
            Y.drop(doc, "length")
        elseif map == nil then
            Y.drop(doc, #fields ~= Y.FARM_FIELDS and "fields" or "range")
        else
            local held = doc.byMap[map]
            if held == nil then
                held = {}
                doc.byMap[map] = held
                doc.maps[#doc.maps + 1] = map
            end
            held[#held + 1] = fields
        end
    end
    -- Version 1 writes no add-on lines, so only their length and field count are tested.
    for i = first + nodes + rows, last - 1 do
        local line = lines[i]
        if #line > Y.MAX_LINE or #Y.split(line, ";", Y.ADDON_FIELDS + 1) ~= Y.ADDON_FIELDS
            or sub(line, 1, 2) ~= "a;" then
            Y.drop(doc, #line > Y.MAX_LINE and "length" or "fields")
        end
    end
    table.sort(doc.maps)
    doc.count = rows
    return doc
end

function Y.drop(doc, why)
    doc.dropped = doc.dropped + 1
    why = why or "fields"
    doc.reasons[why] = (doc.reasons[why] or 0) + 1
end

--- Decodes on the map's first use, so a line refused here joins `doc.dropped` only then.
function Y.farmsOf(doc, map)
    local done = doc.decoded[map]
    if done ~= nil then return done end
    local out = {}
    for _, fields in ipairs(doc.byMap[map] or {}) do
        local farm, why = Y.farm(fields, doc.nodes)
        if farm ~= nil then
            -- `doc.off` holds the farm ids that the off list takes out.
            if not (doc.off and doc.off[farm.id]) then
                out[#out + 1] = farm
                doc.farms[farm.id] = farm
            end
        else
            Y.drop(doc, why)
        end
    end
    doc.decoded[map] = out
    doc.byMap[map] = nil
    return out
end

function Y.allFarms(doc)
    local out = {}
    for _, map in ipairs(doc.maps) do
        for _, farm in ipairs(Y.farmsOf(doc, map)) do out[#out + 1] = farm end
    end
    return out
end

--- Opened on the first call and kept. FarmDocuments.lua may put the desktop app's copy in place of
--- the shipped one, and sets the off list on either. The refusal's word is "absent" where no copy
--- shipped.
function Y.shipped()
    if Y.held == nil then
        local text = rawget(BBB, "_farmYieldsShipped")
        BBB._farmYieldsShipped = nil
        local doc, why
        if type(text) ~= "string" then
            why = "absent"
        else
            doc, why = Y.open(text)
        end
        local docs = rawget(BBB, "FarmDocuments")
        if type(docs) == "table" and type(docs.yieldsInUse) == "function" then
            local ok, inUse, inWhy = pcall(docs.yieldsInUse, doc, why)
            if ok then
                doc, why = inUse, inWhy
            else
                doc, why = nil, "absent"
            end
        end
        Y.held = { doc = doc, why = why }
    end
    return Y.held.doc, Y.held.why
end

--- The `rows=` count, read off the header lines alone so that asking decodes nothing.
function Y.headerRows(text)
    if type(text) ~= "string" then return nil end
    local from = 1
    for i = 0, #Y.HEADER do
        local at = find(text, "\n", from, true)
        if at == nil then return nil end
        local line = sub(text, from, at - 1)
        if i == 0 then
            if line ~= Y.MAGIC then return nil end
        else
            local key = Y.HEADER[i]
            if sub(line, 1, #key + 1) ~= key .. "=" then return nil end
            if key == "rows" then
                local value = sub(line, #key + 2)
                if find(value, "[^0-9]") then return nil end
                return Y.int(value, 0, Y.MAX_LINES)
            end
        end
        from = at + 1
    end
    return nil
end

function Y.anyFarm(doc)
    if type(doc) ~= "table" then return false end
    for _, map in ipairs(doc.maps) do
        if #Y.farmsOf(doc, map) > 0 then return true end
    end
    return false
end

--- Whether there is any farm to list. Until the document is opened this reads headers only, and it
--- is false while the off list takes all yields out.
function Y.listed()
    if Y.held ~= nil then return Y.anyFarm(Y.held.doc) end
    local docs = rawget(BBB, "FarmDocuments")
    local reader = type(docs) == "table" and type(docs.partOff) == "function" and type(docs.yieldsListed) == "function"
    if reader then
        local okOff, off = pcall(docs.partOff, "yields")
        if not okOff or off then return false end
    end
    if (Y.headerRows(rawget(BBB, "_farmYieldsShipped")) or 0) > 0 then return true end
    if not reader then return false end
    local ok, listed = pcall(docs.yieldsListed)
    return ok and listed == true
end

BBB.FarmYields = Y
