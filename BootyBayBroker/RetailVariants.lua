-- Exact Retail auction keys. A link without a breed or a piece without a readable level names
-- no version. The price bridge takes the wire readers off the addon at load.
local _, BBB = ...
local R = {}
BBB._retailVariants = R
local speciesStats = BBB._retailPetStats
BBB._retailPetStats = nil

local CAGE, MAX_ID = 82800, 4294967295
local plain = BBB.PlainValue

local function numberIn(n, minimum, maximum)
    if type(n) == "number" and n >= minimum and n <= maximum and n == math.floor(n) then return n end
    return nil
end

-- A canonical wire number has no sign, exponent, padding or leading zero.
local function decimal(digits, minimum, maximum)
    if digits == nil or (#digits > 1 and digits:byte() == 48) then return nil end
    return numberIn(tonumber(digits), minimum, maximum)
end

function BBB.RetailVariantItemId(key)
    key = plain(key)
    if type(key) ~= "string" or #key > 64 then return nil end
    local id, level, rank, first, second = key:match("^g:(%d+):(%d+):(%d):(%d+):(%d+)$")
    if id then
        id = decimal(id, 1, MAX_ID)
        if id and id ~= CAGE and decimal(level, 1, 65535) and decimal(rank, 0, 5)
            and decimal(first, 0, MAX_ID) and decimal(second, 0, MAX_ID) then return id end
    else
        local species, petLevel, quality, breed = key:match("^p:(%d+):(%d+):(%d):(%d+)$")
        if decimal(species, 1, MAX_ID) and decimal(petLevel, 1, 25)
            and decimal(quality, 0, 6) and decimal(breed, 1, 65535) then return CAGE end
    end
    return nil
end

-- Modifier 38 is a CraftingQuality.db2 ID. The market key carries its QualityTier.
local ranks = { 1, 2, 3, 1, 2, 3, 4, 5, [13] = 1, [14] = 2 }

-- Bonus ids precede a counted sequence of type/value pairs. Nothing after it, in particular
-- the crafter's GUID, enters the key.
local petFields = { 3, 4, 5 }
local gearFields = { 9, 28, 29, 30, 38, 41, 43, 44, 45, 46, 47, 48, 49, 50, 51 }
local marketField = {}
for _, kind in ipairs(gearFields) do marketField[kind] = true end

local function modifiers(body, capture, sharing)
    local pos = 1
    local function read()
        if pos > #body + 1 then return nil end
        local stop = body:find(":", pos, true) or #body + 1
        local cell = body:sub(pos, stop - 1)
        pos = stop + 1
        if cell == "" then return 0 end
        if not cell:match("^%d+$") then return nil end
        return decimal(cell, 0, MAX_ID)
    end
    local id = read()
    if not id or id == 0 then return nil end
    for i = 2, 12 do
        local cell = read()
        if cell == nil or (i == 7 and cell ~= 0) then return nil end
        if capture and i == 12 then capture.context = cell end
    end
    local count = read()
    if not count or count > 128 then return nil end
    for i = 1, count do
        local bonus = read()
        if not bonus or bonus < 1 then return nil end
        if capture then capture.bonuses[i] = bonus end
    end
    local n = pos > #body + 1 and 0 or read()
    if not n or n > 64 then return nil end
    local result = {}
    for _ = 1, n do
        local kind, value = read(), read()
        if not kind or not value or result[kind] ~= nil then return nil end
        result[kind] = value
        if capture and ((id == CAGE and (kind == 3 or kind == 4 or kind == 5))
            or (id ~= CAGE and (kind == 29 or kind == 30 or kind == 38
                or (sharing and marketField[kind])))) then
            capture.modifiers[kind] = value
        end
    end
    return id, result
end

local function houseCell(key, name)
    local raw = key[name]
    local value = plain(raw)
    if type(raw) == "nil" then return 0 end
    return numberIn(value, 0, MAX_ID)
end

-- A cage or piece can be quoted separately. A pet outside a cage cannot.
local byVersion = { [2] = true, [4] = true, [17] = true, [19] = true }
function BBB:RetailItemHasOnePrice(id, reader)
    id = plain(id)
    if not numberIn(id, 1, MAX_ID) then return false end
    if id == CAGE then return false, true end
    if type(reader) == "nil" then
        local items = plain(rawget(_G, "C_Item"))
        if type(items) == "table" then reader = plain(items.GetItemInfoInstant) end
    end
    if type(reader) ~= "function" then return false end
    local ok, held, _, _, _, _, class, sub = pcall(reader, id)
    class = numberIn(plain(class), 0, 20)
    if not ok or plain(held) ~= id or not class then return false end
    if class == 20 then
        -- Housing decor and dyes each have their own item id.
        sub = plain(sub)
        return sub == 0 or sub == 1, false
    end
    return not byVersion[class], class == 2 or class == 4 or class == 19
end

function BBB.RetailRequiresVariant(id)
    return not BBB:RetailItemHasOnePrice(id)
end

local function gearKey(link, id, mods, house)
    local items = rawget(_G, "C_Item")
    if type(items) ~= "table" then return nil end
    local ok, held, _, _, _, _, class = pcall(items.GetItemInfoInstant, link)
    if not ok or plain(held) ~= id then return nil end
    class = plain(class)
    if class ~= 2 and class ~= 4 and class ~= 19 then return nil end
    local available, level, preview = pcall(items.GetDetailedItemLevelInfo, link)
    if not available or plain(preview) ~= false then return nil end
    level = numberIn(plain(level), 1, 65535)
    if not level or (mods[38] ~= nil and not ranks[mods[38]]) then return nil end
    local first, second = mods[29] or 0, mods[30] or 0
    if type(house) ~= "nil" then
        house = plain(house)
        if type(house) ~= "table" or houseCell(house, "itemID") ~= id
            or houseCell(house, "itemSuffix") ~= 0 or houseCell(house, "battlePetSpeciesID") ~= 0 then
            return nil
        end
        local houseLevel = houseCell(house, "itemLevel")
        local a, b = houseCell(house, "craftedSecondaryStat1"), houseCell(house, "craftedSecondaryStat2")
        local statKeys = BBB.INTERFACE and BBB.INTERFACE >= 120200
        if not a or not b or (houseLevel ~= 0 and houseLevel ~= level)
            or ((statKeys or a ~= 0) and mods[29] and first ~= a)
            or ((statKeys or b ~= 0) and mods[30] and second ~= b) then
            return nil
        end
        if a ~= 0 then first = a end
        if b ~= 0 then second = b end
    end
    return table.concat({ "g", id, level, ranks[mods[38]] or 0, first, second }, ":"), id
end

local function petKey(species, level, quality, breed)
    if not numberIn(species, 1, MAX_ID) or not numberIn(level, 1, 25)
        or not numberIn(quality, 0, 6) or not numberIn(breed, 1, 65535) then return nil end
    return table.concat({ "p", species, level, quality, breed }, ":"), CAGE
end

local function resolve(link, house, capture, sharing)
    link = plain(link)
    if type(link) ~= "string" or #link > 2048 or BBB:GetGameVersion() ~= "retail" then return nil end
    local body = link:match("^item:([^|]+)$")
    if not body then
        local bare = link:match("^|c%x%x%x%x%x%x%x%x(.*)$") or link:match("^|cn[%w_]+:?(.*)$") or link
        local name, ending
        body, name, ending = bare:match("^|Hitem:([^|]+)|h%[(.-)%]|h(.*)$")
        if not body or (ending ~= "" and ending ~= "|r") then return nil end
        -- Quality icons belong to the caption only. Leave the full original link to C_Item.
        if name:find("|", 1, true) then
            name = name:gsub("|A[^|]+|a", ""):gsub("|T[^|]+|t", "")
            if name:find("|", 1, true) then return nil end
        end
    end
    local id, mods = modifiers(body, capture, sharing)
    if not id then return nil end
    if id ~= CAGE then return gearKey(link, id, mods, house) end
    -- The low bits of BattlePetBreed hold the breed; the top byte holds quality.
    if not mods[4] then return nil end
    if type(house) ~= "nil" then
        house = plain(house)
        if type(house) ~= "table" or houseCell(house, "itemID") ~= CAGE
            or houseCell(house, "battlePetSpeciesID") ~= mods[3] or houseCell(house, "itemSuffix") ~= 0
            or houseCell(house, "craftedSecondaryStat1") ~= 0
            or houseCell(house, "craftedSecondaryStat2") ~= 0 then return nil end
    end
    return petKey(mods[3], mods[5], math.floor(mods[4] / 16777216), mods[4] % 16777216)
end

function BBB.RetailVariantKey(link, house)
    local ok, key, id = pcall(resolve, link, house)
    if ok then return key, id end
    return nil
end

-- Only the scanner gets a scratch copy of the fields that identify the listing.
R.scan = { gearFields = gearFields, petFields = petFields }
BBB._retailScan = R.scan
function R.scan.identify(link, expected, capture, sharing)
    for i = #capture.bonuses, 1, -1 do capture.bonuses[i] = nil end
    for kind in pairs(capture.modifiers) do capture.modifiers[kind] = nil end
    local ok, key, id = pcall(resolve, link, nil, capture, sharing)
    if not ok or not key or id ~= expected then return nil end
    capture.key = key
    return capture
end

-- Auction records with an explicit breed can be priced exactly. A battlepet: link shows only
-- three stats; paired breeds have identical stats and are never an exact key.
function BBB.RetailPetKey(species, level, quality, breed)
    return petKey(plain(species), plain(level), plain(quality), plain(breed))
end

-- BattlePetBreedState.db2, in order of breed 3 through 12. The other ten differ only in sex.
local breeds = {
    { 1700, 1700, 1700 }, { 2000, 1600, 1600 }, { 1600, 2000, 1600 }, { 1600, 1600, 2000 },
    { 1780, 1600, 1780 }, { 1780, 1780, 1600 }, { 1600, 1780, 1780 }, { 1780, 1680, 1680 },
    { 1680, 1780, 1680 }, { 1680, 1680, 1780 },
}

-- The two possible breeds for a tooltip, or nil where rounding leaves more than one pair.
function BBB.RetailPetStatPair(species, level, quality, health, power, speed)
    species, level, quality = plain(species), plain(level), plain(quality)
    health, power, speed = plain(health), plain(power), plain(speed)
    if not numberIn(species, 1, MAX_ID) or not numberIn(level, 1, 25) or not numberIn(quality, 0, 5)
        or not numberIn(health, 1, 65535) or not numberIn(power, 1, 65535)
        or not numberIn(speed, 1, 65535) then return nil end
    local stats = speciesStats and speciesStats[species]
    if not stats then return nil end
    local p, s, h = stats:match("^(%-?%d+):(%-?%d+):(%-?%d+)$")
    p, s, h = tonumber(p), tonumber(s), tonumber(h)
    local factor = level * (10 + quality)
    local choice
    for i, base in ipairs(breeds) do
        -- Accept either direction at a half: the client multiplies by a float.
        if math.abs((base[1] + p) * factor - power * 2000) <= 1000
            and math.abs((base[2] + s) * factor - speed * 2000) <= 1000
            and math.abs((base[3] + h) * factor - (health - 100) * 400) <= 200 then
            if choice then return nil end
            choice = i + 2
        end
    end
    if choice then return choice, choice + 10 end
    return nil
end

-- Relative freshness alone misses a collector outage that leaves both books equally old.
-- An unlisted row is allowed to be older because neither of its current amounts is present.
function R.accept(payload, row, itemId, fields)
    local at = payload.itemObservedAt[itemId]
    local newest, fetched = payload.observedAt, payload.downloadTime
    if not numberIn(fetched, 1, 2 ^ 53 - 1) or not numberIn(newest, 1, fetched)
        or not numberIn(at, 1, newest) then return false end
    local flags = row[fields.valueFlags]
    if flags == 32 then
        return row[fields.minBuyout] == nil and row[fields.marketValue] == nil
            and row[fields.numAuctions] == 0
            and (not fields.lastSeenBuyout or numberIn(row[fields.lastSeenBuyout], 1, 10 ^ 12) ~= nil)
    end
    if row[fields.numAuctions] == 0 then return false end
    return (flags == nil or flags == 0) and row[fields.lastSeenBuyout] == nil
        and fetched - newest <= 3 * 3600 and newest - at <= 3 * 3600
end

-- A lagging row can have a last sighting without any evidence that its market was swept again.
function R.absentAt(bucket, id, now)
    local times = bucket.retailAbsentAt
    local seen = bucket.itemObservedAt and bucket.itemObservedAt[id]
    if type(times) ~= "table" or type(now) ~= "number" or not numberIn(seen, 1, now) then return end
    local at = numberIn(times[id], seen, now)
    if at and at <= bucket.observedAt and bucket.observedAt - at <= 3 * 3600 then return at end
end

function R.delivery(self, bucket)
    if not bucket or bucket.packaged or bucket.gameVersion ~= "retail" or bucket.deliveryMode ~= nil then
        return false
    end
    local ok, game = pcall(self.GetGameVersion, self)
    return ok and game == "retail"
end

function R.read(cell, bucket, now)
    if type(cell) ~= "string" or #cell > 55 then return nil end
    local low, usual, count, extra = cell:match("^(%d+):(%d*):(%d+)(.*)$")
    low, count = decimal(low, 1, 10 ^ 12), decimal(count, 1, 2147483647)
    if not low or not count then return nil end
    local at = bucket.retailVariantsAt
    if extra ~= "" then
        at = decimal(extra:match("^:(%d+)$"), 1, bucket.downloadTime)
        if not at or bucket.downloadTime - at > 3 * 3600 then return nil end
    end
    if now and now >= at + BBB.HELD_VERDICT_MAX_AGE_SECONDS then return nil end
    if usual == "" then return low, nil, count, at end
    usual = decimal(usual, 1, 10 ^ 12)
    if not usual then return nil end
    return low, usual, count, at
end

-- Keep the index independent of the clock. Several versions of one item can expire separately.
function R.index(map, bucket)
    local byItem, dates, seen, n = {}, {}, {}, 0
    for key, cell in pairs(map) do
        n = n + 1
        if n > 50000 then return {}, {} end
        local id = BBB.RetailVariantItemId(key)
        local _, _, _, at = R.read(cell, bucket)
        if id and at then
            local list = byItem[id]
            if not list then list = { latest = at, keys = {} } byItem[id] = list end
            if at > list.latest then list.latest = at end
            list.keys[key] = at
            if not seen[at] then
                seen[at] = true
                dates[#dates + 1] = at
            end
        end
    end
    table.sort(dates)
    return byItem, dates
end

-- At most one stamp per second in the three-hour window, regardless of the number of listings.
function R.nextExpiry(dates, now)
    local first, last = 1, #dates
    local age = BBB.HELD_VERDICT_MAX_AGE_SECONDS
    while first <= last do
        local mid = math.floor((first + last) / 2)
        if dates[mid] + age <= now then first = mid + 1 else last = mid - 1 end
    end
    if dates[first] then return dates[first] + age end
end

-- A tooltip needs dates only. Build those in small turns, leaving the full listing index lazy.
function R.deadline(map, bucket, now)
    if not bucket.retailDates and not bucket.readingDates then
        local cursor, dates, seen, count = nil, {}, {}, 0
        local function turn()
            if bucket.retailDates then return end
            for _ = 1, 192 do
                local key, cell = next(map, cursor)
                if key == nil or count == 50000 then
                    table.sort(dates)
                    bucket.retailDates, bucket.readingDates = dates, nil
                    return
                end
                cursor, count = key, count + 1
                local _, _, _, at = R.read(cell, bucket)
                if at and not seen[at] and BBB.RetailVariantItemId(key) then
                    seen[at] = true
                    dates[#dates + 1] = at
                end
            end
            if not BBB.ClientAfter(0, turn) then bucket.readingDates = nil end
        end
        bucket.readingDates = true
        turn()
    end
    if bucket.retailDates then return R.nextExpiry(bucket.retailDates, now) end
    -- Even a full three-hour-old quote is still live until this instant.
    return math.max(now + 1, bucket.downloadTime - 10800 + BBB.HELD_VERDICT_MAX_AGE_SECONDS)
end
