-- ScanPrices.lua: prices the game from the player's own last scan. Every read goes through
-- `openScanPrices`. Loads after ScanStore.lua, whose readers it takes, and before Scanner.lua.

local _, BBB = ...

local shared = BBB._scanShared
local LOCAL_SCAN_STORE, currentEnvelope, exportRows =
    shared.LOCAL_SCAN_STORE, shared.currentEnvelope, shared.exportRows
local localStoreOnly = shared.localStoreOnly
local itemClassReader, ownScanPriceable = shared.itemClassReader, shared.ownScanPriceable
local scanMaxRows, scanPriceWindowMax = shared.scanMaxRows, shared.scanPriceWindowMax
local exportStoredListeners = shared.exportStoredListeners
local LOW_LEVELS_MAX = shared.LOW_LEVELS_MAX

-- Seconds a scan may price the game where prices are also delivered; the website grants the same
-- time for an uploaded scan. Zero or less switches this source off on every edition.
BBB.SCAN_PRICE_WINDOW_SECONDS = BBB.SCAN_PRICE_WINDOW_SECONDS or 3 * 60 * 60

-- ── The scan-fresh in-game price source ─────────────────────────────────────
--
-- Locals, because any addon can reach BBB. The map always belongs to the envelope (the stored scan)
-- beside it, and a withdrawal of consent closes both.
local scanPriceMap = nil   -- itemId -> the lowest unit buyout the sweep banked (OUR copy)
local scanPriceKey = nil   -- the fail-closed identity key the envelope was written under
local scanPriceAt = nil    -- the envelope's OWN scannedAt, never the adoption's clock
-- The stored scan the map was built from, compared by identity: its time is in whole seconds, so a
-- scan replaced within the same second would pass.
local scanPriceEnvelope = nil
-- itemId -> the scan's own price level, where an item's lowest buyout is far below it, or nil.
local scanLevelMap = nil
-- What the level pass answered of the sweep's goods for the Market's Deals: itemId -> the level
-- its min buyout stands a deal's share under, or false; and the units standing there, or in the
-- session that swept them all the units of a good with too few auctions for a level. nil until
-- asked after an install, false where nothing kept describes this sweep.
local scanGoods, scanStanding = nil, nil

-- Kept only once true, since a region not known yet may be known later.
local scanPricePoolEligible = false

-- Kept once it is known, because it is asked for every priced slot.
local scanKeyMemo = nil
-- On a WoW Forever market that only the player's own scan prices, the key can change during the
-- session, so it is held for KEY_HOLD_SECONDS instead. `built` is the held key that the snapshot was
-- last built for, nil after a build for a kept one, `rebuilding` guards that build, and `telling` its
-- one notice.
local heldKey = { key = nil, at = nil, built = nil, rebuilding = false, telling = false }
local KEY_HOLD_SECONDS = 1

-- Keeps an item's lowest unit buyout. Item ids are below 2^31 and prices at most
-- SCAN_PRICE_MAX_COPPER, the most Bridge.lua shows; a saved summary may hold anything, and readers
-- hand these figures on unchecked.
local recordScanPrice, scanCopper
do
    local SCAN_PRICE_MAX_COPPER = 10 ^ 12

    scanCopper = function(copper)
        return type(copper) == "number" and copper == copper and copper > 0
            and copper <= SCAN_PRICE_MAX_COPPER and copper == math.floor(copper)
    end

    recordScanPrice = function(prices, itemId, unitBuyout)
        if type(itemId) ~= "number" or itemId ~= itemId or itemId < 1 or itemId >= 2 ^ 31
            or itemId ~= math.floor(itemId) then
            return
        end
        if not scanCopper(unitBuyout) then return end
        local held = prices[itemId]
        if held == nil or unitBuyout < held then prices[itemId] = unitBuyout end
    end
end

