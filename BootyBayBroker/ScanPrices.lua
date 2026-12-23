-- ScanPrices.lua — the scan-fresh in-game price source: the snapshot of this device's own
-- last banked sweep, its read choke (openScanPrices) and the accessors built on it.
-- Loaded after ScanStore.lua, whose readers it takes at load, and before Scanner.lua.

local _, BBB = ...

local shared = BBB._scanShared
local LOCAL_SCAN_STORE, currentEnvelope, exportRows =
    shared.LOCAL_SCAN_STORE, shared.currentEnvelope, shared.exportRows
local localStoreOnly = shared.localStoreOnly
local itemClassReader, ownScanPriceable = shared.itemClassReader, shared.ownScanPriceable
local scanMaxRows, scanPriceWindowMax = shared.scanMaxRows, shared.scanPriceWindowMax
local exportStoredListeners = shared.exportStoredListeners
local LOW_LEVELS_MAX = shared.LOW_LEVELS_MAX

-- How long the player's own banked sweep may price this realm's in-game surfaces where a
-- delivered window exists: the server's earned window (180 minutes), so the two agree.
-- An explicit zero or less switches the source off on every edition, Forever included.
BBB.SCAN_PRICE_WINDOW_SECONDS = BBB.SCAN_PRICE_WINDOW_SECONDS or 3 * 60 * 60

-- ── The scan-fresh in-game price source ─────────────────────────────────────
--
-- What the player's own last banked sweep observed, pricing this realm as soon as the
-- sweep finishes; Bridge.lua arbitrates it against delivered chunks. File-local (BBB is
-- reachable by any addon), and a source guard forbids other files from naming these or
-- `priceMap`. The map always describes the envelope: adopted only where StoreExport
-- wrote, rebuilt at OnEnable, closed by a revocation; installScanPrices copies it.
local scanPriceMap = nil   -- itemId -> the lowest unit buyout the sweep banked (OUR copy)
local scanPriceKey = nil   -- the fail-closed identity key the envelope was written under
local scanPriceAt = nil    -- the envelope's OWN scannedAt, never the adoption's clock
-- The envelope table the map was built beside, compared with rawequal in the choke: the
-- second-granular stamp alone would pass a same-second replacement.
local scanPriceEnvelope = nil
-- itemId -> the sweep's own level where its min buyout is far under it (the envelope's
-- `lowLevelsPacked`, ScanStore.lua), or nil; installed and cleared with the map.
local scanLevelMap = nil

-- Cached only on success, like Bridge.currentBucket's pool check: an unresolved region
-- may resolve later.
local scanPricePoolEligible = false

-- The snapshot's identity key, memoized on success like Bridge's dataKey (it runs on
-- every priced slot); refused while identity settles, and cleared with the snapshot.
local scanKeyMemo = nil
-- On a WoW Forever market only the player's own scan prices, the key (ScanStore.lua
-- OwnScanKey) can change within the session whatever its kind, so there it is held for
-- KEY_HOLD_SECONDS of the frame clock instead; `built` is the held key the snapshot was last
-- built or adopted for, installed or not, `rebuilding` guards that build and `telling` its
-- one deferred notice.
local heldKey = { key = nil, at = nil, built = nil, rebuilding = false, telling = false }
local KEY_HOLD_SECONDS = 1

-- One item's lowest unit buyout into a caller-owned map: a whole number of copper above zero
-- and at most SCAN_PRICE_MAX_COPPER, Bridge's MAX_COPPER render ceiling, or a snapshot could
-- report an open source that renders nothing, under a whole item id from one under 2^31 (the
-- client's ids, as Bridge.lua's listableItemId reads them). A summary read back from disk may
-- hold anything, and a reader hands these figures out as they are. Scoped in a block.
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

-- Every `id:unit` pair in a packed summary's chunks (ScanStore.lua's grammar), anchored
-- like the row reader, so a corrupt pair costs only itself; `visit` answering true ends
-- the walk.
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

