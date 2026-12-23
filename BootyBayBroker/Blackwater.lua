-- Blackwater.lua — WoW Forever: what the neutral goblin auction house asked for an item, for one
-- row of the Market's item page and nothing else (BBB:BlackwaterPrice). Two readings of the
-- player's own, the newer one answered: what that house showed him this session, which AHSeen.lua
-- hands over, and his last scan there while the saved file still holds it. A market of its own: no
-- quote, tooltip, bag value, total, post price, alert or other decision reads it.

local _, BBB = ...

local shared = BBB._scanShared or {}

-- The file's functions and what the house showed: `items[id]` is { unit, at, listings, units }, one
-- realm's at a time.
local B = { house = nil, items = {}, scan = {} }

function B.whole(value)
    value = tonumber(BBB.PlainValue(value))
    if not value or value ~= value or value < 1 or value >= 2 ^ 53 or value ~= math.floor(value) then
        return nil
    end
    return value
end

-- This realm's goblin house as its scan is kept, "<region>/<Realm>-Neutral", or nil.
function B.key()
    local ok, key = pcall(function()
        if BBB:GetGameVersion() ~= "forever" then return nil end
        local region, realm = BBB:GetUploadRegionKey(), BBB:GetUploadRealmName()
        if type(region) ~= "string" or type(realm) ~= "string" then return nil end
        return region .. "/" .. realm .. "-Neutral"
    end)
    return ok and key or nil
end

--- What the goblin house showed for `itemId`: `unit` past any bait at `at`, `rows` the other
--- sellers' listings as the search answer has them (`count` units each, a good's row one price,
--- `sellers.count` of them at it). Answers whether it was kept.
function BBB:BlackwaterNote(itemId, unit, at, rows)
    local key, id = B.key(), B.whole(itemId)
    unit, at = B.whole(unit), B.whole(at)
    if key == nil or not (id and unit and at) or type(rows) ~= "table" then return false end
    local listings, units = 0, 0
    for _, row in ipairs(rows) do
        local sellers = type(row) == "table" and type(row.sellers) == "table" and row.sellers.count or nil
        listings = listings + (B.whole(sellers) or 1)
        units = units + (type(row) == "table" and B.whole(row.count) or 0)
    end
    if B.house ~= key then B.house, B.items = key, {} end
    B.items[id] = { unit, at, listings, units }
    return true
end

-- The same four figures off the scan of that house in the saved file, its packed rows searched for
-- the item alone; false where it holds none, and for a scan of another collection generation or
-- ahead of the clock, as no reader takes one. Held for the last item asked.
function B.scanned(key, id)
    if type(shared.currentEnvelope) ~= "function" then return false end
    local envelope = shared.currentEnvelope(key)
    if type(envelope) ~= "table" or type(envelope.auctionsPacked) ~= "table" then return false end
    local stamped, current = envelope.collectionGeneration, BBB:CollectionGeneration()
    if stamped ~= nil and current ~= nil and stamped ~= current then return false end
    local at, now = B.whole(envelope.scannedAt), B.whole(BBB:ServerNow())
    if at == nil or now == nil or at > now then return false end
    local held = B.scan
    if held.envelope == envelope and held.id == id then return held.found end
    local least, listings, units = nil, 0, 0
    local own = ("%d,"):format(id)
    for _, chunk in ipairs(envelope.auctionsPacked) do
        local pos = type(chunk) == "string" and (chunk:sub(1, #own) == own and 1
            or select(2, chunk:find(";" .. own, 1, true))) or nil
        while pos do
            if pos ~= 1 then pos = pos - #own + 1 end
            local count, unit = chunk:match("^%d+,(%d+),(%d+),", pos)
            count, unit = B.whole(count), B.whole(unit)
            if count and unit then
                least, listings, units = math.min(least or unit, unit), listings + 1, units + count
            end
            pos = select(2, chunk:find(";" .. own, pos, true))
        end
    end
    held.envelope, held.id = envelope, id
    held.found = least ~= nil and { least, at, listings, units } or false
    return held.found
end

--- BBB:BlackwaterPrice(itemId) -> copper, at, units, scanned
--- The newest of the two: the lowest unit, when it was read, how many units stood listed and whether
--- the player's scan read it. nil off WoW Forever, behind either kill switch, for an item that comes
--- in versions, where neither reading holds it, and for a single listing, which may be anyone's joke.
function BBB:BlackwaterPrice(itemId)
    if BBB.AH_SEEN_ENABLED ~= true or not BBB.IN_GAME_PRICE_DELIVERY_ENABLED then return nil end
    local key, id = B.key(), B.whole(itemId)
    if key == nil or id == nil then return nil end
    local rule = BBB.MarketDeals
    if type(rule) == "table" and rule.versionsDiffer(self, id) then return nil end
    local seen = B.house == key and B.items[id] or nil
    local scan = B.scanned(key, id) or nil
    local found = seen
    if scan ~= nil and (seen == nil or scan[2] > seen[2]) then found = scan end
    if found == nil or found[3] < 2 then return nil end
    return found[1], found[2], found[4], found == scan
end