-- Calls `visit` for each `id:unit` pair until it answers true. A corrupt pair costs only itself.
local function eachPackedPair(packed, visit)
    for i = 1, #packed do
        local chunk = packed[i]
        if type(chunk) == "string" then
            local pos, len = 1, #chunk
            while pos <= len do
                local _, _, id, unit, after = chunk:find("^(%d+):(%d+)()", pos)
                if id and (after > len or chunk:sub(after, after) == ",") then
                    if visit(tonumber(id), tonumber(unit)) then return end
                    pos = after + 1
                else
                    local stop = chunk:find(",", pos, true)
                    pos = stop and stop + 1 or len + 1
                end
            end
        end
    end
end

-- The saved price levels that still make sense beside `prices`: the item is priced below the level
-- and has no versions. WoW Forever only; nil where there are none.
local function levelsOf(envelope, prices)
    local packed = envelope.lowLevelsPacked
    if type(packed) ~= "table" or envelope.gameVersion ~= "forever"
        or type(BBB.ItemVersionKind) ~= "function" then
        return nil
    end
    local levels, read = nil, 0
    eachPackedPair(packed, function(id, level)
        read = read + 1
        local min = prices[id]
        if min ~= nil and scanCopper(level) and level > min then
            local ok, kind = pcall(BBB.ItemVersionKind, BBB, id)
            if ok and kind == "item" then
                levels = levels or {}
                levels[id] = level
            end
        end
        return read >= LOW_LEVELS_MAX
    end)
    return levels
end

-- The goods of the newest sweep alone are kept on disk, for a /reload: `db.global.scanLevels`,
-- the market key and stamp of the sweep they describe and its goods as `id:level:units`, a level
-- of 0 for a no and units past a full stack of anything cut to GOODS_UNITS_MAX. More goods than
-- GOODS_MAX keep none: a set cut short would leave out a no.
local GOODS_PER_CHUNK = 2000
local GOODS_MAX = 4000
local GOODS_UNITS_MAX = 9999