-- The levels a WoW Forever envelope keeps beside `prices`, the map installed from it, or
-- nil: a pair stands where its item is in that map under the level, the level is a figure
-- the map could hold, and ItemVersionKind reads the item as "item". At most LOW_LEVELS_MAX
-- pairs are read.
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

-- Price bookkeeping for the sweep in flight, maintained incrementally on whichever table
-- banks the row (as noteUniqueItem), never as a pass at the finish or at hover time.
local function noteScanPrice(holder, itemId, unitBuyout)
    local prices = holder.priceMap
    if not prices then
        prices = {}
        holder.priceMap = prices
    end
    recordScanPrice(prices, itemId, unitBuyout)
end

-- The key StoreExport writes under, or nil where it would refuse (GetUploadRegionKey, never
-- GetRegionKey's "US" fallback). Checked against the snapshot's key on every read, so an
-- identity change closes the source. Memoized on success only.
local function frameNow()
    local ok, now = pcall(rawget(_G, "GetTime"))
    now = ok and BBB.PlainValue(now) or nil
    if type(now) ~= "number" or now ~= now or now < 0 or now >= math.huge then return nil end
    return now
end

-- Whether the key is held rather than memoized: WoW Forever, on a market only the player's
-- own scan prices, where the realm ladder loads (Identity.lua's scan key).
local function keyHeldHere()
    if type(BBB.OwnScanRealm) ~= "function" then return false end
    local okVersion, version = pcall(BBB.GetGameVersion, BBB)
    if not okVersion or version ~= "forever" then return false end
    local okLocal, only = pcall(BBB.LocalSweepOnlyMarket, BBB)
    return okLocal and only == true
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

-- Forget the memo and the held key, so the next read asks the identity again.
local function forgetScanKey()
    scanKeyMemo = nil
    heldKey.key, heldKey.at = nil, nil
end

-- ── Snapshot listeners: the lanes that act when the scan-fresh snapshot moves ──
--
-- Each gets the snapshot's market key on install and (nil) on withdrawal, pcall'd, after
-- Bags.lua's OnScanSnapshotChanged; then the open section repaints, as Bridge.lua's
-- NotifyPriceSourcesChanged does. Never the envelope: it is the stored export, and the
-- registry is on the addon table, which any addon holds.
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

-- Forget the key and pool memos, which read the Forever ruleset (Core's
-- ResetRulesetIdentity); the snapshot closes if its key no longer matches.
function BBB:ResetScanIdentity()
    forgetScanKey()
    scanPricePoolEligible = false
    notifyScanSnapshotChanged(nil)
    for i = 1, #exportStoredListeners do pcall(exportStoredListeners[i], nil) end
end

-- Install a snapshot built from `map`; the map is copied, never stored (a resumed crawl
-- keeps writing the sweep's), unless `owned` says its producer is done with it (a
-- Retail-sized map is not copied in one frame). Refusing leaves no snapshot, and an empty
-- map is refused, since a snapshot that prices nothing must look like none.
local function installScanPrices(map, key, envelope, owned)
    scanPriceMap, scanPriceKey, scanPriceAt, scanPriceEnvelope = nil, nil, nil, nil
    scanLevelMap = nil
    if type(map) ~= "table" or next(map) == nil then return end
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

-- Take the sweep's map as the live source only where StoreExport wrote, reading the
-- stamp back off the envelope: the one the write hands back (a local write on an install
-- that uploads), else the one in the store the write chose (standalone or export).
-- `writtenKey`, where the caller has it, must be this client's own market: a neutral
-- goblin house's sweep (`<Realm>-Neutral`) prices no tooltip, bag line, menu or peer.
local function adoptScanPrices(holder, stored, writtenKey, writtenEnvelope)
    if not stored then return end
    local key = scanExportKey()
    -- A held key can trail the identity the write was keyed by: it is asked once more.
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
    if key ~= scanKeyMemo then heldKey.built = key end
    notifyScanSnapshotChanged(scanPriceMap and key or nil)
end

-- Set when the login rebuild refused because identity had not resolved yet, and
-- consumed by the FIRST read after that. See rebuildScanPrices.
local scanRebuildPending = false

-- The prices an envelope on disk holds, or nil where it prices nothing. A Retail summary
-- is held to the own scan's truth rule again here (ScanStore.lua ownScanPriceable), so a
-- summary on disk can price no item one figure cannot describe.
local function pricesOf(envelope)
    local okVersion, version = pcall(BBB.GetGameVersion, BBB)
    local judged = envelope.gameVersion == "retail" or (okVersion and version == "retail")
    local reader = judged and itemClassReader() or nil
    local function record(prices, id, unit)
        if judged and not ownScanPriceable(id, reader) then return end
        recordScanPrice(prices, id, unit)
    end
    -- Prefer the summary (about 1,300 pairs, not 40,000 rows), bounded like the rows; when
    -- it yields nothing usable the rows are read instead. Packed pairs are anchored like
    -- the row reader. An empty summary is an answer, not corruption: the sweep priced
    -- nothing, or its rows are a slice that must not become slice minimums.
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
    -- Through the one iterator, every shape alike; only cells 1 and 3 price a tooltip, and
    -- the row cap is re-applied.
    local prices = {}
    for itemId, _, unitBuyout in exportRows(envelope, scanMaxRows()) do
        record(prices, itemId, unitBuyout)
    end
    return prices
end

-- Rebuild the snapshot from disk once, at OnEnable, so a /reload keeps the source (the row
-- cap is re-applied). `armRetry` (the login call) keeps a lazy rebuild armed until
-- identity resolves (a Pandaren has no faction until they choose); it clears once
-- scanExportKey answers.
local function rebuildScanPrices(armRetry)
    scanPriceMap, scanPriceKey, scanPriceAt, scanPriceEnvelope = nil, nil, nil, nil
    scanLevelMap = nil
    local key = scanExportKey()
    if not key then
        if armRetry then scanRebuildPending = true end
        return
    end
    scanRebuildPending = false
    if key ~= scanKeyMemo then heldKey.built = key end
    -- The newer of the two stores prices this market (a connected install keeps its
    -- standalone readings); NormalizeStamp, so a corrupt stamp sorts oldest.
    local envelope = currentEnvelope(key)
    local held = currentEnvelope(key, LOCAL_SCAN_STORE)
    if held and (not envelope or BBB.NormalizeStamp(held, "scannedAt")
        > BBB.NormalizeStamp(envelope, "scannedAt")) then
        envelope = held
    end
    if not envelope then return end
    installScanPrices(pricesOf(envelope), key, envelope)
end

-- Whether no delivered window exists to agree with: a standalone install, a market only
-- the player's own sweep prices, or a Retail market the desktop app holds no fresh delivery
-- for (Bridge.lua FreshDeliveryHeld). Read on every call, never memoized, like the choke's
-- other per-read terms; the market is the open snapshot's own key, which the choke has
-- just matched to this client.
local function noDeliveredWindow()
    local okAlone, alone = pcall(BBB.IsStandalone, BBB)
    if okAlone and alone == true then return true end
    local region = scanPriceKey:match("^(.-)/")
    local okLocal, sweepsLocally = pcall(BBB.LocalSweepOnlyMarket, BBB, region)
    if okLocal and sweepsLocally == true then return true end
    local okRetail, retail = pcall(BBB.RetailOwnScanMarket, BBB, region)
    if not (okRetail and retail == true) then return false end
    -- A hold that cannot be read is no lapse.
    local okHeld, held = pcall(BBB.FreshDeliveryHeld, BBB)
    return okHeld and held == false
end

-- The window rules over `envelope`'s own stamp: the stamp, the instant the source stops
-- answering (nil where it never does) and whether it is open-ended, or nil where the
-- source is closed.
local function envelopeWindow(envelope)
    local at = envelope.scannedAt
    if type(at) ~= "number" or at <= 0 or at >= 2 ^ 53 or at ~= math.floor(at) then
        return nil
    end
    -- The generation, refused only when both sides state one and they differ (an account
    -- transition without a revocation); a missing one is the ordinary older shape.
    local stamped = envelope.collectionGeneration
    if stamped ~= nil then
        local current = BBB:CollectionGeneration()
        if current ~= nil and current ~= stamped then return nil end
    end
    local now = BBB:ServerNow()
    -- NaN gets its own clause: the window arms below are refusal-form, and every
    -- comparison against NaN is false, so a NaN clock would open the source forever.
    if type(now) ~= "number" or now ~= now or now <= 0 then return nil end
    if at > now then return nil end
    -- The window is read first, on every edition: its zero is the source's escape hatch,
    -- Forever included. Unreadable is the shipped default, never zero.
    local window = BBB.StoredBound(BBB.SCAN_PRICE_WINDOW_SECONDS, 3 * 60 * 60)
    if type(window) ~= "number" or window ~= window or window <= 0 then return nil end
    -- Forever's own completed snapshot stays a source until replaced or closed by consent,
    -- generation, identity or the clock. Both the client and the envelope must say
    -- Forever, so a copied Classic export cannot become open-ended.
    local continuous = false
    if envelope.gameVersion == "forever" and type(BBB.GetGameVersion) == "function" then
        local ok, version = pcall(BBB.GetGameVersion, BBB)
        continuous = ok and version == "forever"
    end
    if continuous then return at, nil, true end
    -- A ceiling too, which StoredBound cannot supply: a replaced AppData.lua could set a
    -- window of 1e12. Seven days matches the desktop's sanity bound on a delivered chunk.
    -- With no delivered window to agree with, the ceiling alone bounds the source.
    local ceiling = scanPriceWindowMax()
    if window > ceiling or noDeliveredWindow() then window = ceiling end
    if now - at >= window then return nil end
    return at, at + window, false
end

-- The read-eligibility and window choke for this source: every accessor, and Bridge's
-- through them, reaches the map only here. It mirrors Bridge.currentBucket (a device
-- reading under an addon-bounded window) and fails closed on: no snapshot; no canonical
-- price pool outside a LocalSweepOnlyMarket; a changed identity; a stamp out of contract
-- (`1/0` would never expire) or ahead of the clock; no usable clock; an envelope not the
-- same table or with a moved stamp; a readable, different collection generation; a
-- window of zero or less, or past the ceiling. Returns the map, the stamp and the instant
-- the source stops answering.
local function openScanPrices()
    -- The login rebuild's deferred attempt; it clears itself once identity answers.
    if scanRebuildPending then rebuildScanPrices() end
    -- A held key that has moved: the source is rebuilt once for the key it reads under now.
    if (heldKey.built ~= nil or heldKey.at ~= nil) and not heldKey.rebuilding then
        local key = scanExportKey()
        if key ~= nil and key ~= scanKeyMemo and key ~= heldKey.built then
            local before = scanPriceEnvelope
            heldKey.rebuilding = true
            pcall(rebuildScanPrices)
            heldKey.rebuilding = false
            -- The listeners hear the new snapshot once, after this read has returned.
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
    -- Re-ask for the envelope on every read: it must be the same table, with the same
    -- stamp, which is how a revocation, an eviction or a hand-edit closes this source
    -- (identity catches a same-second replacement, the stamp a mutation). The standalone
    -- store is asked only when the export is not that table.
    local envelope = currentEnvelope(scanPriceKey)
    if not rawequal(envelope, scanPriceEnvelope) then
        envelope = currentEnvelope(scanPriceKey, LOCAL_SCAN_STORE)
    end
    if not envelope then return nil end
    if not rawequal(envelope, scanPriceEnvelope) then return nil end
    if scanPriceAt ~= envelope.scannedAt then return nil end
    local at, endsAt, continuous = envelopeWindow(envelope)
    if not at then return nil end
    return scanPriceMap, at, endsAt, true, continuous
end

-- This device's last banked sweep's lowest unit buyout for `itemId`, its stamp and the
-- source's end, or nil; the stamps return even for an absent item ("not listed"). After
-- them, the sweep's own level for the item where it set that min buyout aside, else nil.
function BBB:ScanPriceFor(itemId)
    local prices, at, endsAt, open, continuous = openScanPrices()
    if not prices then return nil end
    local value = prices[itemId]
    if type(value) ~= "number" then return nil, at, endsAt, open, continuous end
    return value, at, endsAt, open, continuous, scanLevelMap and scanLevelMap[itemId] or nil
end

-- What the open sweep read of one version of a WoW Forever item ("of the Bear"): its lowest
-- unit buyout, how many auctions stood behind it, and the sweep's stamp; nil where it listed
-- none, or keeps no versions (ScanVersions.lua: a sweep nothing uploads, on an install no
-- desktop app delivers to).
function BBB:ScanVersionPrice(itemId, variant)
    if type(shared.versionPrice) ~= "function" then return nil end
    local prices, at = openScanPrices()
    if not prices then return nil end
    local unit, auctions = shared.versionPrice(scanPriceEnvelope, itemId, variant)
    if unit == nil then return nil end
    return unit, auctions, at
end

-- Append the versions of `itemId` the open sweep priced to `into` after position `n`, and
-- answer the new length, as ScanPriceIds does for its items, and the sweep's stamp. Ids only.
function BBB:ScanVersionIds(itemId, into, n)
    if type(shared.versionIds) ~= "function" then return n end
    local prices, at = openScanPrices()
    if not prices then return n end
    return shared.versionIds(scanPriceEnvelope, itemId, into, n), at
end

--- Whether that scan holds any version's price, behind the same choke.
function BBB:ScanVersionsHeld()
    return type(shared.versionsHeld) == "function" and openScanPrices() ~= nil
        and shared.versionsHeld(scanPriceEnvelope)
end

-- The last price a sweep of the player's saw of a version of `itemId`, the open one included,
-- or an earlier one of the item itself (`variant` nil), that the open one lists no more, and
-- when it saw it. Display and an offer alone (Bridge.lua PriceVariantLastSeen, which asks where
-- no price of its own stands).
function BBB:ScanLastSeen(itemId, variant)
    if type(shared.lastSeenPrice) ~= "function" then return nil end
    local prices = openScanPrices()
    if not prices or (variant == nil and prices[itemId] ~= nil) then return nil end
    return shared.lastSeenPrice(scanPriceEnvelope, itemId, variant)
end

-- When this source stops answering (epoch seconds), or nil when none is open; through
-- the same choke as the figures.
function BBB:ScanPriceWindowExpiresAt()
    local _, _, endsAt = openScanPrices()
    return endsAt
end

-- Presence is separate from a deadline: Forever's source is deliberately open
-- ended, while every established edition still exposes its finite window above.
function BBB:ScanPriceSourceOpen()
    local prices, _, _, open, continuous = openScanPrices()
    return prices ~= nil and open == true, continuous == true
end

-- Append the ids this device's open sweep priced to `into` after position `n`, through
-- openScanPrices, and answer the new length (`n` itself when no snapshot is open; a
-- position that is not a whole number from zero reads as zero). Ids only: every figure
-- stays behind ScanPriceFor. Bridge's PricedItemIds is its reader.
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

-- The peer lane's one read (PeerPrices.lua): a copy of the open snapshot's map, stamp, key
-- and game version, or the key alone with none open. Another addon's answer (an envelope
-- with an `origin`) is never this client's to hand on: while it is the open snapshot, the
-- upload export of the player's own last sweep is offered in its place, under the same
-- window rules. `stampOnly` skips the copy. An install the desktop app writes offers nothing
-- at all, its older export and its stamp included, unless its market lane is granted
-- (MarketCollectionConsented); a standalone install offers its own reading.
function BBB:ScanSnapshotForPeers(stampOnly)
    local key = scanExportKey()
    -- Only the upload realm's key is ever offered: a scan key it is not never leaves here.
    if key ~= scanKeyMemo then return nil, nil, nil, nil end
    -- An install the desktop app writes shares only under market consent; a raise of
    -- either predicate shares nothing.
    local okAlone, alone = pcall(BBB.IsStandalone, BBB)
    if not (okAlone and alone == true) then
        local okGranted, granted = pcall(BBB.MarketCollectionConsented, BBB)
        if not (okGranted and granted == true) then return nil, nil, key, nil end
    end
    -- A refused policy keeps the kept prices for this install alone, a standalone one too:
    -- what the payload said cannot be known.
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

-- Both of a WoW Forever realm's faction houses, which the move below takes together.
local FACTION_HOUSES = { "Alliance", "Horde" }

--- The own scan's local store on its realm's own key, on a WoW Forever market only the
--- player's own scan prices and nowhere else (IdentityRepair.lua's pass, `ctx` its context,
--- and `/bbb realm forget` with none). Where the session's upload realm is the realm the
--- repair established and `BBB:OwnScanRealm` answers an id key to move, what the local store
--- holds under that key in this region moves to the realm's key (ScanStore.lua rekeyLocal),
--- and the scan-fresh source is rebuilt from what stands. Every key is the live session's
--- own: `ctx` only says the identity is established and which realm it named. Answers how
--- many entries moved.
function BBB:ScanStoreRepairRealmKey(ctx)
    if not keyHeldHere() then return 0 end
    local okScan, realm, kind, moveKey = pcall(BBB.OwnScanRealm, BBB)
    -- The key may have moved: the next read asks the identity again and rebuilds for it.
    heldKey.key, heldKey.at = nil, nil
    if not okScan then return 0 end
    local count = 0
    local region = BBB:GetUploadRegionKey()
    if type(ctx) == "table" and ctx.legacy == true and kind == "upload" and realm == ctx.realm
        and type(moveKey) == "string" and type(region) == "string"
        and type(shared.rekeyLocal) == "function" then
        for _, faction in ipairs(FACTION_HOUSES) do
            count = count + shared.rekeyLocal(region .. "/" .. moveKey .. "-" .. faction,
                region .. "/" .. realm .. "-" .. faction, realm)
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

-- This file's half of the shared seam.
shared.noteScanPrice = noteScanPrice
shared.adoptScanPrices = adoptScanPrices
shared.notifyScanSnapshotChanged = notifyScanSnapshotChanged

-- The items the open snapshot prices, ids alone, for the scan lane to have the game load them
-- (ReplicateScan.lua).
function shared.openScanItems()
    local ids = {}
    for itemId in pairs(openScanPrices() or {}) do ids[#ids + 1] = itemId end
    return ids
end

-- Close the snapshot priced under `key` (the Hardcore retraction withdrew that export).
function shared.closeScanPricesFor(key)
    if scanPriceKey == key then installScanPrices(nil) end
end

-- The level pass wrote `lowLevelsPacked` into `envelope`, stored at `key`: read it where
-- the snapshot still describes that envelope, and tell the surfaces.
function shared.adoptScanLevels(key, envelope)
    if not scanPriceMap or scanPriceKey ~= key or not rawequal(scanPriceEnvelope, envelope) then
        return
    end
    scanLevelMap = levelsOf(envelope, scanPriceMap)
    if scanLevelMap then notifyScanSnapshotChanged(key) end
end

-- The versions' pass wrote into `envelope`, stored at `key`: tell the surfaces where the
-- snapshot describes it.
function shared.scanVersionsStored(key, envelope)
    if scanPriceMap and scanPriceKey == key and rawequal(scanPriceEnvelope, envelope) then
        notifyScanSnapshotChanged(key)
    end
end

-- The login rebuild InitScanner runs: the key memo is valid for one enable, so it is
-- re-minted first.
function shared.rebuildScanPricesAtEnable()
    forgetScanKey()
    rebuildScanPrices(true)
end