local function keepGoods(key, at, goods, standing)
    local global = type(BBB.db) == "table" and BBB.db.global or nil
    if type(global) ~= "table" then return end
    local chunks, cells, n, total = {}, {}, 0, 0
    for id, level in pairs(goods) do
        n, total = n + 1, total + 1
        cells[n] = ("%.0f:%.0f:%.0f"):format(id, level or 0,
            math.min(level and standing[id] or 0, GOODS_UNITS_MAX))
        if n == GOODS_PER_CHUNK then
            chunks[#chunks + 1] = table.concat(cells, ",", 1, n)
            n = 0
        end
    end
    if n > 0 then chunks[#chunks + 1] = table.concat(cells, ",", 1, n) end
    global.scanLevels = total <= GOODS_MAX and { key = key, at = at, packed = chunks } or nil
end

local function readGoods()
    scanGoods, scanStanding = false, nil
    local global = type(BBB.db) == "table" and BBB.db.global or nil
    local kept = type(global) == "table" and global.scanLevels or nil
    if type(kept) ~= "table" or type(kept.packed) ~= "table" or kept.key ~= scanPriceKey
        or kept.at ~= scanPriceAt then
        return
    end
    local goods, standing = {}, {}
    for _, chunk in ipairs(kept.packed) do
        for id, level, units in (type(chunk) == "string" and chunk or ""):gmatch("(%d+):(%d+):(%d+)") do
            id, level = tonumber(id), tonumber(level)
            goods[id] = scanCopper(level) and level or false
            standing[id] = goods[id] and tonumber(units) or nil
        end
    end
    scanGoods, scanStanding = goods, standing
end

-- Kept up as each row is stored, never in one pass at the end of the scan.
local function noteScanPrice(holder, itemId, unitBuyout)
    local prices = holder.priceMap
    if not prices then
        prices = {}
        holder.priceMap = prices
    end
    recordScanPrice(prices, itemId, unitBuyout)
end

local function frameNow()
    local ok, now = pcall(rawget(_G, "GetTime"))
    now = ok and BBB.PlainValue(now) or nil
    if type(now) ~= "number" or now ~= now or now < 0 or now >= math.huge then return nil end
    return now
end

-- Whether the key is held for a moment rather than kept: WoW Forever, on a market that only the
-- player's own scan prices or in a region only supposed.
local function keyHeldHere()
    if type(BBB.OwnScanRealm) ~= "function" then return false end
    local okVersion, version = pcall(BBB.GetGameVersion, BBB)
    if not okVersion or version ~= "forever" then return false end
    local okLocal, only = pcall(BBB.LocalSweepOnlyMarket, BBB)
    if okLocal and only == true then return true end
    return BBB.ClientCall(BBB.RegionUnsettled, BBB) == true
end

local function scanExportKey()
    if scanKeyMemo then return scanKeyMemo end
    if heldKey.at ~= nil then
        local now = frameNow()
        if now and now >= heldKey.at and now - heldKey.at < KEY_HOLD_SECONDS then
            return heldKey.key
        end
        heldKey.key, heldKey.at = nil, nil
    end
    if keyHeldHere() then
        local key = BBB:OwnScanKey()
        if key then heldKey.key, heldKey.at = key, frameNow() end
        return key
    end
    local region = BBB:GetUploadRegionKey()
    if not region then return nil end
    if not BBB:GetUploadRealmName() then return nil end
    local faction = BBB:GetFactionKey()
    if faction ~= "Alliance" and faction ~= "Horde" then return nil end
    scanKeyMemo = region .. "/" .. BBB:GetRealmKey()
    return scanKeyMemo
end

-- The next read asks for the identity again.
local function forgetScanKey()
    scanKeyMemo = nil
    heldKey.key, heldKey.at = nil, nil
end

-- ── Snapshot listeners ──────────────────────────────────────────────────────
--
-- A listener gets the market key, or nil when the snapshot closes. Never the envelope: any addon
-- can register here, and that table is the stored export itself.
local snapshotListeners = {}
function BBB:RegisterScanSnapshotListener(fn)
    if type(fn) ~= "function" then return false end
    snapshotListeners[#snapshotListeners + 1] = fn
    return true
end
local function notifyScanSnapshotChanged(key)
    if BBB.OnScanSnapshotChanged then pcall(BBB.OnScanSnapshotChanged, BBB) end
    for i = 1, #snapshotListeners do pcall(snapshotListeners[i], key) end
    local shell = BBB.UI
    if type(shell) == "table" and type(shell.RepaintOpenSection) == "function" then
        pcall(shell.RepaintOpenSection)
    end
end

-- Call `fn()` once the open sweep's goods have been read for their levels (BBB:ScanLevelsRead). That is
-- no price: who reads those is told by the listeners above, and only where one moved.
local levelsListeners = {}
function BBB:RegisterScanLevelsListener(fn)
    if type(fn) ~= "function" then return false end
    levelsListeners[#levelsListeners + 1] = fn
    return true
end

-- For a changed WoW Forever ruleset reading. The snapshot closes if its key no longer matches.
function BBB:ResetScanIdentity()
    forgetScanKey()
    scanPricePoolEligible = false
    notifyScanSnapshotChanged(nil)
    for i = 1, #exportStoredListeners do pcall(exportStoredListeners[i], nil) end
end

-- Copies `map`, since a resumed scan goes on writing to it, unless `owned` says that its maker is
-- done with it: a Retail map is too large to copy in one frame. An empty map installs nothing,
-- because a snapshot without prices must look like none.
local function installScanPrices(map, key, envelope, owned)
    scanPriceMap, scanPriceKey, scanPriceAt, scanPriceEnvelope = nil, nil, nil, nil
    scanLevelMap, scanGoods, scanStanding = nil, nil, nil
    if type(map) ~= "table" or next(map) == nil then
        if not shared.retail or not shared.retail.held(envelope) then return end
        map = {}
    end
    if type(key) ~= "string" or type(envelope) ~= "table" then return end
    local held = map
    if not owned then
        held = {}
        for itemId, unitBuyout in pairs(map) do held[itemId] = unitBuyout end
    end
    scanPriceMap, scanPriceKey, scanPriceAt = held, key, envelope.scannedAt
    scanPriceEnvelope = envelope
    scanLevelMap = levelsOf(envelope, held)
end

-- Takes a scan's prices only where they were stored, with the time read back from the stored scan.
-- `writtenKey` must be this client's own market: a goblin house's scan prices nothing here.
local function adoptScanPrices(holder, stored, writtenKey, writtenEnvelope)
    if not stored then return end
    local key = scanExportKey()
    -- A held key can be older than the identity the scan was stored under, so it is asked once
    -- more.
    if writtenKey ~= nil and writtenKey ~= key and key ~= scanKeyMemo then
        forgetScanKey()
        key = scanExportKey()
    end
    if not key then return end
    if writtenKey ~= nil and writtenKey ~= key then return end
    local envelope = writtenEnvelope
    if type(envelope) ~= "table" then
        envelope = currentEnvelope(key, localStoreOnly() and LOCAL_SCAN_STORE or nil)
    end
    installScanPrices(holder and holder.priceMap, key, envelope, holder and holder.owned)
    heldKey.built = key ~= scanKeyMemo and key or nil
    notifyScanSnapshotChanged(scanPriceMap and key or nil)
end

-- Set when the rebuild at login found no identity yet; the next read tries again.
local scanRebuildPending = false

-- A saved scan's prices, or nil where it has none. A Retail summary is filtered again, since one
-- price cannot describe an item whose id covers several levels or bonuses.
local function pricesOf(envelope)
    local okVersion, version = pcall(BBB.GetGameVersion, BBB)
    local judged = envelope.gameVersion == "retail" or (okVersion and version == "retail")
    local reader = judged and itemClassReader() or nil
    local function record(prices, id, unit)
        if judged and not ownScanPriceable(id, reader) then return end
        recordScanPrice(prices, id, unit)
    end
    -- The summary first: about 1,300 pairs against 40,000 rows. An empty one is an answer, not a
    -- fault: the scan priced nothing, or its rows are only part of a house and their lowest prices
    -- prove nothing.
    local packedSummary = envelope.priceSummaryPacked
    if type(packedSummary) == "table" then
        if next(packedSummary) == nil then return nil end
        local fromSummary = {}
        eachPackedPair(packedSummary, function(id, unit) record(fromSummary, id, unit) end)
        if next(fromSummary) ~= nil then return fromSummary end
    end
    local summary = envelope.priceSummary
    if type(summary) == "table" then
        if next(summary) == nil then return nil end
        local fromSummary = {}
        for id, unit in pairs(summary) do record(fromSummary, id, unit) end
        if next(fromSummary) ~= nil then return fromSummary end
    end
    -- The row limit applies again when the rows are read back.
    local prices = {}
    for itemId, _, unitBuyout in exportRows(envelope, scanMaxRows()) do
        record(prices, itemId, unitBuyout)
    end
    return prices
end

-- Rebuilds from the saved data, so that a /reload keeps the prices. With `armRetry` the first read
-- after the identity is known tries again: a Pandaren has no faction until they choose one.
local function rebuildScanPrices(armRetry)
    scanPriceMap, scanPriceKey, scanPriceAt, scanPriceEnvelope = nil, nil, nil, nil
    scanLevelMap, scanGoods, scanStanding = nil, nil, nil
    local key = scanExportKey()
    if not key then
        if armRetry then scanRebuildPending = true end
        return
    end
    scanRebuildPending = false
    heldKey.built = key ~= scanKeyMemo and key or nil
    -- The newer of the uploaded and the local scan. A corrupt time sorts oldest.
    local envelope = currentEnvelope(key)
    local held = currentEnvelope(key, LOCAL_SCAN_STORE)
    if held and (not envelope or shared.madeAt(held) > shared.madeAt(envelope)) then
        envelope = held
    end
    if not envelope then return end
    installScanPrices(pricesOf(envelope), key, envelope)
end

-- Whether no delivered prices exist to agree with: an install without the desktop app, a market
-- that only the player's own scan prices, or a Retail market with no fresh delivery. Asked on every
-- read, since that can change.
local function noDeliveredWindow()
    local okAlone, alone = pcall(BBB.IsStandalone, BBB)
    if okAlone and alone == true then return true end
    local region = scanPriceKey:match("^(.-)/")
    local okLocal, sweepsLocally = pcall(BBB.LocalSweepOnlyMarket, BBB, region)
    if okLocal and sweepsLocally == true then return true end
    local okRetail, retail = pcall(BBB.RetailOwnScanMarket, BBB, region)
    if not (okRetail and retail == true) then return false end
    -- A delivery that cannot be read is not taken for a missing one.
    local okHeld, held = pcall(BBB.FreshDeliveryHeld, BBB)
    return okHeld and held == false
end

-- The scan's time, when it stops pricing (nil for never) and whether it is open-ended; nil where it
-- may not price now.
local function envelopeWindow(envelope)
    local at = envelope.scannedAt
    if type(at) ~= "number" or at <= 0 or at >= 2 ^ 53 or at ~= math.floor(at) then
        return nil
    end
    -- Refused only where both sides name a generation and they differ, which means that the website
    -- account changed. Older scans carry none.
    local stamped = envelope.collectionGeneration
    if stamped ~= nil then
        local current = BBB:CollectionGeneration()
        if current ~= nil and current ~= stamped then return nil end
    end
    local now = BBB:ServerNow()
    -- NaN is refused by name: every comparison with it is false, so the checks below would let it
    -- through for good.
    if type(now) ~= "number" or now ~= now or now <= 0 then return nil end
    if at > now then return nil end
    -- Before the WoW Forever rule, so that zero switches the source off there too. An unreadable
    -- setting means the default, never zero.
    local window = BBB.StoredBound(BBB.SCAN_PRICE_WINDOW_SECONDS, 3 * 60 * 60)
    if type(window) ~= "number" or window ~= window or window <= 0 then return nil end
    -- A WoW Forever scan prices until it is replaced. Both the client and the scan must say WoW
    -- Forever, so a copied Classic scan never becomes open-ended.
    local continuous = false
    if envelope.gameVersion == "forever" and type(BBB.GetGameVersion) == "function" then
        local ok, version = pcall(BBB.GetGameVersion, BBB)
        continuous = ok and version == "forever"
    end
    if continuous then return at, nil, true end
    -- AppData.lua could set any window, so a ceiling holds as well. Where no prices are delivered,
    -- the ceiling alone applies.
    local ceiling = scanPriceWindowMax()
    if window > ceiling or noDeliveredWindow() then window = ceiling end
    if now - at >= window then return nil end
    return at, at + window, false
end

-- Every read of the snapshot passes here, and every doubt closes it: a changed identity, a
-- withdrawn or replaced scan, another account's generation, a time that is impossible or ahead of
-- the clock, an unreadable clock, or a window that has ended. Answers the map, the scan's time and
-- when it stops pricing.
local function openScanPrices()
    if scanRebuildPending then rebuildScanPrices() end
    -- The held key has changed, or given way to a kept one, so the snapshot is rebuilt once for it.
    if (heldKey.built ~= nil or heldKey.at ~= nil) and not heldKey.rebuilding then
        local key = scanExportKey()
        if key ~= nil and key ~= heldKey.built and (key ~= scanKeyMemo or heldKey.built ~= nil) then
            local before = scanPriceEnvelope
            heldKey.rebuilding = true
            pcall(rebuildScanPrices)
            heldKey.rebuilding = false
            -- Listeners hear of it a frame later, once this read has returned.
            if scanPriceEnvelope ~= before and not heldKey.telling then
                heldKey.telling = true
                local armed = BBB.ClientAfter(0, function()
                    heldKey.telling = false
                    notifyScanSnapshotChanged(scanPriceMap and scanPriceKey or nil)
                end)
                if not armed then heldKey.telling = false end
            end
        end
    end
    if not scanPriceMap then return nil end
    if not scanPricePoolEligible then
        if not (BBB:HasPricePool() or BBB:LocalSweepOnlyMarket()) then return nil end
        scanPricePoolEligible = true
    end
    if scanExportKey() ~= scanPriceKey then return nil end
    -- The stored scan is looked up on every read. It must be the same table with the same time, so
    -- a withdrawal, a dropped scan or an edit closes the source.
    local envelope = currentEnvelope(scanPriceKey)
    if not rawequal(envelope, scanPriceEnvelope) then
        envelope = currentEnvelope(scanPriceKey, LOCAL_SCAN_STORE)
    end
    if not envelope then return nil end
    if not rawequal(envelope, scanPriceEnvelope) then return nil end
    if scanPriceAt ~= envelope.scannedAt then return nil end
    local at, endsAt, continuous = envelopeWindow(envelope)
    if not at then return nil end
    if shared.retail and next(scanPriceMap) == nil then
        endsAt = shared.retail.expiry(envelope, endsAt)
        if not endsAt then return nil end
    end
    return scanPriceMap, at, endsAt, true, continuous
end

-- This device's last banked sweep's lowest unit buyout for `itemId`, its stamp and the
-- source's end, or nil; the stamps return even for an absent item ("not listed"). After
-- them, the sweep's own level for the item where it set that min buyout aside, else nil, and
-- what the level pass answered of a good for the Market's Deals (scanGoods), nil where nothing.
function BBB:ScanPriceFor(itemId)
    local prices, at, endsAt, open, continuous = openScanPrices()
    if not prices then return nil end
    local value = prices[itemId]
    if type(value) ~= "number" then return nil, at, endsAt, open, continuous end
    if scanGoods == nil then readGoods() end
    local good, units = nil, nil
    if scanGoods then good, units = scanGoods[itemId], scanStanding[itemId] end
    return value, at, endsAt, open, continuous, scanLevelMap and scanLevelMap[itemId] or nil,
        good, units
end

--- Whether the goods of the player's open sweep have been read for their levels, which the
--- Market's Deals judge them by (ScanPriceFor's last two answers, on the quote `ownLevel` and
--- `ownUnits`): true, or false and whether that reading is under way. nil with no open sweep and
--- where a sweep is read for none (every client but WoW Forever). Last, when that sweep was made,
--- nil with none open.
function BBB:ScanLevelsRead()
    local prices, at, _, _, continuous = openScanPrices()
    if not prices or not continuous or type(BBB.ItemVersionKind) ~= "function" then
        return nil, false, at
    end
    if scanGoods == nil then readGoods() end
    if scanGoods then return true, false, at end
    return false, shared.records.levelPassPending() == true, at
end

-- What the open sweep counted of what Waylaid Crates take, as ListedUnits.lua wrote it, and the
-- sweep's stamp; nil for a reading kept without.
function BBB:ScanListedUnits()
    local prices, at = openScanPrices()
    if not prices then return nil end
    return scanPriceEnvelope.listedUnits, at
end

-- One version of a WoW Forever item ("of the Bear"): its lowest unit buyout, how many auctions it
-- had and the scan's time. Nil where the scan listed none or keeps no versions.
function BBB:ScanVersionPrice(itemId, variant)
    if type(shared.versionPrice) ~= "function" then return nil end
    local prices, at = openScanPrices()
    if not prices then return nil end
    local unit, auctions = shared.versionPrice(scanPriceEnvelope, itemId, variant)
    if unit == nil then return nil end
    return unit, auctions, at
end

-- Appends the item's priced versions to `into` after position `n`; answers the new length and the
-- scan's time.
function BBB:ScanVersionIds(itemId, into, n)
    if type(shared.versionIds) ~= "function" then return n end
    local prices, at = openScanPrices()
    if not prices then return n end
    return shared.versionIds(scanPriceEnvelope, itemId, into, n), at
end

function BBB:ScanVersionsHeld()
    return type(shared.versionsHeld) == "function" and openScanPrices() ~= nil
        and shared.versionsHeld(scanPriceEnvelope)
end

-- The last price an earlier scan saw for a version, or for the item itself (`variant` nil), that
-- the current one no longer lists, and when. For display or an offer, never as a current price.
function BBB:ScanLastSeen(itemId, variant)
    if type(shared.lastSeenPrice) ~= "function" then return nil end
    local prices = openScanPrices()
    if not prices or (variant == nil and prices[itemId] ~= nil) then return nil end
    return shared.lastSeenPrice(scanPriceEnvelope, itemId, variant)
end

-- In epoch seconds. Nil where no scan is open, and for WoW Forever's open-ended one.
function BBB:ScanPriceWindowExpiresAt()
    local _, _, endsAt = openScanPrices()
    return endsAt
end

-- Whether a scan prices now, and whether it is open-ended: WoW Forever's has no end time, so a
-- missing one does not mean closed.
function BBB:ScanPriceSourceOpen()
    local prices, _, _, open, continuous = openScanPrices()
    return prices ~= nil and open == true, continuous == true
end

-- Appends the priced item ids to `into` after position `n` and answers the new length.
function BBB:ScanPriceIds(into, n)
    if type(n) ~= "number" or n < 0 or n >= 2 ^ 31 or n ~= math.floor(n) then n = 0 end
    if type(into) ~= "table" then return n end
    local prices = openScanPrices()
    if not prices then return n end
    for itemId in pairs(prices) do
        n = n + 1
        into[n] = itemId
    end
    return n
end

-- A copy of the player's own scan for other players: prices, time, key and game version, or the key
-- alone where nothing may be shared. A scan another addon asked for is never passed on; the
-- player's own last exported scan stands in for it. `stampOnly` skips the copy.
function BBB:ScanSnapshotForPeers(stampOnly)
    local key = scanExportKey()
    -- Only the key used for uploads is ever offered; a local scan key stays here.
    if key ~= scanKeyMemo then return nil, nil, nil, nil end
    -- An install the desktop app has written shares only with market consent. A check that raises
    -- shares nothing.
    local okAlone, alone = pcall(BBB.IsStandalone, BBB)
    if not (okAlone and alone == true) then
        local okGranted, granted = pcall(BBB.MarketCollectionConsented, BBB)
        if not (okGranted and granted == true) then return nil, nil, key, nil end
    end
    -- The app's policy was refused, so what it said about sharing is unknown and nothing is shared.
    if type(BBB.AppInfoRefusal) == "function" and BBB:AppInfoRefusal() ~= nil then
        return nil, nil, key, nil
    end
    local prices, at = openScanPrices()
    if not prices or not key or key ~= scanPriceKey or type(scanPriceEnvelope) ~= "table" then
        return nil, nil, key, nil
    end
    local envelope = scanPriceEnvelope
    if envelope.origin ~= nil then
        envelope = currentEnvelope(key)
        if type(envelope) ~= "table" or envelope.origin ~= nil then return nil, nil, key, nil end
        at = envelopeWindow(envelope)
        if not at then return nil, nil, key, nil end
        prices = nil
    end
    local version = envelope.gameVersion
    if type(version) ~= "string" then return nil, nil, key, nil end
    if stampOnly then return nil, at, key, version end
    if not prices then
        local copy = pricesOf(envelope)
        if not copy or next(copy) == nil then return nil, nil, key, nil end
        return copy, at, key, version
    end
    local copy = {}
    for itemId, unitBuyout in pairs(prices) do copy[itemId] = unitBuyout end
    return copy, at, key, version
end

local FACTION_HOUSES = { "Alliance", "Horde" }
-- Where a scan may have been filed under its id while the region was shut or only supposed, or before the
-- game said Hardcore.
local ID_REGIONS = { KR = { "KR", "TW" }, TW = { "TW", "KR" }, ["HC-US"] = { "HC-US" },
    ["HC-EU"] = { "HC-EU" }, ["HC-KR"] = { "HC-KR", "HC-TW", "KR", "TW" },
    ["HC-TW"] = { "HC-TW", "HC-KR", "TW", "KR" } }

-- WoW Forever's Korea, Taiwan or Hardcore, once it is open.
local function switchedRegion()
    local region = BBB:GetUploadRegionKey()
    return ID_REGIONS[region or ""] ~= nil and BBB:GetGameVersion() == "forever"
        and BBB:ForeverRegionOpen(region)
end

--- Moves this computer's scans from an id-based realm key to the realm's own key, once the session
--- knows it, and rebuilds the prices. WoW Forever only, on a market that only the player's own scan
--- prices, in Korea and Taiwan and on Hardcore. Without `ctx` it only forgets the held key. Answers
--- how many moved.
function BBB:ScanStoreRepairRealmKey(ctx)
    if type(BBB.OwnScanRealm) ~= "function" then return 0 end
    if not keyHeldHere() and not switchedRegion() then return 0 end
    local okScan, realm, kind, moveKey = pcall(BBB.OwnScanRealm, BBB)
    -- The key may have changed, so the next read asks for the identity again.
    heldKey.key, heldKey.at = nil, nil
    if not okScan then return 0 end
    local count = 0
    local region = BBB:GetUploadRegionKey()
    if type(ctx) == "table" and ctx.legacy == true and kind == "upload" and realm == ctx.realm
        and type(moveKey) == "string" and type(region) == "string"
        and type(shared.rekeyLocal) == "function" then
        for _, from in ipairs(switchedRegion() and ID_REGIONS[region] or { region }) do
            for _, faction in ipairs(FACTION_HOUSES) do
                count = count + shared.rekeyLocal(from .. "/" .. moveKey .. "-" .. faction,
                    region .. "/" .. realm .. "-" .. faction, realm, region)
            end
        end
    end
    if count > 0 then
        local before = scanPriceEnvelope
        rebuildScanPrices(true)
        if scanPriceEnvelope ~= nil or before ~= nil then
            notifyScanSnapshotChanged(scanPriceMap and scanPriceKey or nil)
        end
    end
    return count
end

shared.noteScanPrice = noteScanPrice
shared.adoptScanPrices = adoptScanPrices
shared.notifyScanSnapshotChanged = notifyScanSnapshotChanged

-- Exact prices follow the same market, generation and expiry checks as the generic scan.
function shared.openRetail()
    local prices, at, ends = openScanPrices()
    if prices and ends and scanPriceEnvelope.gameVersion == "retail"
        and rawequal(scanPriceEnvelope, currentEnvelope(scanPriceKey, LOCAL_SCAN_STORE)) then
        return scanPriceEnvelope, at, ends
    end
end

-- A past sighting can outlive the scan window, but cannot move to another realm.
function shared.previousRetail()
    local held = currentEnvelope(scanExportKey(), LOCAL_SCAN_STORE)
    if held and held.gameVersion == "retail" and held.complete == true
        and type(held.retailPrices) == "table" and shared.madeAt(held) > 0
        and type(held.scannedAt) == "number" and held.scannedAt == math.floor(held.scannedAt) then
        return held
    end
end

-- The priced items, whose data ReplicateScan.lua has the game load.
function shared.openScanItems()
    local ids = {}
    for itemId in pairs(openScanPrices() or {}) do ids[#ids + 1] = itemId end
    return ids
end

-- For a realm that turned out to be Hardcore: its export under `key` was withdrawn.
function shared.closeScanPricesFor(key)
    if scanPriceKey == key then installScanPrices(nil) end
end

-- The level pass over `envelope`, stored at `key`, ended: the levels it wrote there, and
-- `goods` and `standing`, what it answered of every good (nil where it was asked for none), are
-- read where the snapshot still describes that envelope: the surfaces are told of the first, and
-- who judges goods by their levels of the second.
function shared.adoptScanLevels(key, envelope, goods, standing)
    if not scanPriceMap or scanPriceKey ~= key or not rawequal(scanPriceEnvelope, envelope) then
        return
    end
    scanLevelMap = levelsOf(envelope, scanPriceMap)
    if goods then
        scanGoods, scanStanding = goods, standing
        keepGoods(key, envelope.scannedAt, goods, standing)
    end
    if scanLevelMap then notifyScanSnapshotChanged(key) end
    if goods then
        for i = 1, #levelsListeners do pcall(levelsListeners[i]) end
    end
end

-- The versions are also stored later; surfaces are told only if the snapshot still belongs to that
-- scan.
function shared.scanVersionsStored(key, envelope)
    if scanPriceMap and scanPriceKey == key and rawequal(scanPriceEnvelope, envelope) then
        notifyScanSnapshotChanged(key)
    end
end

-- The key is asked again at each enable, since the identity may have changed.
function shared.rebuildScanPricesAtEnable()
    forgetScanKey()
    rebuildScanPrices(true)
end
