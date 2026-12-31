-- Reads what the desktop app writes into AppData.lua and its live-slot copies (prices, policy, task
-- list, farm documents) and decides which prices the addon shows. The task list itself is
-- WorkflowPlan.lua's.

local _, BBB = ...
local retailBook = BBB._retailVariants
BBB._retailVariants = nil

-- Prices by data key ("US/Atiesh-Alliance"), then item id. File-local because any addon can read
-- `BBB` through AceAddon, and a read that skips `currentBucket` would answer expired prices.
local priceIndex = {}

-- Price chunks still undecoded, under the key the desktop app wrote. The client may not name its
-- realm, region or faction before PLAYER_LOGIN, so decoding waits until then and only the current
-- realm's chunk ever runs.
local pendingPrices = {}
local pendingAppInfo = nil
-- True while `ResolveAppInfoPolicy` applies that queue. An apply that raises leaves it set.
local appInfoDraining = false

-- The login file's line for a key when it carries market values by day. Live slots never carry that
-- table, so when a slot's line replaces the login line before any decode, `resolvePending` decodes
-- this one first.
local loginPrices = {}

local function validSafeInteger(n)
    return type(n) == "number" and n > 0 and n < 2 ^ 53 and n == math.floor(n)
end

-- The furthest ahead a real expiry can sit: a week, plus an hour of clock skew. A literal, because
-- the value behind `BBB.PriceWindowMaxSeconds` may be lowered and a task plan's expiry must not
-- follow it.
local MAX_STAMP_LEAD_SECONDS = 7 * 24 * 60 * 60 + 60 * 60

-- A century. One policy written while the PC clock was ahead keeps every later sequence ahead, so a
-- tight limit would refuse that install's policies for good.
local MAX_SEQUENCE_LEAD_SECONDS = 100 * 365 * 24 * 60 * 60

-- How far ahead a stamp of a past event may sit: the website's clock may run ahead of the realm's.
local MAX_DELIVERY_LEAD_SECONDS = 300

-- The current realm's data key, kept for the session because every hover asks. It is stored only
-- once realm, region, build and (on Classic) faction are all known; until then each lookup computes
-- it.
local sessionDataKey
-- A price file can name a Korean or Taiwanese market even where no realm may key an upload.
local snapshotKey
local pricePoolEligible = false

-- Whether `SettlePrices` has run since the realm's identity was last resolved.
local pricesSettled = false

local function primeDataKey(self)
    if not self:GetUploadRealmName() then return nil end
    -- Not `GetRegionKey`: its "US" display fallback would pin a region this client is not in.
    if not self:GetUploadRegionKey() then return nil end
    -- The build decides the key's shape (faction suffix, `SoD-` or `HC-` prefix). `GetGameVersion`
    -- asks the client again, so `BBB.INTERFACE` is current after it.
    self:GetGameVersion()
    if BBB.INTERFACE == nil then return nil end
    -- Retail keys carry no faction, so a neutral Pandaren is fine there.
    if self.IS_CLASSIC then
        local faction = self:GetFactionKey()
        if faction ~= "Alliance" and faction ~= "Horde" then return nil end
    end
    sessionDataKey = self:GetDataKey()
    return sessionDataKey
end

local function dataKey(self)
    -- Without a known region the display fallback would read `US/<Realm>`, another region's prices
    -- for a realm of the same name.
    if sessionDataKey then return sessionDataKey end
    local primed = primeDataKey(self)
    if primed then return primed end
    if not self:GetUploadRegionKey() then return nil end
    local key = self:GetDataKey()
    -- A realm the client has not named yet gives a placeholder key the desktop app never writes.
    if BBB.FIRST_OPEN == true and type(key) == "string" then
        local realm = key:match("/(.+)$")
        if realm == "UnknownRealm" or (realm and realm:find("^UnknownRealm%-")) then return nil end
    end
    return key
end

-- What each realm registry row held before this session first wrote it, or false where there was
-- none.
local sessionRealmPrior = {}

-- WoW Forever can report Hardcore late, and Korea and Taiwan can be told apart late. Rows this
-- session filed under a normal key, or under the other region, then get back what they held before,
-- or go.
function BBB:RetractRulesetRealms()
    if type(self.RulesetAgrees) ~= "function" then return end
    local g = self.db and self.db.global
    local realms = type(g) == "table" and g.realms or nil
    local hardcore = self:ForeverRulesetHardcore()
    for key, prior in pairs(sessionRealmPrior) do
        if not self:RulesetAgrees(key) and (hardcore or not key:find("^HC%-")) then
            if type(realms) == "table" then realms[key] = prior or nil end
            sessionRealmPrior[key] = nil
        end
    end
end

-- The keys and the pool may rest on a ruleset or build reading that has since changed.
function BBB:ResetPriceIdentity()
    sessionDataKey = nil
    snapshotKey = nil
    pricePoolEligible = false
    pricesSettled = false
end

-- Check before writing any saved key: `key` may be stale, and so may the session's memo. Returns
-- whether the write may proceed; a refusal has reset the session's identity.
function BBB:ConfirmRulesetKey(key)
    if type(self.RulesetAgrees) ~= "function" then return true end
    if self:RulesetAgrees(key) and self:RulesetAgrees(sessionDataKey) then return true end
    if type(self.ResetRulesetIdentity) == "function" then self:ResetRulesetIdentity() end
    return false
end

BBB._loadDataFaults = BBB._loadDataFaults or {}

-- AppData.lua chooses the fault names, so without a cap a bad file could print a thousand lines.
local MAX_FAULT_KEYS = 8

local FOLDED_FAULT_KEY = "…"

-- A table, because AppData.lua can supply any string as a name.
local FOLDED_FAULT_SENTINEL = {}

-- Drop the `near '…'` tail, which quotes delivered prices. `SafeEcho` handles the rest: a message
-- can also quote a `|c…|H…|h` link the file chose.
local FAULT_TEXT_MAX = 160

local function scrubFault(err)
    return BBB.SafeEcho((tostring(err):gsub("%s+near%s+'.*$", "")), FAULT_TEXT_MAX)
end

local function reportFault(self, faultKey, err)
    if not self.Print then return end
    -- The name comes from AppData.lua, and `|` in it would draw a clickable link.
    faultKey = BBB.SafeEcho(faultKey)
    if type(BBB.NoteFault) == "function" then
        BBB.NoteFault("data", scrubFault(err), "AppData " .. faultKey)
    end
    local faults = self._loadDataFaults
    if faults[faultKey] then return end
    local named = 0
    for _ in pairs(faults) do named = named + 1 end
    if named >= MAX_FAULT_KEYS then
        if faults[FOLDED_FAULT_SENTINEL] then return end
        faults[FOLDED_FAULT_SENTINEL] = true
        faultKey = FOLDED_FAULT_KEY
    else
        faults[faultKey] = true
    end
    self:Print(BBB.FormatLabel("CMD_FAULT_APPDATA",
        "The desktop app's data could not be read (%s: %s)", faultKey, scrubFault(err))
        .. BBB.LocaleLabel("CMD_FAULT_REPORT",
            " — please report it at bootybaybroker.com."))
end

-- Run a data chunk with an empty environment, so it can neither read nor write globals. This does
-- not bound time or memory: a loop in it cannot be interrupted. The compile is under `pcall` too,
-- because Lua 5.1 sends a compiler limit to the global error handler before `loadstring` returns.
local function chunkAnswer(ok, ...)
    if ok then return (...), nil, select("#", ...) end
    return nil, (...)
end

local function loadDataChunk(chunk, name)
    -- Without `setfenv` the chunk would run with the real `_G`.
    if not setfenv then return nil, "this client cannot sandbox the chunk" end
    -- Refuse bytecode (first byte ESC): `loadstring` has no text-only mode, and nothing checks
    -- malformed bytecode.
    if type(chunk) == "string" and chunk:byte(1) == 27 then
        return nil, "this chunk is precompiled, not source"
    end
    local compiled, fn, err = pcall(loadstring, chunk, name or "BBB-AppData")
    if not compiled then return nil, fn or "chunk did not compile" end
    if not fn then return nil, err or "chunk did not compile" end
    setfenv(fn, {})
    local value, fault, count = chunkAnswer(pcall(fn))
    return value, fault, count
end

-- The columns a quote reads. Where a name comes twice the last one wins, as in the bucket's
-- `fieldCol`, so that two surfaces cannot read different cells.
local QUOTE_COLUMNS = { minBuyout = true, marketValue = true, numAuctions = true, confidence = true,
    valueFlags = true, lastSeenBuyout = true, usualBuyout = true }
local TREND_COLUMNS = { soldPerDay = true, soldPerDayLow = true, soldPerDayHigh = true,
    soldPerDayTier = true, trend1d = true, trend3d = true, trend7d = true }

local function quoteColumns(fields)
    local columns = {}
    for index, name in ipairs(fields) do
        if QUOTE_COLUMNS[name] then
            columns[name] = index
        elseif TREND_COLUMNS[name] then
            columns.trend = columns.trend or {}
            columns.trend[name] = index
        end
    end
    return columns
end

-- Quote columns by a bucket's `fields`, which must never change once the bucket is built.
local columnsOf = setmetatable({}, { __mode = "k" })

-- One realm's decoded payload as a bucket. `resident` is the bucket it replaces; `text` is true for
-- a delivered line and false for a paste.
local function priceBucket(payload, resident, text)
    -- `or {}` would let any other wrong type through to `ipairs`, which raises.
    local fields = type(payload.fields) == "table" and payload.fields or {}
    local rows = type(payload.data) == "table" and payload.data or {}
    local fieldCol = {}
    -- A NaN name would raise "table index is NaN" and cost the realm its whole bucket.
    for i, name in ipairs(fields) do
        if type(name) == "string" then fieldCol[name] = i end
    end
    local itemIdCol = fieldCol.itemId or 1
    local dated = retailBook and payload.gameVersion == "retail" and payload.deliveryMode == nil
        and fieldCol.valueFlags and type(payload.itemObservedAt) == "table"
    local index = {}
    for _, row in ipairs(rows) do
        local itemId = type(row) == "table" and row[itemIdCol] or nil
        -- A 0/0 id in the file would raise "table index is NaN".
        if itemId and itemId == itemId and (not dated or retailBook.accept(payload, row, itemId, fieldCol)) then
            index[itemId] = row
        end
    end
    columnsOf[fields] = quoteColumns(fields)
    local variants, variantMemo, lastSeen, lastSeenMemo = nil, nil, nil, nil
    local byDay, byDayEnd, carried = nil, nil, false
    local forever = payload.deliveryMode == "continuous" and payload.gameVersion == "forever"
    local modern = retailBook and payload.gameVersion == "retail" and payload.deliveryMode == nil
        and validSafeInteger(payload.observedAt)
    if forever or (modern and type(payload.itemObservedAt) == "table") then
        if type(payload.marketByDay) == "table" then
            byDay, byDayEnd = payload.marketByDay, payload.marketByDayEnd
        elseif payload.marketByDay == nil and resident and resident.gameVersion == payload.gameVersion then
            -- Live slots never carry this table, so keep the one already held.
            byDay, byDayEnd = resident.marketByDay, resident.marketByDayEnd
        end
    end
    if forever then
        if type(payload.variants) == "table" then
            variants, variantMemo = payload.variants, {}
            if type(payload.variantsLastSeen) == "table" then
                lastSeen, lastSeenMemo = payload.variantsLastSeen, {}
            end
        elseif payload.variants == nil and resident then
            -- A paste carries no variants, so keep the ones already held; each figure has its own
            -- date.
            variants, variantMemo = resident.variants, resident.variantMemo
            lastSeen, lastSeenMemo = resident.variantsLastSeen, resident.lastSeenMemo
            carried = variants ~= nil or lastSeen ~= nil
        end
    end
    return {
        downloadTime = payload.downloadTime,
        -- Whether every table here but the by-day lines came from one delivered line.
        wholeLine = text == true and not carried,
        -- When the market was observed; `downloadTime` is when the desktop app fetched it. It dates
        -- the freshest row, and others may be much older. Not validated here.
        observedAt = payload.observedAt,
        -- Kept raw and checked against the live client at every read.
        gameVersion = payload.gameVersion,
        deliveryMode = payload.deliveryMode,
        -- Observation time by numeric item id. Untrusted until read.
        itemObservedAt = type(payload.itemObservedAt) == "table" and payload.itemObservedAt or nil,
        retailAbsentAt = modern and payload.retailAbsentAt,
        -- One packed string per exact gear or pet key.
        retailVariants = modern and type(payload.retailVariants) == "table" and payload.retailVariants or nil,
        retailVariantsAt = modern and payload.retailVariantsAt or nil,
        variants = variants,
        variantMemo = variantMemo,
        -- Last-seen variants may raise a tooltip or vendor warning, never clear one.
        variantsLastSeen = lastSeen,
        lastSeenMemo = lastSeenMemo,
        -- One packed string per item, and the UTC day number of the newest cell in every string.
        marketByDay = byDay,
        marketByDayEnd = byDayEnd,
        -- Checked at every read, not here: a bucket decoded once is read for hours.
        expiresAt = payload.expiresAt,
        fields = fields,
        fieldCol = fieldCol,
        rows = index,
    }
end

local function applyPrices(key, payload, text)
    priceIndex[key] = priceBucket(payload, priceIndex[key], text)
end

local function decodeChunk(self, key, chunk)
    local payload, fault = chunk, nil
    if type(chunk) == "string" then payload, fault = loadDataChunk(chunk) end
    if fault then
        reportFault(self, "PRICES", fault)
        return nil
    end
    if type(payload) ~= "table" then return nil end
    -- An older chunk never replaces a newer one, unless the newer one's stamp is in the future:
    -- that would lock out every later delivery.
    local resident = priceIndex[key]
    if resident and validSafeInteger(resident.downloadTime)
        and validSafeInteger(payload.downloadTime)
        and payload.downloadTime < resident.downloadTime then
        local now = self:ServerNow()
        if type(now) == "number" and now == now
            and resident.downloadTime <= now + MAX_DELIVERY_LEAD_SECONDS then
            return resident
        end
    end
    -- This runs from a hover.
    local ok, err = pcall(applyPrices, key, payload, type(chunk) == "string")
    if not ok then
        reportFault(self, "PRICES", err)
        return nil
    end
    return priceIndex[key]
end

-- Decode the pending chunk for `key`, if any. It is released even when unreadable, so a hover does
-- not retry it.
local function resolvePending(self, key)
    if type(key) ~= "string" then return nil end
    local chunk = pendingPrices[key]
    if chunk == nil then return nil end
    pendingPrices[key] = nil
    local login = loginPrices[key]
    loginPrices[key] = nil
    if login ~= nil and login ~= chunk and priceIndex[key] == nil
        and self.IN_GAME_PRICE_DELIVERY_ENABLED then
        decodeChunk(self, key, login)
    end
    return decodeChunk(self, key, chunk)
end

local function readDbGlobal(db)
    return db.global
end

local function appInfoStore(self)
    local db = self.db
    if not db then return nil end
    local ok, g = pcall(readDbGlobal, db)
    if ok and type(g) == "table" then return g end
    return nil
end

-- A helper withholding the entire Retail extension can add it once the install is readable.
local function hasRetailPolicyFields(payload)
    return BBB.IS_RETAIL and (payload.maxRetailSightingsSchema ~= nil or payload.maxRetailScanSchema ~= nil
        or payload.retailSightingsSyncEnabled ~= nil or payload.retailSightingsCaptureFloor ~= nil
        or payload.retailScanCaptureFloor ~= nil)
end

-- What the policy says, saved beside its sequence. At an equal sequence any difference refuses the
-- whole payload, so the `*UploadedThrough` stamps and `foreverRegions`, which may change, stay out.
-- Do not raise `tupleVersion` for a new lane: an older addon build would refuse the saved policy
-- (the sightings and world-facts keys have no version either). A new key raises `rule`, which tells
-- what the recording build could read, and needs a case in `sameAsOlderRecording`.
local function appInfoSemanticTuple(payload)
    local tuple = {
        marketCollectionEnabled = payload.marketCollectionEnabled,
        characterCollectionEnabled = payload.characterCollectionEnabled,
        localGoldCaptureEnabled = payload.localGoldCaptureEnabled,
        collectionGeneration = validSafeInteger(payload.collectionGeneration)
            and payload.collectionGeneration or nil,
        sightingsSyncEnabled = payload.sightingsSyncEnabled,
        worldFactsSyncEnabled = payload.worldFactsSyncEnabled,
        tupleVersion = "v1",
        rule = 6,
    }
    if hasRetailPolicyFields(payload) then
        tuple.rule = 7
        tuple.retailSightingsSyncEnabled = payload.retailSightingsSyncEnabled
        tuple.retailSightingsCaptureFloor = payload.retailSightingsCaptureFloor
        tuple.retailScanCaptureFloor = payload.retailScanCaptureFloor
    end
    if payload.taskSyncEnabled ~= nil then
        tuple.tupleVersion = "v2"
        tuple.taskSyncEnabled = payload.taskSyncEnabled
    end
    if payload.ledgerSyncEnabled ~= nil or payload.professionsSyncEnabled ~= nil then
        tuple.tupleVersion = "v3"
        tuple.taskSyncEnabled = payload.taskSyncEnabled
        tuple.ledgerSyncEnabled = payload.ledgerSyncEnabled
        tuple.professionsSyncEnabled = payload.professionsSyncEnabled
    end
    if payload.itemHistorySyncEnabled ~= nil then
        tuple.tupleVersion = "v4"
        tuple.taskSyncEnabled = payload.taskSyncEnabled
        tuple.ledgerSyncEnabled = payload.ledgerSyncEnabled
        tuple.professionsSyncEnabled = payload.professionsSyncEnabled
        tuple.itemHistorySyncEnabled = payload.itemHistorySyncEnabled
    end
    return tuple
end

-- True for the packaged placeholder AppData.lua.
local function carriesNoPolicy(payload)
    if payload.collectionGeneration ~= nil then return false end
    for key, value in pairs(appInfoSemanticTuple(payload)) do
        if key ~= "tupleVersion" and key ~= "rule" and value ~= nil then return false end
    end
    return true
end

-- A tuple saved without a version is "v1".
local function sameAppInfoTuple(a, b)
    return type(a) == "table" and type(b) == "table"
        and (a.tupleVersion or "v1") == (b.tupleVersion or "v1")
        and a.marketCollectionEnabled == b.marketCollectionEnabled
        and a.characterCollectionEnabled == b.characterCollectionEnabled
        and a.localGoldCaptureEnabled == b.localGoldCaptureEnabled
        and a.collectionGeneration == b.collectionGeneration
        and a.taskSyncEnabled == b.taskSyncEnabled
        and a.ledgerSyncEnabled == b.ledgerSyncEnabled
        and a.professionsSyncEnabled == b.professionsSyncEnabled
        and a.itemHistorySyncEnabled == b.itemHistorySyncEnabled
        and a.sightingsSyncEnabled == b.sightingsSyncEnabled
        and a.worldFactsSyncEnabled == b.worldFactsSyncEnabled
        and a.retailSightingsSyncEnabled == b.retailSightingsSyncEnabled
        and a.retailSightingsCaptureFloor == b.retailSightingsCaptureFloor
        and a.retailScanCaptureFloor == b.retailScanCaptureFloor
end

-- Project onto the keys an earlier rule understood. An unnumbered recording also needs its
-- tuple version to tell us which earlier fields the addon read.
local function sameAsOlderRecording(payload, stored)
    if type(stored) ~= "table"
        or (stored.rule ~= nil and stored.rule ~= 4 and stored.rule ~= 5 and stored.rule ~= 6) then
        return false
    end
    local older = {}
    for key, value in pairs(payload) do older[key] = value end
    older.retailSightingsSyncEnabled = nil
    older.retailSightingsCaptureFloor = nil
    older.retailScanCaptureFloor = nil
    if stored.rule ~= 6 then older.worldFactsSyncEnabled = nil end
    if stored.rule ~= 6 and stored.rule ~= 5 then older.sightingsSyncEnabled = nil end
    if stored.rule == nil then
        older.itemHistorySyncEnabled = nil
        local version = stored.tupleVersion or "v1"
        if version == "v1" or version == "v2" then
            older.ledgerSyncEnabled, older.professionsSyncEnabled = nil, nil
        end
        if version == "v1" then older.taskSyncEnabled = nil end
    end
    return sameAppInfoTuple(appInfoSemanticTuple(older), stored)
end

local function queueAppInfo(payload)
    if pendingAppInfo == nil then pendingAppInfo = {} end
    pendingAppInfo[#pendingAppInfo + 1] = payload
end

-- ── Upload acknowledgements (the `*UploadedThrough` stamps) ──
--   Queue rows at or below the ordinal, for that device ref and generation, have been accepted and
--   may be deleted. A stamp never counts as consent. One bad field drops the whole stamp, because a
--   queue can be sent again but not undeleted.
local MAX_UPLOAD_STAMP_DEVICE_REF_BYTES = 32

-- `receiptsUploadedThrough`, and `receiptsUploadedThroughPriorRefs`: stamps for the device refs of
-- earlier sign-ins, whose rows the current stamp does not cover. At most eight of those, as in
-- savedvars/appdata/render.rs, and one bad entry drops the list.
local receiptsWatermark, receiptsPriorWatermarks = nil, nil

local function uploadedThroughStamp(raw)
    if type(raw) ~= "table" then return nil end
    local deviceRef = raw.deviceRef
    if type(deviceRef) ~= "string" or #deviceRef == 0
        or #deviceRef > MAX_UPLOAD_STAMP_DEVICE_REF_BYTES
        or not deviceRef:find("^[0-9a-f]+$") then
        return nil
    end
    if not validSafeInteger(raw.captureOrdinal) then return nil end
    if not validSafeInteger(raw.generation) then return nil end
    return {
        deviceRef = deviceRef,
        captureOrdinal = raw.captureOrdinal,
        generation = raw.generation,
    }
end

-- Acknowledged ordinals per character store, since every store counts from 1. A bad entry reads as
-- not acknowledged; a bad generation or more than 256 entries (the cap in upload_ledger.rs) drops
-- the map. A store ref is 16 lowercase hex characters, as Ledger.lua writes it.
local ledgerStoreWatermarks = nil
local sightingStoreWatermarks = nil
local retailSightingStoreWatermarks = nil
local worldFactStoreWatermarks = nil

local function storeStampMap(raw)
    if type(raw) ~= "table" or not validSafeInteger(raw.generation)
        or type(raw.stores) ~= "table" then
        return nil
    end
    local stores, count = {}, 0
    for storeRef, ordinal in pairs(raw.stores) do
        count = count + 1
        if count > 256 then return nil end
        if type(storeRef) == "string" and #storeRef == 16
            and storeRef:find("^[0-9a-f]+$") and validSafeInteger(ordinal) then
            stores[storeRef] = ordinal
        end
    end
    return { generation = raw.generation, stores = stores }
end

local function applyAppInfoWatermarks(payload)
    receiptsWatermark = uploadedThroughStamp(payload.receiptsUploadedThrough)
    receiptsPriorWatermarks = nil
    -- Stamps for the refs before this device's current one, whose stamp does not cover their rows.
    -- Only the positions 1 to n, with no hole and n at most 8 (the cap in render.rs); one bad entry
    -- drops the list.
    local raw = payload.receiptsUploadedThroughPriorRefs
    if type(raw) == "table" then
        local prior, count = {}, 0
        for key in pairs(raw) do
            count = count + 1
            if type(key) ~= "number" or key < 1 or key > 8 or key % 1 ~= 0 then
                prior = nil
            end
        end
        for index = 1, prior and count or 0 do
            prior[index] = uploadedThroughStamp(raw[index])
            if prior[index] == nil then
                prior = nil
                break
            end
        end
        receiptsPriorWatermarks = prior
    end
    ledgerStoreWatermarks = storeStampMap(payload.ledgerStoresUploadedThrough)
    sightingStoreWatermarks = storeStampMap(payload.sightingStoresUploadedThrough)
    retailSightingStoreWatermarks = BBB.IS_RETAIL and storeStampMap(payload.retailSightingsUploadedThrough) or nil
    worldFactStoreWatermarks = storeStampMap(payload.worldFactStoresUploadedThrough)
end

-- What the website has taken of the task receipts queued under the current device ref. A fresh table
-- per call, so a caller cannot change the stored stamp.
function BBB:UploadedThrough()
    local stamp = receiptsWatermark
    if stamp == nil then return nil end
    return {
        deviceRef = stamp.deviceRef,
        captureOrdinal = stamp.captureOrdinal,
        generation = stamp.generation,
    }
end

-- The same for the device refs before the current one.
function BBB:UploadedThroughPriorRefs()
    local stamps = receiptsPriorWatermarks
    if stamps == nil then return nil end
    local out = {}
    for index, stamp in ipairs(stamps) do
        out[index] = {
            deviceRef = stamp.deviceRef,
            captureOrdinal = stamp.captureOrdinal,
            generation = stamp.generation,
        }
    end
    return out
end

function BBB:LedgerStoreUploadedThrough(storeRef)
    local held = ledgerStoreWatermarks
    if type(held) ~= "table" or type(storeRef) ~= "string" then return nil end
    local ordinal = held.stores[storeRef]
    if ordinal == nil then return nil end
    return { captureOrdinal = ordinal, generation = held.generation }
end

function BBB:SightingStoreUploadedThrough(storeRef)
    local held = sightingStoreWatermarks
    if type(held) ~= "table" or type(storeRef) ~= "string" then return nil end
    local ordinal = held.stores[storeRef]
    if ordinal == nil then return nil end
    return { captureOrdinal = ordinal, generation = held.generation }
end

function BBB:RetailSightingStoreUploadedThrough(storeRef)
    local held = retailSightingStoreWatermarks
    if type(held) ~= "table" or type(storeRef) ~= "string" then return nil end
    local ordinal = held.stores[storeRef]
    if ordinal == nil then return nil end
    return { captureOrdinal = ordinal, generation = held.generation }
end

function BBB:WorldFactStoreUploadedThrough(storeRef)
    local held = worldFactStoreWatermarks
    if type(held) ~= "table" or type(storeRef) ~= "string" then return nil end
    local ordinal = held.stores[storeRef]
    if ordinal == nil then return nil end
    return { captureOrdinal = ordinal, generation = held.generation }
end

-- ── Why the last policy was refused, for `/bbb status` ──
--   "unreadable", "sequence_unreadable", "floor_unreadable", "unsequenced", "sequence_regression" or
--   "sequence_conflict".
local appInfoRefusal = nil
-- Whether the payload last refused as "unsequenced" was the packaged placeholder.
local unsequencedBare = false

local function refuseAppInfo(reason)
    appInfoRefusal = reason
    return false
end

function BBB:AppInfoRefusal()
    return appInfoRefusal
end

-- An addon manager put the packaged AppData.lua back over the desktop app's. Its lanes stay shut
-- until the app writes the file again and the player reloads.
function BBB:AppDataReplaced()
    return appInfoRefusal == "unsequenced" and unsequencedBare == true
end

-- An accepted policy may arm or disarm the item-flow producers (ItemFlow.lua), the
-- sightings capture (Sightings.lua) and the world-facts capture (WorldFacts.lua), which
-- listen for their events only while armed, and holds every read of the auction house under
-- way to the lane as it now stands (ReplicateScan.lua, BrowseWalk.lua, Scanner.lua).
local function appInfoAccepted(self)
    -- Lets the notice about a replaced settings file show again next time (Notices.lua).
    local g = appInfoStore(self)
    if g then g.appDataReplacedSaid = nil end
    for _, name in ipairs({ "ItemFlowPolicyChanged", "SightingsPolicyChanged",
        "RetailSightingsPolicyChanged", "WorldFactsPolicyChanged", "ReplicateLaneMoved", "BrowseWalkLaneMoved",
        "ScanLaneMoved", "PublicPricesPolicyChanged" }) do
        local changed = self[name]
        if type(changed) == "function" then pcall(changed, self) end
    end
end

-- Carry out a revocation's delete when no resettle follows. `tell` also notifies the price
-- surfaces, since a revocation clears the exports.
local function carryOutPolicy(self, tell)
    if pendingAppInfo ~= nil or rawget(self, "db") == nil then return end
    local apply = self.ApplyCollectionPolicy
    if type(apply) == "function" then pcall(apply, self) end
    if tell and type(self.NotifyPriceSourcesChanged) == "function" then
        pcall(self.NotifyPriceSourcesChanged, self)
    end
end

-- ── Action families switched off for the session ──
--   Every payload read this session counts, refused ones too: the switch only takes actions away,
--   and a refused or older payload must not give one back. Only a newer accepted policy, or an
--   unsequenced one, replaces the set.
local familiesOff = { names = {}, count = 0, added = 0 }

-- Bounds a broken file; the desktop app writes at most nine names.
local MAX_FAMILIES_OFF = 64

local function holdFamily(name)
    if type(name) ~= "string" or #name > MAX_FAMILIES_OFF or familiesOff.names[name] then
        return
    end
    if familiesOff.count >= MAX_FAMILIES_OFF then return end
    familiesOff.names[name] = true
    familiesOff.count = familiesOff.count + 1
    familiesOff.added = familiesOff.added + 1
end

local function walkFamilies(listed)
    local visited = 0
    for _, name in pairs(listed) do
        visited = visited + 1
        if visited > MAX_FAMILIES_OFF then return end
        holdFamily(name)
    end
end

local function holdFamiliesOff(payload, replace)
    if replace then familiesOff.names, familiesOff.count = {}, 0 end
    local listed = payload.actionFamiliesDisabled
    if type(listed) == "table" then pcall(walkFamilies, listed) end
end

-- The highest policy sequence this clock allows, or nil when the clock is unreadable. Saved as the
-- floor, a higher one would refuse every real policy after it.
local function policySequenceCeiling(self)
    local now = self:ServerNow()
    if type(now) ~= "number" or now ~= now or now < 1e9 then return nil end
    return (now + MAX_SEQUENCE_LEAD_SECONDS) * 1000
end

local function applyAppInfo(self, payload)
    -- Before every refusal below: a refused payload still switches families off.
    holdFamiliesOff(payload, false)

    local sequence = payload.policySequence
    if sequence ~= nil and not validSafeInteger(sequence) then
        return refuseAppInfo("sequence_unreadable")
    end
    local ceiling = policySequenceCeiling(self)
    if sequence ~= nil and ceiling ~= nil and sequence > ceiling then
        return refuseAppInfo("sequence_unreadable")
    end

    local g = appInfoStore(self)
    if not g then
        queueAppInfo(payload)
        return false
    end

    local floor = g.appDataPolicySequenceFloor
    local hasFloor = validSafeInteger(floor)
    if floor ~= nil and not hasFloor then return refuseAppInfo("floor_unreadable") end

    if sequence == nil then
        if hasFloor then
            unsequencedBare = carriesNoPolicy(payload)
            return refuseAppInfo("unsequenced")
        end
        self.appInfo = payload
        holdFamiliesOff(payload, true)
        applyAppInfoWatermarks(payload)
        appInfoRefusal = nil
        appInfoAccepted(self)
        return true
    end

    -- A saved floor past the ceiling is broken, so this policy is taken as the first and replaces
    -- it.
    local orders = hasFloor and not (ceiling ~= nil and floor > ceiling)

    local tuple = appInfoSemanticTuple(payload)
    local rerecord = false
    if orders then
        if sequence < floor then return refuseAppInfo("sequence_regression") end
        if sequence == floor and sameAppInfoTuple(tuple, g.appDataPolicySemanticTuple) then
            rerecord = tuple.rule == 7 and g.appDataPolicySemanticTuple.rule == 6
        elseif sequence == floor then
            if not sameAsOlderRecording(payload, g.appDataPolicySemanticTuple) then
                return refuseAppInfo("sequence_conflict")
            end
            rerecord = true
        end
    end

    self.appInfo = payload
    appInfoRefusal = nil
    -- At an equal sequence this payload may be the older of the two.
    if not orders or sequence > floor then holdFamiliesOff(payload, true) end
    -- Only now, so a refused payload never lets a queue delete rows.
    applyAppInfoWatermarks(payload)
    if not orders or sequence > floor or rerecord then
        g.appDataPolicySequenceFloor = sequence
        g.appDataPolicySemanticTuple = tuple
    end
    appInfoAccepted(self)
    return true
end

-- `> 0` alone would admit `1/0`, a window that never ends.
local function validExpiry(e)
    return type(e) == "number" and e > 0 and e < 2 ^ 53 and e == math.floor(e)
end

-- Shared with WorkflowPlan.lua, which loads next, takes this table off `BBB` and adds its own
-- functions.
local planBridge = {
    appInfoStore = appInfoStore,
    validExpiry = validExpiry,
    validSafeInteger = validSafeInteger,
    MAX_STAMP_LEAD_SECONDS = MAX_STAMP_LEAD_SECONDS,
    MAX_DELIVERY_LEAD_SECONDS = MAX_DELIVERY_LEAD_SECONDS,
}
BBB._planBridge = planBridge

-- ── The live receive ──
--   A live slot is a copy of AppData.lua loaded after login. Its chunks are held until the slot
--   ends and applied together: the policy first, then the task list and prices only if that policy
--   was accepted.
local live = { receive = nil }

-- What a slot can open or shut in WoW Forever. The Americas are always open, so their Hardcore
-- stands for the word on Hardcore alone.
live.SWITCHED = { "KR", "TW", "HC-US" }

-- API.lua takes this table at load and may set `moved`, which hears when prices change. Never
-- publish `live` itself: `receive` holds undecoded prices.
live.api = { moved = nil }
function live.api.tell()
    local moved = live.api.moved
    if type(moved) == "function" then pcall(moved) end
end
BBB._apiBridge = live.api

-- Read a price line's stamps from its first bytes without decoding it. Nil unless the head is
-- exactly what the desktop app's render.rs writes. Returns the download time, observation time,
-- expiry and whether the delivery is continuous.
function live.headOf(chunk)
    if type(chunk) ~= "string" then return nil end
    local head = chunk:sub(1, 128)
    local stamp, at = head:match("^return {downloadTime=(%d+),()")
    stamp = tonumber(stamp)
    if not validSafeInteger(stamp) then return nil end
    local observed, past = head:match("^observedAt=(%d+),()", at)
    observed = tonumber(observed)
    if past then
        if not validSafeInteger(observed) then return nil end
        at = past
    end
    local expires, rows = head:match("^expiresAt=(%d+),()", at)
    expires = tonumber(expires)
    if rows then
        local timed = head:find("^fields={", rows)
            or retailBook and (head:find('^gameVersion="retail",itemObservedAt={', rows)
                or head:find('^gameVersion="retail",fields={', rows))
        if not validSafeInteger(expires) or not timed then return nil end
    elseif not head:find('^deliveryMode="continuous",', at) then
        return nil
    end
    return stamp, observed, expires, rows == nil
end

-- Whether a live slot's line is the delivery already held, so decoding it again would change
-- nothing.
function live.resident(self, key, chunk)
    local bucket = key ~= nil and priceIndex[key] or nil
    if type(bucket) ~= "table" or bucket.wholeLine ~= true or pendingPrices[key] ~= nil then
        return false
    end
    local okVersion, version = pcall(self.GetGameVersion, self)
    if not okVersion or (version ~= "retail" and version ~= "forever") then return false end
    local stamp, observed, expires, continuous = live.headOf(chunk)
    return stamp ~= nil and stamp == bucket.downloadTime and observed == bucket.observedAt
        and expires == bucket.expiresAt and continuous == (bucket.deliveryMode == "continuous")
end

-- The farm documents and the shared list of trainers and vendors, which FarmDocuments.lua reads: it
-- takes this table at load, sets `envelope`, and closes it at its first login work. Only the login
-- file carries them, one line a type; a later line changes nothing in use.
local farm = {
    caps = { FARM_YIELDS = 1048576, FARM_ROUTES = 4194304, CHEST_PLACES = 1048576,
        FARM_INSTANCES = 1048576, WORLD_SERVICES = 1048576, FARM_OFF = 65536 },
    held = {}, refused = {}, taken = {}, envelope = nil, closed = false,
}
BBB._farmDocumentsBridge = farm

-- A refusal prints nothing; `/bbb status` shows it.
local function takeFarmDocument(dataType, key, chunk)
    if BBB.FARM_DOCUMENTS_DELIVERY_ENABLED ~= true then return end
    if live.receive or farm.closed then
        if not farm.taken[dataType] then farm.refused[dataType] = "live" end
        return
    end
    if farm.taken[dataType] then return end
    farm.taken[dataType] = true
    if type(farm.envelope) ~= "function" then
        farm.refused[dataType] = "off-client"
        return
    end
    if key ~= "forever" or type(chunk) ~= "string" then
        farm.refused[dataType] = "envelope"
        return
    end
    -- Each line feed of the document takes two characters in the chunk.
    if #chunk > 2 * farm.caps[dataType] + 64 then
        farm.refused[dataType] = "size"
        return
    end
    local value, fault, count = loadDataChunk(chunk)
    local passes = fault == nil and count == 1 and type(value) == "string"
    if passes then
        local ok, fits = pcall(farm.envelope, dataType, value)
        passes = ok and fits == true
    end
    if not passes then
        farm.refused[dataType] = "envelope"
        return
    end
    farm.held[dataType], farm.refused[dataType] = value, nil
end

local function applyData(self, dataType, key, chunk)
    if dataType == "RETAIL_FARMS" then
        if not live.receive and farm.retail then farm.retail(key, chunk) end
        return
    end
    if farm.caps[dataType] ~= nil then
        takeFarmDocument(dataType, key, chunk)
        return
    end
    if dataType == "PRICES" then
        if type(key) == "string" then
            if live.receive then
                live.receive.prices[key] = chunk
            else
                pendingPrices[key] = chunk
                -- A paste hands over a table, not text.
                loginPrices[key] = self.IN_GAME_PRICE_DELIVERY_ENABLED and type(chunk) == "string"
                    and chunk:find("marketByDay=", 1, true) and chunk or nil
            end
        end
        return
    end

    -- Checked before the chunk is compiled.
    if dataType == "WORKFLOW_PLAN" and type(chunk) == "string"
        and #chunk > planBridge.MAX_WORKFLOW_PLAN_CHUNK_CHARS then
        if live.receive then live.receive.unreadable[dataType] = true end
        planBridge.recordWorkflowPlanFault("truncated")
        return
    end

    local payload, fault = chunk, nil
    if type(chunk) == "string" then payload, fault = loadDataChunk(chunk) end
    -- A chunk that does not compile or raises is a broken file and is reported once; a value of the
    -- wrong type is skipped quietly. For a plan, `<eof>` in the error means the text was cut off.
    if fault then
        if live.receive then live.receive.unreadable[dataType] = true end
        if dataType == "WORKFLOW_PLAN" then
            planBridge.recordWorkflowPlanFault(
                tostring(fault):find("<eof>", 1, true) and "truncated"
                    or "validation_failed")
        elseif dataType == "APP_INFO" then
            refuseAppInfo("unreadable")
        end
        error(fault, 0)
    end
    if type(payload) ~= "table" then
        if live.receive then live.receive.unreadable[dataType] = true end
        if dataType == "WORKFLOW_PLAN" then
            planBridge.recordWorkflowPlanFault("validation_failed")
        elseif dataType == "APP_INFO" then
            refuseAppInfo("unreadable")
        end
        return
    end

    if live.receive and (dataType == "APP_INFO" or dataType == "WORKFLOW_PLAN") then
        local held = live.receive[dataType]
        held[#held + 1] = payload
        return
    end

    if dataType == "APP_INFO" then
        -- `key` is ignored: the policy covers the whole account. `policySequence` orders policies.
        -- `collectionGeneration` is a random number to compare for equality only.
        if applyAppInfo(self, payload) then carryOutPolicy(self) end
    elseif dataType == "WORKFLOW_PLAN" then
        -- `key` is ignored: a plan covers the whole account.
        planBridge.applyWorkflowPlan(self, payload)
    end
end

-- AppData.lua calls this.
-- - dataType: "PRICES", "APP_INFO", "WORKFLOW_PLAN" or a farm document type
-- - key: a data key such as "US/Atiesh-Alliance", or "Global"
-- - chunk: Lua source, "return {downloadTime=..,fields={..},data={..}}"
function BBB:LoadData(dataType, key, chunk)
    -- WoW runs AppData.lua without a `pcall`, so a raise here would skip the rest of the file, a
    -- consent revocation included.
    local ok, err = pcall(applyData, self, dataType, key, chunk)
    if not ok then reportFault(self, tostring(dataType), err) end
end

function BBB:ResolveAppInfoPolicy()
    if pendingAppInfo == nil then return end
    local queue = pendingAppInfo
    pendingAppInfo = nil
    appInfoDraining = true
    for _, payload in ipairs(queue) do
        applyAppInfo(self, payload)
    end
    appInfoDraining = false
end

-- Hold what a live slot hands `LoadData` until `EndLiveReceive`. A second Begin discards what the
-- first held.
function BBB:BeginLiveReceive()
    live.receive = {
        APP_INFO = {}, WORKFLOW_PLAN = {}, prices = {}, unreadable = {},
        priorRefusal = appInfoRefusal, priorBare = unsequencedBare,
        priorPlanFault = planBridge.planFault(),
        priorFamiliesOff = familiesOff.added,
    }
    return true
end

-- Apply what the slot held. Returns the kinds that landed; why nothing did (an `AppInfoRefusal`
-- word); whether the slot was empty, as the desktop app leaves it outside its live windows; and true
-- where nothing a surface draws has changed. `discard` drops a slot that failed to load. A refused
-- slot still switches action families off.
function BBB:EndLiveReceive(discard)
    local held = live.receive
    live.receive = nil
    if held == nil then return {}, "unsequenced", false end
    local refused = nil
    if discard or held.unreadable.APP_INFO then refused = "unreadable" end
    if not refused and #held.APP_INFO == 0 then refused = "unsequenced" end
    local store = appInfoStore(self)
    local floor = store and store.appDataPolicySequenceFloor
    local opened = {}
    for _, region in ipairs(live.SWITCHED) do opened[region] = self:ForeverRegionOpen(region) end
    local accepted, moved = false, not validSafeInteger(floor)
    for _, payload in ipairs(held.APP_INFO) do
        if refused then
            holdFamiliesOff(payload, false)
        elseif not applyAppInfo(self, payload) then
            refused = appInfoRefusal or "unreadable"
        else
            accepted = true
            if payload.policySequence ~= floor then moved = true end
        end
    end
    -- What is open is no part of the policy's number, yet every price and lane there hangs on it.
    for region, before in pairs(opened) do
        if self:ForeverRegionOpen(region) ~= before then moved = true end
    end
    if refused then
        appInfoRefusal, unsequencedBare = held.priorRefusal, held.priorBare
        planBridge.restorePlanFault(held.priorPlanFault)
        if accepted then carryOutPolicy(self, moved) end
        local shell = self.UI
        if familiesOff.added > held.priorFamiliesOff then
            if type(self.PublicPricesPolicyChanged) == "function" then pcall(self.PublicPricesPolicyChanged, self) end
            if type(shell) == "table" and type(shell.RepaintOpenSection) == "function" then
                pcall(shell.RepaintOpenSection)
            end
        end
        local empty = not discard and #held.APP_INFO == 0 and #held.WORKFLOW_PLAN == 0
            and next(held.prices) == nil and next(held.unreadable) == nil
        return {}, refused, empty
    end
    local kinds = { "APP_INFO" }
    local planAccepted = false
    for _, payload in ipairs(held.WORKFLOW_PLAN) do
        if planBridge.applyWorkflowPlan(self, payload) then planAccepted = true end
    end
    -- A slot is a whole render, and the desktop app withdraws a task list only by leaving its line
    -- out. A line that could not be read withdraws nothing.
    local planWithdrawn = #held.WORKFLOW_PLAN == 0 and not held.unreadable.WORKFLOW_PLAN
        and planBridge.withdrawWorkflowPlan()
    if not planAccepted then planBridge.restorePlanFault(held.priorPlanFault) end
    if planAccepted or planWithdrawn then kinds[#kinds + 1] = "WORKFLOW_PLAN" end
    local current = sessionDataKey or primeDataKey(self)
    local same = live.resident(self, current, held.prices[current])
    local anyPrices = false
    for key, chunk in pairs(held.prices) do
        if not (same and key == current) then
            pendingPrices[key] = chunk
            anyPrices = true
        end
    end
    -- Prices are withdrawn the same way: no line for this realm means none are delivered now.
    if current and held.prices[current] == nil
        and (priceIndex[current] ~= nil or pendingPrices[current] ~= nil) then
        priceIndex[current] = nil
        pendingPrices[current] = nil
        loginPrices[current] = nil
        anyPrices = true
    end
    if anyPrices then kinds[#kinds + 1] = "PRICES" end
    local quiet = same and not moved and not planAccepted and not planWithdrawn
        and familiesOff.added == held.priorFamiliesOff
    -- The player's own prices did not move, so the public price table is not told.
    live.unpriced = (same and not moved) and kinds or nil
    return kinds, nil, nil, quiet
end

-- Any addon can write `BBB.appInfo`, so it may be anything.
local function policy(self)
    local p = self.appInfo
    if type(p) ~= "table" then return nil end
    return p
end

--- The region the desktop app read from the install's `.build.info`, where WoW Forever has its lanes
--- in it, or nil.
function BBB:HelperClientRegion()
    local p = policy(self)
    local region = p and p.clientRegion
    if self:ForeverRegionOpen(region) then return region end
    return nil
end

--- Realm names by region and realm id from the desktop app (`APP_INFO.realmRows`), as a fresh copy.
--- One bad entry, or more than 400 rows, refuses them all.
function BBB:HelperRealmRows()
    local p = policy(self)
    local carried = p and p.realmRows
    local plausible = BBB.PlausibleRealmName
    if type(carried) ~= "table" or type(plausible) ~= "function" then return nil end
    local ok, rows = pcall(function()
        local out, count = {}, 0
        for region, ids in pairs(carried) do
            if type(region) ~= "string" or not region:find("^%u%u$") or type(ids) ~= "table" then
                return nil
            end
            local copy = {}
            for id, name in pairs(ids) do
                count = count + 1
                if count > 400 or not validSafeInteger(id) or not plausible(name) then
                    return nil
                end
                copy[id] = name
            end
            out[region] = copy
        end
        if count == 0 then return nil end
        return out
    end)
    if ok then return rows end
    return nil
end

--- The carried table itself, unvalidated, so a caller can compare by identity to see it change.
function BBB:HelperRealmRowsSource()
    local p = policy(self)
    local carried = p and p.realmRows
    if type(carried) == "table" then return carried end
    return false
end

-- Validated once for each table APP_INFO carries.
function live.heldRealmRows(self)
    local carried = self:HelperRealmRowsSource()
    if not carried then return false end
    local held = live.realmRows
    if type(held) ~= "table" or held.source ~= carried then
        held = { source = carried, rows = self:HelperRealmRows() or false }
        live.realmRows = held
    end
    return held.rows
end

--- The name carried for `id` in `region` or nil, then whether a valid table is carried at all.
function BBB:HelperRealmRow(region, id)
    local rows = live.heldRealmRows(self)
    if not rows then return nil, false end
    local byId = rows[region]
    return type(byId) == "table" and byId[id] or nil, true
end

--- Returns the held table itself; do not write to it.
function BBB:HelperRealmRowsOf(region)
    local rows = live.heldRealmRows(self)
    local byId = rows and rows[region]
    if type(byId) == "table" then return byId end
    return nil
end

--- The website can switch the realm rows off for this release; Identity.lua then reads neither rows
--- nor realm ids. Read at each call, so a live slot can switch it without a /reload.
function BBB:HelperRealmRowsOff()
    local p = policy(self)
    return p ~= nil and p.realmRowsOff == true
end

--- The addon version the desktop app installed here, "1.2.3", or false.
function BBB:HelperAddonOnDisk()
    local okAlone, alone = pcall(self.IsStandalone, self)
    if not okAlone or alone ~= false then return false end
    local p = policy(self)
    local version = p and p.addonOnDisk
    if type(version) ~= "string" or #version > 32 or not version:find("^%d+%.%d+%.%d+$") then
        return false
    end
    return version
end

local NOTICE_HOME = "bootybaybroker.com"

--- Whether a notice may be shown: it needs a letter or digit, and no web address but the site's
--- own. A release's three dotted numbers are fine; four look like an IP address.
function BBB.NoticeTextSayable(text)
    if type(text) ~= "string" or not text:find("%w") then return false end
    local lower = text:lower()
    if lower:find("://", 1, true) or lower:find("www.", 1, true) then return false end
    if lower:find("%d+%.%d+%.%d+%.%d") or lower:find("%x*:%x*:") then return false end
    for token in lower:gmatch("[%w%.%-]+") do
        local bare = token:gsub("^[%.%-]+", ""):gsub("[%.%-]+$", "")
        if bare:find("%w%.%a%a") and bare ~= NOTICE_HOME
            and bare:sub(-#NOTICE_HOME - 1) ~= "." .. NOTICE_HOME then
            return false
        end
    end
    return true
end

--- The website's notice, as a fresh copy, or false when any field is out of form. `expiresAt` may
--- be at most 30 days ahead.
function BBB:HelperNotice()
    local okAlone, alone = pcall(self.IsStandalone, self)
    if not okAlone or alone ~= false then return false end
    local p = policy(self)
    local notice = p and p.notice
    if type(notice) ~= "table" then return false end
    local ok, copy = pcall(function()
        local id, text = notice.id, notice.text
        local untilVersion, expiresAt = notice.untilAddonVersion, notice.expiresAt
        if type(id) ~= "string" or #id > 40 or not id:find("^[a-z0-9%-]+$") then return nil end
        if type(text) ~= "string" or #text > 100
            or not text:find("^[A-Za-z0-9 %.,:;!%?%(%)/%-%+]+$")
            or not BBB.NoticeTextSayable(text) then
            return nil
        end
        if untilVersion ~= nil and (type(untilVersion) ~= "string" or #untilVersion > 32
            or not untilVersion:find("^%d+%.%d+%.%d+$")) then
            return nil
        end
        local now = self:ServerNow()
        if not validSafeInteger(expiresAt) or type(now) ~= "number"
            or expiresAt > now + 30 * 24 * 60 * 60 then
            return nil
        end
        return { id = id, text = text, untilAddonVersion = untilVersion, expiresAt = expiresAt }
    end)
    if ok and type(copy) == "table" then return copy end
    return false
end

--- The highest saved-variables schema the desktop app reads. It decides whether a scan may be
--- written packed, so anything unknown reads as 2.
function BBB:HelperMaxSvSchema()
    local p = policy(self)
    local advertised = p and p.maxSvSchema
    if validSafeInteger(advertised) then return advertised end
    return 2
end

-- Every desktop app reads a scan of 200,000 rows whole. This build exports at most 1,000,000.
local HELPER_SCAN_ROWS_FLOOR = 200000
local HELPER_SCAN_ROWS_CEILING = 1000000

--- Rows per scan the desktop app accepts, or nil where it names no valid figure, as one before
--- 1.52.12 does until it has heard the website's.
function BBB:HelperScanRowsFigure()
    local p = policy(self)
    local advertised = p and p.maxScanRows
    if validSafeInteger(advertised) and advertised >= HELPER_SCAN_ROWS_FLOOR
        and advertised <= HELPER_SCAN_ROWS_CEILING then
        return advertised
    end
    return nil
end

--- Rows one WoW Forever scan may carry. More than 200,000 needs a desktop app that reads the stamp
--- of a large scan (`SCAN_SV_SCHEMA_LARGE`).
function BBB:HelperMaxScanRows()
    local large = BBB.SCAN_SV_SCHEMA_LARGE
    if type(large) == "number" and self:HelperMaxSvSchema() >= large then
        local figure = self:HelperScanRowsFigure()
        if figure then return figure end
    end
    return HELPER_SCAN_ROWS_FLOOR
end

--- How many live slots the desktop app keeps, or nil. A count past the maximum is refused, not
--- clamped: a smaller ring would name other slots than the app writes.
function BBB:HelperLiveSlots()
    local p = policy(self)
    local count = p and p.liveSlots
    local most = BBB.StoredBudget(BBB.LIVE_SLOT_COUNT)
    local okVersion, version = pcall(self.GetGameVersion, self)
    if not okVersion or (version ~= "retail" and version ~= "forever") then
        most = math.min(most, BBB.StoredBudget(BBB.LIVE_SLOT_COUNT_CLASSIC))
    end
    if validSafeInteger(count) and count <= most then return count end
    return nil
end

--- Seconds each live slot's window spans, or nil outside one minute to one day.
function BBB:HelperLiveSlotWindowSeconds()
    local p = policy(self)
    local seconds = p and p.liveSlotWindowSeconds
    if validSafeInteger(seconds) and seconds >= 60 and seconds <= 86400 then
        return seconds
    end
    return nil
end

--- Random text the desktop app writes into this install and into every price string it copies, so
--- `/bbb paste` takes nothing made for another install.
function BBB:HelperPasteToken()
    local p = policy(self)
    local token = p and p.pasteToken
    if type(token) == "string" and #token == 32 and not token:find("[^0-9a-f]") then
        return token
    end
    return nil
end

--- Item-flow capture needs 2: an older desktop app would never read its rows.
function BBB:HelperMaxLedgerSchema()
    local p = policy(self)
    local advertised = p and p.maxLedgerSchema
    if validSafeInteger(advertised) then return advertised end
    return 1
end

--- Sightings capture needs 1: an older desktop app would never read the store.
function BBB:HelperMaxSightingsSchema()
    local p = policy(self)
    local advertised = p and p.maxSightingsSchema
    if validSafeInteger(advertised) then return advertised end
    return 0
end

--- World-facts capture needs 1: an older desktop app would never read the store.
function BBB:HelperMaxWorldFactsSchema()
    local p = policy(self)
    local advertised = p and p.maxWorldFactsSchema
    if validSafeInteger(advertised) then return advertised end
    return 0
end

--- Whether the desktop app uploads a scan of a neutral goblin auction house as a market of its own.
--- An older one does not, so no scan runs there.
function BBB:HelperNeutralHouseScans()
    local p = policy(self)
    return p ~= nil and p.neutralHouseScans == true
end

--- Whether prices come without a scan. With an older desktop app, a Classic realm's prices still
--- follow one.
function BBB:HelperDeliveryWithoutScan()
    local p = policy(self)
    return p ~= nil and p.deliveryWithoutScan == true
end

-- Bounded, because the list may be anything and every surface asks on every paint.
local function lists(listed, wanted)
    local visited = 0
    for _, name in pairs(listed) do
        visited = visited + 1
        if visited > 64 then return false end
        if name == wanted then return true end
    end
    return false
end

--- Whether WoW Forever has its lanes in `region`: always in US and EU, in KR and TW while the
--- website has opened them (`APP_INFO.foreverRegions`), on Hardcore (`HC-US`) where its region is
--- open and the desktop app says that it carries Hardcore (`APP_INFO.foreverHardcore`), and in no
--- other. Read at each call, so a live slot can switch one without a /reload.
function BBB:ForeverRegionOpen(region)
    if region == "US" or region == "EU" then return true end
    local p = policy(self)
    local hardcore = type(region) == "string" and region:match("^HC%-(%u%u)$")
    if hardcore then
        return p ~= nil and p.foreverHardcore == true and self:ForeverRegionOpen(hardcore)
    end
    if region ~= "KR" and region ~= "TW" then return false end
    local listed = p and p.foreverRegions
    if type(listed) ~= "table" then return false end
    local ok, open = pcall(lists, listed, region)
    return ok and open == true
end

--- Whether the website switched this action family off for this release. It can only take actions
--- away, so only a readable list counts, and a standalone install ignores it. Allocates nothing:
--- surfaces ask on every paint.
function BBB:HelperActionFamilyDisabled(family)
    if type(family) ~= "string" then return false end
    if not familiesOff.names[family] then
        local p = policy(self)
        local listed = p and p.actionFamiliesDisabled
        if type(listed) ~= "table" then return false end
        local ok, hit = pcall(lists, listed, family)
        if not (ok and hit == true) then return false end
    end
    local ok, alone = pcall(self.IsStandalone, self)
    return not (ok and alone == true)
end

-- Never turn a generation into text: it needs 15 digits and Lua prints 14, so `tostring`, `..` or a
-- string key corrupts most of them.
local function validGeneration(g)
    return validSafeInteger(g)
end

-- Uploads carry this, never the raw field: one bad value would have every upload refused.
function BBB:CollectionGeneration()
    local p = policy(self)
    local g = p and p.collectionGeneration
    if validGeneration(g) then return g end
    return nil
end

-- Whether the desktop app never wrote its policy here. The packaged AppData.lua leaves every key
-- out, while a revocation writes `false`: a packaged `false` would wipe captured data whenever an
-- addon manager restored the file.
function BBB:CollectionPolicyUnwritten()
    local p = policy(self)
    if p == nil then return true end
    if p.collectionGeneration ~= nil then return false end
    return p.marketCollectionEnabled == nil
        and p.characterCollectionEnabled == nil
        and p.localGoldCaptureEnabled == nil
end

--- Whether this session certainly has no policy: nothing in force, none waiting, being applied or
--- held by a live slot, and the saved floor readable. Constants.lua's WoW Forever region rule goes
--- further only then.
function BBB:CollectionPolicyAbsent()
    if pendingAppInfo ~= nil or appInfoDraining or live.receive ~= nil then return false end
    local g = appInfoStore(self)
    if not g then return false end
    local floor = g.appDataPolicySequenceFloor
    if floor ~= nil and not validSafeInteger(floor) then return false end
    local p = policy(self)
    return p == nil or (p.policySequence == nil and p.clientRegion == nil and carriesNoPolicy(p))
end

-- Whether no desktop app has ever written here. The saved floor tells this from an install whose
-- AppData.lua was put back by an addon manager. An unreadable database answers false.
function BBB:IsStandalone()
    if not self:CollectionPolicyUnwritten() then return false end
    local g = appInfoStore(self)
    if not g then return false end
    return g.appDataPolicySequenceFloor == nil
end

-- Whether the desktop app has written here but was never signed in.
function BBB:AppNotSignedIn()
    if appInfoRefusal ~= nil or not self:CollectionPolicyUnwritten() then return false end
    local p = policy(self)
    return p ~= nil and validSafeInteger(p.policySequence)
end

function BBB:PolicyUnwrittenText()
    local ok, notSignedIn = pcall(self.AppNotSignedIn, self)
    if ok and notSignedIn == true then
        return BBB.LocaleLabel("STATUS_POLICY_NOT_SIGNED_IN",
            "The desktop app has not been signed in yet; sign in to it, then /reload")
    end
    return BBB.LocaleLabel("STATUS_POLICY_UNWRITTEN",
        "The desktop app has not written its settings to this install yet (an addon manager"
        .. " may have replaced AppData.lua); /reload after the desktop app's next sync")
end

-- The desktop app does not run on a Mac.
function BBB:GameRunsOnMac()
    return BBB.ClientCall(rawget(_G, "IsMacClient")) == true
end

-- AceDB leaves a wrong-typed saved value in place, and indexing it would stop the event handler.
-- This repairs one table; a broken `db.global` answers nil instead, since it is the whole account's
-- data.
function BBB:GlobalTable(name)
    local g = self.db and self.db.global
    if type(g) ~= "table" then return nil end
    if type(g[name]) ~= "table" then g[name] = {} end
    return g[name]
end

-- Nil where the player's saved choice cannot be read, which does not mean "off", so nothing is
-- repaired here. `db.profile` can raise while it is evaluated, hence the `pcall`. The reader is one
-- shared function because tooltips call this several times a second.
local function readProfileSection(db, name)
    return db.profile[name]
end

function BBB:ProfileTable(name)
    local db = self.db
    if not db then return nil end
    local ok, section = pcall(readProfileSection, db, name)
    if ok and type(section) == "table" then return section end
    return nil
end

-- Whether this install gets prices without a scan, then whether that needs market sharing.
-- WoW Forever's prices never expire, so only a fresh delivery speaks for the app there.
local function appDelivers(self)
    local okVersion, version = pcall(self.GetGameVersion, self)
    if not okVersion then return false end
    local always = version == "forever" or version == "retail"
    if not always and not self:HelperDeliveryWithoutScan() then return false end
    local okLocal, sweepsLocally = pcall(self.LocalSweepOnlyMarket, self)
    if okLocal and sweepsLocally == true then return false end
    local ok, alone = pcall(self.IsStandalone, self)
    if not (ok and alone == false) then return false end
    if version == "forever" then
        local okHeld, held = pcall(self.FreshDeliveryHeld, self)
        return okHeld and held == true
    end
    if version == "retail" then
        -- The app can withhold its Retail scan fields even where it delivers prices.
        local p = policy(self)
        local app = p and p.appVersion
        if type(app) == "string" and #app <= 32 then
            local major, minor = app:match("^(%d+)%.(%d+)%.%d+$")
            if major then
                return true, tonumber(major) > 1 or (tonumber(major) == 1 and tonumber(minor) >= 62)
            end
        end
        return true, p ~= nil and hasRetailPolicyFields(p)
    end
    return true, true
end

-- Read at call time: signing out can stop the next delivery while a held price still shows.
function BBB:PricesDeliveredWithoutScan()
    local delivers, whileShared = appDelivers(self)
    return delivers and (not whileShared or self:MarketCollectionConsented())
end

-- Does the auction house get scanned on its own when it opens, and whose choice is that
-- ("player" or "default")? The one rule every automatic start and every sentence about
-- it reads. A boolean `scanner.enabled` is the player's `/bbb autoscan on|off`; unset, a
-- Retail market takes RETAIL_AUTOSCAN_DEFAULT on every install, an install the app
-- delivers with no scan (appDelivers, signed in or not) waits for the player's press, and
-- every other install scans, its own sweep pricing the realm. Read at call time, so the
-- app's write moves the default with it. Nil where the preference is unreadable; a
-- predicate that raises counts as no delivery, so the scan stays on.
function BBB:AutoscanEnabled()
    local sc = self:ProfileTable("scanner")
    if not sc then return nil end
    local set = sc.enabled
    if set == true or set == false then return set, "player" end
    return self:AutoscanDefault(), "default"
end

function BBB:AutoscanDefault()
    local okRetail, retail = pcall(self.RetailOwnScanMarket, self)
    if okRetail and retail == true then
        return self.RETAIL_AUTOSCAN_DEFAULT == true
    end
    local ok, delivered = pcall(appDelivers, self)
    return not (ok and delivered == true)
end

function BBB:MarketCollectionConsented()
    local p = policy(self)
    return p ~= nil
        and p.marketCollectionEnabled == true
        and validGeneration(p.collectionGeneration)
end

function BBB:ScanCollectionAllowed(region)
    return self:MarketCollectionConsented() and self:IsScanUploadSupported(region)
        and not self:RegionUnsettled()
end

-- Whether a WoW Forever sweep stays on this PC: the desktop app has written here but does not grant
-- market uploads, or the region is only supposed. The sweep is stored, marked and never exported.
-- Any doubt about the policy answers false.
local function sweepKeptHere(self, region)
    if self:GetGameVersion() ~= "forever" or self:IsScanUploadSupported(region) ~= true then
        return false
    end
    if pendingAppInfo ~= nil then return false end
    local g = appInfoStore(self)
    if not g then return false end
    local raw = rawget(self, "appInfo")
    if raw ~= nil and type(raw) ~= "table" then return false end
    local floor = g.appDataPolicySequenceFloor
    if floor ~= nil and not validSafeInteger(floor) then return false end
    if appInfoRefusal ~= nil and appInfoRefusal ~= "unsequenced" then return false end
    if self:MarketCollectionConsented() then return self:RegionUnsettled() end
    local p = policy(self)
    if not self:CollectionPolicyUnwritten() then
        return p.marketCollectionEnabled == nil or p.marketCollectionEnabled == false
    end
    if appInfoRefusal == nil and floor ~= nil and p ~= nil
        and validSafeInteger(p.policySequence) then
        return true
    end
    if floor == nil or appInfoRefusal ~= "unsequenced" or not unsequencedBare then
        return false
    end
    local held = g.appDataPolicySemanticTuple
    if type(held) ~= "table" then return false end
    local market = held.marketCollectionEnabled
    return market == nil or type(market) == "boolean"
end

function BBB:SweepKeptHere(region)
    local ok, kept = pcall(sweepKeptHere, self, region)
    return ok and kept == true
end

-- Whether a sweep may run at all. It may without upload consent too, and then only fills the local
-- store. What may be uploaded is `ScanCollectionAllowed`'s to say.
function BBB:ScanSweepAllowed(region)
    if self:ScanCollectionAllowed(region) then return true end
    if self:SweepKeptHere(region) then return true end
    if self:LocalSweepOnlyMarket(region) or self:RetailOwnScanMarket(region) then return true end
    return self:IsStandalone() and self:IsScanUploadSupported(region)
end

function BBB:BmahCollectionAllowed(region)
    return self:MarketCollectionConsented() and self:IsBmahUploadSupported(region)
end

-- The player's own setting, for wording only. Whether capture may run is
-- `CharacterCollectionAllowed`, which also needs a client that supports it.
function BBB:CharacterCollectionConsented()
    local p = policy(self)
    return p ~= nil
        and p.characterCollectionEnabled == true
        and validGeneration(p.collectionGeneration)
end

function BBB:CharacterCollectionAllowed(region)
    return self:CharacterCollectionConsented() and self:IsCharacterUploadSupported(region)
end

-- A weaker consent than character sync: it allows Gold.lua's capture and never inventory, auctions
-- or an upload.
function BBB:LocalGoldCaptureAllowed(region)
    region = region or self:GetUploadRegionKey()
    local p = policy(self)
    return p ~= nil
        and p.localGoldCaptureEnabled == true
        and validGeneration(p.collectionGeneration)
        and region ~= nil
end

-- Allows capturing task receipts only; task lists arrive without it.
function BBB:TaskSyncAllowed()
    local p = policy(self)
    return p ~= nil
        and p.taskSyncEnabled == true
        and validGeneration(p.collectionGeneration)
end

-- Allows the upload only. Ledger.lua always records to the player's own disk, because a mail
-- invoice can be read only while the mail is unread.
function BBB:LedgerSyncAllowed()
    local p = policy(self)
    return p ~= nil
        and p.ledgerSyncEnabled == true
        and validGeneration(p.collectionGeneration)
end

-- Rows stamped at or below this, the newest when upload consent was last given, are never uploaded.
-- Not part of the policy tuple: the desktop app writes it later at the same sequence, which would
-- then read as a conflict.
function BBB:LedgerCaptureFloor()
    local p = policy(self)
    local floor = p and p.ledgerCaptureFloor
    if validSafeInteger(floor) then return floor end
    return 0
end

-- Unlike the money ledger, this consent also gates capture: no row is written without it.
function BBB:ItemHistorySyncAllowed()
    local p = policy(self)
    return p ~= nil
        and p.itemHistorySyncEnabled == true
        and validGeneration(p.collectionGeneration)
end

-- The store drops rows at or below this; they would never be uploaded.
function BBB:ItemHistoryCaptureFloor()
    local p = policy(self)
    local floor = p and p.itemHistoryCaptureFloor
    if validSafeInteger(floor) then return floor end
    return 0
end

-- Gates capture too, not only the upload.
function BBB:SightingsSyncAllowed()
    local p = policy(self)
    return p ~= nil
        and p.sightingsSyncEnabled == true
        and validGeneration(p.collectionGeneration)
end

-- The store drops rows at or below this; they would never be uploaded.
function BBB:SightingsCaptureFloor()
    local p = policy(self)
    local floor = p and p.sightingsCaptureFloor
    if validSafeInteger(floor) then return floor end
    return 0
end

function BBB:HelperMaxRetailSightingsSchema()
    local p = policy(self)
    local schema = p and p.maxRetailSightingsSchema
    if BBB.IS_RETAIL and validSafeInteger(schema) then return schema end
    return 0
end

-- The two notices authorize only newer captures under the signed-in generation.
function BBB:RetailSightingsCaptureFloor()
    local p = policy(self)
    if p and p.retailSightingsSyncEnabled == true and self:HelperMaxRetailSightingsSchema() >= 1
        and validSafeInteger(p.policySequence) and (self:CollectionGeneration() or 0) > 1
        and validSafeInteger(p.retailSightingsCaptureFloor) then
        return p.retailSightingsCaptureFloor
    end
    return nil
end

function BBB:RetailSightingsSyncAllowed()
    return self:RetailSightingsCaptureFloor() ~= nil
end

function BBB:RetailScanCaptureFloor()
    local p = policy(self)
    if BBB.IS_RETAIL and p and self:MarketCollectionConsented()
        and validSafeInteger(p.maxRetailScanSchema) and validSafeInteger(p.policySequence)
        and p.collectionGeneration > 1 and validSafeInteger(p.retailScanCaptureFloor) then
        return p.retailScanCaptureFloor
    end
    return nil
end

-- Gates capture too, not only the upload.
function BBB:WorldFactsSyncAllowed()
    local p = policy(self)
    return p ~= nil
        and p.worldFactsSyncEnabled == true
        and validGeneration(p.collectionGeneration)
end

-- Epoch seconds. The store drops rows on or before its UTC day; they would never be uploaded.
function BBB:WorldFactsCaptureFloor()
    local p = policy(self)
    local floor = p and p.worldFactsCaptureFloor
    if validSafeInteger(floor) then return floor end
    return 0
end

-- WorkflowReceipts.lua drops rows at or below this; the desktop app would refuse to send them.
function BBB:ReceiptsCaptureFloor()
    local p = policy(self)
    local floor = p and p.receiptsCaptureFloor
    if validSafeInteger(floor) then return floor end
    return 0
end

-- Whether this bucket's prices may be shown now; then, for an open one, the clock reading used and
-- whether the delivery is continuous. Every unknown closes it. An expiry further ahead than
-- `PriceWindowMaxSeconds` is refused, not clamped, so an edited file cannot keep prices open for
-- good. `now` saves a second clock read.
local function windowIsOpen(self, bucket, now)
    if type(bucket) ~= "table" then return false end
    now = now or self:ServerNow()
    if type(now) ~= "number" or now ~= now or now <= 0 then return false end
    local continuous = false
    if bucket.deliveryMode == "continuous" and bucket.gameVersion == "forever"
        and type(self.GetGameVersion) == "function"
    then
        local ok, version = pcall(self.GetGameVersion, self)
        continuous = ok and version == "forever"
    end
    -- A continuous delivery has no expiry; one that carries it is malformed.
    if continuous then return bucket.expiresAt == nil, now, true end
    local expiresAt = bucket.expiresAt
    if not validExpiry(expiresAt) then return false end
    if not (now < expiresAt) then return false end -- luacheck: ignore 581 (NaN-safe)
    local horizon = BBB.PriceWindowMaxSeconds and BBB.PriceWindowMaxSeconds()
    if type(horizon) ~= "number" or horizon ~= horizon then return true, now, false end
    return (expiresAt - now) <= horizon, now, false
end

-- Copper, ten times the gold cap. `%d` prints nonsense for much larger doubles.
local MAX_COPPER = 10 ^ 12

-- ── Choosing between the player's scan and the delivery ──
--   Decided here, in the shared readers, so the tooltip and the bag total cannot disagree.

-- When the delivered data was observed, or nil. Never fall back to `downloadTime`: the fetch always
-- follows the scan, so an undated delivery would beat everything. A stamp too far ahead of the
-- clock dates nothing, or it would win for good.
local function deliveredStamp(self, bucket, now)
    local stamp = bucket.observedAt
    if not validExpiry(stamp) then return nil end
    now = now or self:ServerNow()
    if type(now) ~= "number" or now ~= now or stamp > now + MAX_DELIVERY_LEAD_SECONDS then
        return nil
    end
    return stamp
end

-- The kill switch, checked in the shared readers so every surface obeys it.
local function priceDeliveryEnabled(self)
    return self.IN_GAME_PRICE_DELIVERY_ENABLED and true or false
end

-- The scan-fresh source's answer for one item: its figure (nil when the sweep did not
-- list it), the sweep's stamp, and when the source stops answering; the stamps come back
-- whenever the source is open, whether or not it holds the item. Last, the sweep's own
-- level for the item where it set that figure aside, and what its goods' reading says of it
-- (ScanPrices.lua).
local function scanSource(self, itemId)
    if not priceDeliveryEnabled(self) then return nil end
    if type(self.ScanPriceFor) ~= "function" then return nil end
    local value, at, endsAt, open, continuous, level, good, units = self:ScanPriceFor(itemId)
    -- A scan reader without the `open` result.
    if open == nil then open = endsAt ~= nil end
    return value, at, endsAt, open, continuous, level, good, units
end

local function scanWindowEnd(self)
    if not priceDeliveryEnabled(self) then return nil end
    if type(self.ScanPriceWindowExpiresAt) ~= "function" then return nil end
    return self:ScanPriceWindowExpiresAt()
end

local function scanSourceState(self)
    if not priceDeliveryEnabled(self) then return false, nil, false end
    if type(self.ScanPriceSourceOpen) == "function" then
        local open, continuous = self:ScanPriceSourceOpen()
        if open then return true, scanWindowEnd(self), continuous and true or false end
        return false, nil, false
    end
    local endsAt = scanWindowEnd(self)
    return endsAt ~= nil, endsAt, false
end

local function continuousDelivery(self, bucket)
    if type(bucket) ~= "table" or bucket.deliveryMode ~= "continuous"
        or bucket.gameVersion ~= "forever" or type(self.GetGameVersion) ~= "function"
    then
        return false
    end
    local ok, version = pcall(self.GetGameVersion, self)
    return ok and version == "forever"
end

-- A stamp slightly ahead reads as now, since the server's clock may lead the realm's. `now` saves a
-- second clock read.
local function observedStamp(self, stamp, now)
    if not validExpiry(stamp) then return nil end
    now = now or self:ServerNow()
    if type(now) ~= "number" or now ~= now or now < 1
        or stamp > now + MAX_DELIVERY_LEAD_SECONDS then
        return nil
    end
    if stamp > now then return math.floor(now) end
    return stamp
end

local function deliveredItemStamp(self, bucket, itemId, now)
    if bucket and bucket.packaged and bucket.gameVersion == "retail" then
        local row = bucket.rows[itemId]
        return observedStamp(self, row and row[5], now)
    end
    local stamps = type(bucket) == "table" and bucket.itemObservedAt or nil
    return observedStamp(self, type(stamps) == "table" and stamps[itemId] or nil, now)
end

-- Must accept exactly what `FormatMoney` does. Separate because `FormatMoney` allocates, and this
-- runs for every bag slot and several times a second under a tooltip.
local function drawableCopper(cell)
    local copper = tonumber(cell)
    if not copper or copper ~= copper then return nil end
    if copper < 0 or copper > MAX_COPPER then return nil end
    return math.floor(copper)
end

-- The Pet Cage holds any battle pet, with the species only in the link, so no price by item id fits
-- it. AHSearch.lua keeps the matching list `AH_SEARCH_VARIANT_ITEM_IDS`.
local UNPRICEABLE_ITEM_IDS = { [82800] = true }

-- Bit 32 of `valueFlags`: not listed now. Tooltip.lua's `notListedNow` must agree.
local function notListedFlags(flags)
    return type(flags) == "number" and flags >= 0 and flags < 2 ^ 31
        and flags == math.floor(flags) and math.floor(flags / 32) % 2 == 1
end

-- The row's min buyout in copper, or nil. A zero counts as no price, as in `marketCopper`.
local function deliveredCopper(bucket, row)
    local flags = bucket.fieldCol.valueFlags
    if row and flags and retailBook and bucket.gameVersion == "retail" and notListedFlags(row[flags]) then
        return nil
    end
    local col = bucket.fieldCol.minBuyout
    local copper = row and col and drawableCopper(row[col]) or nil
    if copper == 0 then return nil end
    return copper
end

-- The delivered buyout, its stamp, and whether the delivery withholds a buyout on purpose. A
-- continuous row without one is a verdict and competes like a price. Retail has separate clocks
-- for the character's realm and the regional commodity market.
local function deliveredReading(self, bucket, itemId)
    if not bucket then return nil, nil, false end
    local row = bucket.rows[itemId]
    local delivered = deliveredCopper(bucket, row)
    if not delivered then
        if not (row and bucket.fieldCol.minBuyout) then return nil, nil, false end
        local flagsCol = bucket.fieldCol.valueFlags
        local absent = notListedFlags(flagsCol and row[flagsCol])
        if not (absent and bucket.gameVersion == "retail" and self:GetGameVersion() == "retail")
            and not continuousDelivery(self, bucket) then return nil, nil, false end
        local stamp
        if absent then
            if retailBook and bucket.gameVersion == "retail" and bucket.retailAbsentAt ~= nil then
                local at = retailBook.absentAt(bucket, itemId, self:ServerNow())
                return nil, at, at ~= nil
            end
            local sweptAt, now = deliveredStamp(self, bucket), self:ServerNow()
            if sweptAt and type(now) == "number" and sweptAt <= now then stamp = sweptAt end
        end
        return nil, stamp or deliveredItemStamp(self, bucket, itemId), true
    end
    if bucket.packaged or continuousDelivery(self, bucket) then
        return delivered, deliveredItemStamp(self, bucket, itemId), false
    end
    if bucket.gameVersion == "retail" and bucket.itemObservedAt
        and self:GetGameVersion() == "retail" then
        local at = deliveredItemStamp(self, bucket, itemId)
        if at then return delivered, at, false end
    end
    return delivered, deliveredStamp(self, bucket), false
end

-- The newer reading wins, and an undated delivery loses to a scan. Returns the buyout, whether it
-- is the scan's, and the stamp of a verdict that withheld one.
local function arbitrateBuyout(self, bucket, itemId, scanBuyout, scanAt)
    local delivered, deliveredAt, withheld = deliveredReading(self, bucket, itemId)
    local verdictAt = withheld and deliveredAt or nil
    local scanned = drawableCopper(scanBuyout)
    if not scanned then return delivered, false, verdictAt end
    if not delivered then
        if verdictAt and (scanAt == nil or scanAt <= verdictAt) then
            return nil, false, verdictAt
        end
        return scanned, true
    end
    if deliveredAt == nil then return scanned, true end
    if scanAt == nil or scanAt <= deliveredAt then return delivered, false end
    return scanned, true
end

-- A guild or group member's shared scan. Under `pcall` because it came from another client.
local function openPeer(self)
    if not priceDeliveryEnabled(self) then return nil end
    if type(self.OpenPeerPrices) ~= "function" then return nil end
    local ok, map, at, endsAt, from = pcall(self.OpenPeerPrices, self)
    if not ok or type(map) ~= "table" or not validExpiry(at) or not validExpiry(endsAt)
        or type(from) ~= "string" then
        return nil
    end
    return map, at, endsAt, from
end

local function peerSource(self, itemId)
    local map, at, endsAt, from = openPeer(self)
    if not map then return nil end
    return map[itemId], at, endsAt, true, from
end

-- A shared scan leads only when strictly newer than a dated price, or where neither other source
-- has one and no newer verdict withholds it. Returns the price, whether it is the scan's, whether
-- it is shared, then the price and source without the shared scan, for money decisions.
local function arbitrateWithPeer(self, bucket, itemId, scanBuyout, scanAt, peerBuyout, peerAt)
    local buyout, fromScan, verdictAt = arbitrateBuyout(self, bucket, itemId, scanBuyout,
        scanAt)
    local peer = drawableCopper(peerBuyout)
    if not peer or peer <= 0 or not validExpiry(peerAt) then
        return buyout, fromScan, false, buyout, fromScan
    end
    if buyout == nil then
        if verdictAt and peerAt <= verdictAt then return nil, false, false, nil, false end
        return peer, false, true, nil, false
    end
    local standing
    if fromScan then
        standing = scanAt
    else
        local _, deliveredAt = deliveredReading(self, bucket, itemId)
        standing = deliveredAt
    end
    if not validExpiry(standing) or peerAt <= standing then
        return buyout, fromScan, false, buyout, fromScan
    end
    return peer, false, true, buyout, fromScan
end

-- ── BootyBayBroker Data ──
--   Each region's folder loads once, out of combat, while no fresh delivery is held.
--   - asked: true once the folder ran, or the character's two raw faction houses in KR and TW
--   - due, fight: the load waits for the next frame, or for combat to end
--   - held: what the loading folder handed over, false once a malformed call spent it
local packagedPrices = { asked = {}, due = false, fight = false, listening = false,
    receiving = nil, held = nil, bucket = nil, key = nil, builtAt = nil, FAULT = {} }

function packagedPrices.ceiling(builtAt)
    local horizon = BBB.PriceWindowMaxSeconds and BBB.PriceWindowMaxSeconds()
    if type(builtAt) ~= "number" or type(horizon) ~= "number" or horizon ~= horizon then
        return nil
    end
    return builtAt + horizon
end

function packagedPrices.dated(builtAt, now)
    local ceiling = packagedPrices.ceiling(builtAt)
    if type(now) ~= "number" or ceiling == nil then return false end
    if now >= ceiling then
        -- A clock set back must not let an expired file price another market.
        for folder, file in pairs(packagedPrices.asked) do
            if type(file) == "table" and file.builtAt <= builtAt then packagedPrices.asked[folder] = true end
        end
        if packagedPrices.builtAt and packagedPrices.builtAt <= builtAt then
            packagedPrices.bucket, packagedPrices.key, packagedPrices.builtAt = nil, nil, nil
        end
        packagedPrices.retryAt = nil
        return false
    end
    return builtAt <= now + MAX_DELIVERY_LEAD_SECONDS
end

-- The price file's own spelling of a realm key: "us/<world>" in lowercase letters and digits, then
-- the faction and the region's folder. Nil for any other key, such as Hardcore's `HC-US`.
function packagedPrices.world(key)
    if type(key) ~= "string" then return nil end
    local region, realm, faction = key:match("^(%u%u)/(.+)%-(%a+)$")
    if (region ~= "US" and region ~= "EU" and region ~= "KR" and region ~= "TW")
        or (faction ~= "Alliance" and faction ~= "Horde") then
        return nil
    end
    return region:lower() .. "/" .. (realm:lower():gsub("[^a-z0-9]", "")), faction,
        "BootyBayBrokerData_" .. region
end

-- The slowest regular WoW Forever delivery comes every 8 hours, so one a day old means the desktop
-- app has stopped delivering.
packagedPrices.FRESH_SECONDS = 26 * 3600

-- Checked by fetch time, since a WoW Forever delivery has no expiry.
function packagedPrices.fresh(self, bucket, now)
    if type(bucket) ~= "table" or next(bucket.rows) == nil then return false end
    now = now or self:ServerNow()
    local fetched = bucket.downloadTime
    return windowIsOpen(self, bucket, now) and validSafeInteger(fetched)
        and math.abs(now - fetched) < packagedPrices.FRESH_SECONDS
end

function packagedPrices.delivered(self, key)
    if pendingPrices[key] ~= nil then return resolvePending(self, key) or priceIndex[key] end
    return priceIndex[key]
end

function packagedPrices.unserved(self, key, now)
    return not packagedPrices.fresh(self, packagedPrices.delivered(self, key), now)
end

-- Whether the price file may lead a delivery that is open but not fresh: only with the later
-- reading. An undated delivery yields to a dated file; if the file is undated, the delivery stays.
function packagedPrices.leads(self, bucket, delivered, now)
    if not windowIsOpen(self, delivered, now) or next(delivered.rows) == nil then return true end
    local deliveredAt = deliveredStamp(self, delivered, now)
    local heldAt = deliveredStamp(self, bucket, now)
    if deliveredAt == nil then return heldAt ~= nil end
    return heldAt ~= nil and heldAt > deliveredAt
end

--- Whether the desktop app delivers to this realm now. While it does, the price file is not loaded.
function BBB:FreshDeliveryHeld()
    local key = dataKey(self)
    if key == nil then return false end
    return not packagedPrices.unserved(self, key)
end

-- The region folder holds prices for goods that stack, and maps the player's realm id to its
-- shared auction house. Realm names change with the language of the client.
function packagedPrices.retail(key)
    local region = type(key) == "string" and key:match("^(%u%u)/.+$")
    if region ~= "US" and region ~= "EU" and region ~= "KR" and region ~= "TW" then return end
    local guid = BBB.PlainValue(BBB.ClientCall(_G.UnitGUID, "player"))
    local id = type(guid) == "string" and tonumber(guid:match("^Player%-(%d+)%-%x+$"))
    if validSafeInteger(id) and id < 2 ^ 31 then
        return "BootyBayBrokerData_Retail_" .. region, id
    end
end

function packagedPrices.wanted(self, key)
    if not priceDeliveryEnabled(self) then return nil end
    local okVersion, version = pcall(self.GetGameVersion, self)
    if okVersion and version == "retail" then
        local folder, id = packagedPrices.retail(key)
        if folder and not packagedPrices.asked[folder] and packagedPrices.unserved(self, key) then
            return folder, id
        end
        return nil
    end
    if not okVersion or version ~= "forever" then return nil end
    local _, _, folder = packagedPrices.world(key)
    if folder == nil or key == packagedPrices.key then return nil end
    local file = packagedPrices.asked[folder]
    if file == true or (file and not file[key]) then return nil end
    if self:HasPricePool() and not packagedPrices.unserved(self, key) then return nil end
    return folder
end

-- Older clients have a global of the same name instead.
function packagedPrices.api(member)
    local ns = rawget(_G, "C_AddOns")
    if type(ns) == "table" then
        local ok, fn = pcall(function() return ns[member] end)
        if ok and type(fn) == "function" then return fn end
    end
    local legacy = rawget(_G, member)
    if type(legacy) == "function" then return legacy end
    return nil
end

function packagedPrices.present(folder)
    local info = packagedPrices.api("GetAddOnInfo")
    if info == nil then return false end
    local ok, name, _, _, _, reason = pcall(info, folder)
    if not ok then return false end
    name, reason = BBB.PlainValue(name), BBB.PlainValue(reason)
    return name ~= nil and reason ~= "MISSING"
end

--- Whether `folder` is one of BootyBayBroker Data's, for a list of the other addons (ErrorReport.lua).
function BBB.IsDataFolder(folder)
    return type(folder) == "string" and folder:find("^BootyBayBrokerData_") ~= nil
end

-- A Taiwanese client can call itself Korean. Ask Battle.net only if a file is installed.
function packagedPrices.market(self, key)
    if not priceDeliveryEnabled(self) then return nil end
    local version = self:GetGameVersion()
    if version == "retail" then return key end
    if version ~= "forever" then return nil end
    local region = key and key:match("^([^/]+)/") or self:GetUploadRegionKey()
    if region ~= "KR" and region ~= "TW" then return key end
    if packagedPrices.present("BootyBayBrokerData_KR") or packagedPrices.present("BootyBayBrokerData_TW") then
        return self:ForeverSnapshotKey(region, packagedPrices.recheck)
    end
    return nil
end

-- Load a frame later, so a settle that runs inside a hover compiles nothing there.
function packagedPrices.settle(self, key)
    snapshotKey = nil
    snapshotKey, packagedPrices.other, packagedPrices.retryAt = packagedPrices.market(self, key)
    if snapshotKey == nil or packagedPrices.due or packagedPrices.fight then return end
    local folder = packagedPrices.wanted(self, snapshotKey)
    if not folder or not packagedPrices.present(folder) then return end
    packagedPrices.due = true
    if not BBB.ClientAfter(0, function() pcall(packagedPrices.load, self) end) then
        packagedPrices.due = false
    end
end

-- Take the old price down even where the corrected region's folder is missing.
function packagedPrices.recheck(self)
    local before, waiting = snapshotKey, not self:PricesSettled()
    packagedPrices.settle(self, sessionDataKey)
    if before ~= snapshotKey and packagedPrices.bucket ~= nil then
        self:NotifyPriceSourcesChanged()
    elseif waiting and self:PricesSettled() then
        live.api.tell()
    end
end

-- Reported once a session. `FAULT` is a table, so no name from AppData.lua can take its place.
function packagedPrices.fault(self, err)
    if type(BBB.NoteFault) == "function" then
        BBB.NoteFault("data", scrubFault(err), "BootyBayBroker Data")
    end
    local faults = self._loadDataFaults
    if type(faults) ~= "table" then
        faults = {}
        self._loadDataFaults = faults
    end
    if not self.Print or faults[packagedPrices.FAULT] then return end
    faults[packagedPrices.FAULT] = true
    self:Print(BBB.FormatLabel("CMD_FAULT_PACKAGED",
        "BootyBayBroker Data could not be read: %s", scrubFault(err))
        .. BBB.LocaleLabel("CMD_FAULT_REPORT", " — please report it at bootybaybroker.com."))
end

function packagedPrices.read(folder, region, expectedHouse)
    local load = packagedPrices.api("LoadAddOn")
    if load == nil then return nil end
    packagedPrices.asked[folder] = true
    packagedPrices.receiving, packagedPrices.held = region or folder:sub(-2):lower(), nil
    packagedPrices.expectedHouse = expectedHouse
    local ok, loaded = pcall(load, folder)
    if ok then loaded = BBB.PlainValue(loaded) end
    local held = packagedPrices.held
    packagedPrices.receiving, packagedPrices.held, packagedPrices.expectedHouse = nil, nil, nil
    if ok and loaded and type(held) == "table" then return held end
    return nil
end

function packagedPrices.house(held, key)
    local world, faction = packagedPrices.world(key)
    local pair = world and held.worlds[world]
    local house = type(pair) == "table" and pair[faction == "Alliance" and 1 or 2] or nil
    local chunk = type(house) == "number" and held.houses[house] or nil
    return type(chunk) == "string" and chunk or nil
end

-- A rule or realm id can arrive late. Keep just the two possible chunks for a correction and
-- decode only the one that applies now.
function packagedPrices.keep(self, folder, key, other)
    local file = packagedPrices.asked[folder]
    local held = file or packagedPrices.read(folder)
    if not held then return false end
    local now = self:ServerNow()
    if not packagedPrices.dated(held.builtAt, now) then return false end
    local chunk
    if file then
        chunk = file[key]
    else
        chunk = packagedPrices.house(held, key)
        if other then
            packagedPrices.asked[folder] = { builtAt = held.builtAt, [key] = chunk,
                [other] = packagedPrices.house(held, other) }
        end
    end
    if chunk == nil then return false end
    local payload, fault = loadDataChunk(chunk, "BBB-PriceData")
    if fault == nil and (type(payload) ~= "table" or payload.deliveryMode ~= "continuous"
        or payload.gameVersion ~= "forever" or payload.expiresAt ~= nil) then
        fault = "not a continuous WoW Forever chunk"
    end
    local bucket
    if fault == nil then
        local ok, built = pcall(priceBucket, payload, nil, false)
        if ok then bucket = built else fault = built end
    end
    if fault ~= nil then
        packagedPrices.fault(self, fault)
        return false
    end
    if next(bucket.rows) == nil or not windowIsOpen(self, bucket, now) then return false end
    bucket.packaged = true
    bucket.marketByDay, bucket.marketByDayEnd = nil, nil
    bucket.variants, bucket.variantMemo = nil, nil
    bucket.variantsLastSeen, bucket.lastSeenMemo = nil, nil
    packagedPrices.bucket, packagedPrices.key = bucket, key
    packagedPrices.builtAt = held.builtAt
    return true
end

-- Never mix builds. If both books list an item, take the newer reading, the realm on a tie,
-- as the desktop feed does.
function packagedPrices.keepRetail(self, folder, key, realmId)
    local held = packagedPrices.read(folder, nil, 0)
    if not held then return false end
    local now = self:ServerNow()
    if not packagedPrices.dated(held.builtAt, now) then return false end
    -- A realm with no local auctions still shares the region's goods.
    local books = { held.data }
    local house = held.realms[realmId]
    if house ~= nil then
        if not validSafeInteger(house) or house >= 2 ^ 31 then return false end
        local name = folder .. "_" .. tostring(house)
        if not packagedPrices.present(name) or BBB.ClientInCombat() then return false end
        local realm = packagedPrices.read(name, held.region, house)
        if not realm or realm.builtAt ~= held.builtAt then return false end
        books[2] = realm.data
    end
    local bucket = priceBucket({
        gameVersion = "retail", downloadTime = held.builtAt, observedAt = 0,
        -- A build a few seconds ahead of the client must still fit its maximum price window.
        expiresAt = packagedPrices.ceiling(math.min(now, held.builtAt)),
        fields = { "itemId", "minBuyout", "marketValue", "numAuctions", "observedAt" },
    }, nil, false)
    if not windowIsOpen(self, bucket, now) then return false end
    for _, book in ipairs(books) do
        if #book < 1 or #book > 45000 then return false end
        local oldest, newest, previous = math.huge, 0, 0
        for i = 1, #book do
            local row = book[i]
            if type(row) ~= "table" then return false end
            local id, buy, market, count, at = row[1], row[2], row[3], row[4], row[5]
            if not validSafeInteger(id) or id >= 2 ^ 31 or id <= previous or row[6] ~= nil
                or (buy == nil and market == nil)
                or (buy ~= nil and (not validSafeInteger(buy) or buy > MAX_COPPER))
                or (market ~= nil and (not validSafeInteger(market) or market > MAX_COPPER))
                or not validSafeInteger(count) or count >= 2 ^ 31 or not validSafeInteger(at)
                or at > held.builtAt + MAX_DELIVERY_LEAD_SECONDS then return false end
            oldest, newest = math.min(oldest, at), math.max(newest, at)
            previous = id
            if not bucket.rows[id] or at >= bucket.rows[id][5] then bucket.rows[id] = row end
        end
        if newest - oldest > 3 * 3600 or held.builtAt - newest > packagedPrices.FRESH_SECONDS then
            return false
        end
        bucket.observedAt = math.max(bucket.observedAt, newest)
    end
    bucket.packaged = true
    packagedPrices.bucket, packagedPrices.key, packagedPrices.builtAt = bucket, key, held.builtAt
    return true
end

-- In combat the load waits for the fight to end.
function packagedPrices.load(self)
    packagedPrices.due = false
    local key = snapshotKey
    local folder, realmId = packagedPrices.wanted(self, key)
    if not folder then return end
    if BBB.ClientInCombat() then
        if not packagedPrices.listening and type(self.AddEventListener) == "function" then
            packagedPrices.listening = pcall(self.AddEventListener, self, "PLAYER_REGEN_ENABLED",
                "OnPackagedPricesCombatEnded")
        end
        packagedPrices.fight = packagedPrices.listening
        return
    end
    local keep = realmId and packagedPrices.keepRetail or packagedPrices.keep
    local okKeep, kept = pcall(keep, self, folder, key, realmId or packagedPrices.other)
    if okKeep and kept then
        self:NotifyPriceSourcesChanged()
    else
        local file = packagedPrices.asked[folder]
        if type(file) == "table" then file[key] = nil end
        if not okKeep then packagedPrices.fault(self, kept) end
    end
end

-- The price file's bucket where it may price `key` now: not past its ceiling, and no fresh or newer
-- delivery held. Past the ceiling it is released. Answers the same three values as `currentBucket`.
function packagedPrices.open(self, key, delivered)
    if packagedPrices.retryAt and snapshotKey then
        local frame = BBB.PlainValue(BBB.ClientCall(rawget(_G, "GetTime")))
        if type(frame) == "number" and frame >= packagedPrices.retryAt then
            packagedPrices.retryAt = nil
            pcall(packagedPrices.recheck, self)
        end
    end
    local bucket = packagedPrices.bucket
    if bucket == nil or key ~= snapshotKey or key ~= packagedPrices.key then return nil end
    if bucket.gameVersion == "retail" and self:GetGameVersion() ~= "retail" then return nil end
    local now = self:ServerNow()
    if not packagedPrices.dated(packagedPrices.builtAt, now) then return nil end
    local open, _, continuous = windowIsOpen(self, bucket, now)
    if not open then return nil end
    if packagedPrices.fresh(self, delivered, now)
        or not packagedPrices.leads(self, bucket, delivered, now) then
        return nil
    end
    return bucket, now, continuous
end

-- The price bucket for the current realm, or nil; then the clock reading used and whether the
-- delivery is continuous. Every read of a delivered price must come through here: this is where the
-- price pool and the expiry are checked, and no surface checks them itself. The player's scan and
-- shared scans do not pass here, so their readers ask the kill switch on their own. An expired
-- bucket stays in memory but cannot be read.
local function currentBucket(self)
    -- Before the pool memo, which remembers only that a check once passed.
    if not self.IN_GAME_PRICE_DELIVERY_ENABLED then return nil end
    -- A leftover AppData.lua may hold prices for a realm the website does not price, such as plain
    -- Era.
    if not pricePoolEligible then
        local region = self:GetUploadRegionKey()
        if not region then return nil end
        if not self:HasPricePool(region) then
            if region == "KR" or region == "TW" then return packagedPrices.open(self, snapshotKey) end
            return nil
        end
        pricePoolEligible = true
    end
    local key = dataKey(self)
    -- Read a waiting line even beside a held delivery; `decodeChunk` keeps whichever is newer.
    local bucket = priceIndex[key]
    if pendingPrices[key] ~= nil then bucket = resolvePending(self, key) or priceIndex[key] end
    local open, now, continuous = windowIsOpen(self, bucket)
    if not open then return packagedPrices.open(self, key) end
    if packagedPrices.bucket ~= nil then
        local packaged, at, endless = packagedPrices.open(self, key, bucket)
        if packaged then return packaged, at, endless end
    end
    return bucket, now, continuous
end

-- An open scan always has rows; an open delivery can be empty.
function BBB:HasPrices()
    local bucket = currentBucket(self)
    if bucket ~= nil and next(bucket.rows) ~= nil then return true end
    local scanOpen = scanSourceState(self)
    if scanOpen then return true end
    local _, _, _, peerOpen = peerSource(self, nil)
    return peerOpen == true
end

-- A key from the file can be a string, a fraction or negative.
local function listableItemId(id)
    return type(id) == "number" and id >= 1 and id < 2 ^ 31 and id == math.floor(id)
        and not UNPRICEABLE_ITEM_IDS[id]
end

-- Clear the caller's array, so no old id is read from it after a nil answer.
local function emptied(into)
    for key in pairs(into) do into[key] = nil end
    return nil
end

--- Fill `into` with the id of every item an open source prices, unordered, or return nil with it
--- emptied when none is open. Returns `n, deliveredOpen, scanOpen, peerOpen, scanLeads, peerLeads,
--- peerFrom`. `scanLeads` and `peerLeads` false means that source leads no row; true means only
--- that it may.
function BBB:PricedItemIds(into)
    if type(into) ~= "table" then return nil end
    if not priceDeliveryEnabled(self) then return emptied(into) end
    local held = #into
    local okBucket, bucket = pcall(currentBucket, self)
    local rows = okBucket and type(bucket) == "table" and bucket.rows or nil
    local deliveredOpen = rows ~= nil
    local perItem = rows and bucket.gameVersion == "retail" and bucket.itemObservedAt
    local deliveredAt = rows and not bucket.packaged and not perItem
        and not continuousDelivery(self, bucket) and deliveredStamp(self, bucket) or nil
    local col = deliveredAt and type(bucket.fieldCol) == "table" and bucket.fieldCol.minBuyout
        or nil
    local n = 0
    if rows then
        for id in pairs(rows) do
            if listableItemId(id) then
                n = n + 1
                into[n] = id
            end
        end
    end
    -- The scan's ids are appended, then packed down over those the delivery holds too.
    local scanFrom, written, scanOpen, scanLeads, scanAt = n, n, false, false, nil
    if type(self.ScanPriceIds) == "function" then
        local okScan, m = pcall(self.ScanPriceIds, self, into, n)
        if okScan and type(m) == "number" and m > n and m < 2 ^ 31 and m == math.floor(m) then
            scanOpen, written, scanLeads = true, m, true
            if deliveredAt then
                local okAt, _, at = pcall(scanSource, self, nil)
                scanAt = okAt and validExpiry(at) and at or nil
                scanLeads = scanAt == nil or scanAt > deliveredAt
            end
            local kept = n
            for i = n + 1, m do
                local id = into[i]
                if listableItemId(id) then
                    local row = rows and rows[id]
                    if row == nil then
                        kept = kept + 1
                        into[kept] = id
                    elseif not scanLeads then
                        -- An older scan still leads a row that has only a market value.
                        local own = col and drawableCopper(row[col])
                        scanLeads = own == nil or own <= 0
                    end
                end
            end
            n = kept
            if n > scanFrom then scanLeads = true end
        end
    end
    if retailBook and retailBook.localBook and retailBook.localBook(self) then
        scanOpen, scanLeads = true, true
    end
    local map, peerAt, _, peerFrom = openPeer(self)
    local peerLeads = false
    if map then
        peerLeads = not deliveredAt or peerAt > deliveredAt
            or (scanLeads and (scanAt == nil or peerAt > scanAt))
        local seen
        if n > scanFrom and next(map) ~= nil then
            seen = {}
            for i = scanFrom + 1, n do seen[into[i]] = true end
        end
        for id in pairs(map) do
            if listableItemId(id) then
                local row = rows and rows[id]
                if row == nil and not (seen and seen[id]) then
                    n = n + 1
                    into[n] = id
                    peerLeads = true
                elseif row ~= nil and not peerLeads then
                    local own = col and drawableCopper(row[col])
                    peerLeads = own == nil or own <= 0
                end
            end
        end
    end
    if not (deliveredOpen or scanOpen or map) then return emptied(into) end
    -- Clear what the caller held past `n`, and what a failed append left behind.
    local stop, i = math.max(held, written), n + 1
    while i <= stop or into[i] ~= nil do
        into[i] = nil
        i = i + 1
    end
    return n, deliveredOpen, scanOpen, map ~= nil, scanLeads, peerLeads, map and peerFrom or nil
end

-- The key that would price this WoW Forever character if the ruleset read the other way, or nil.
local function otherRulesetKey(self, key)
    if self:GetGameVersion() ~= "forever" or type(self.OtherRulesetRealm) ~= "function" then
        return nil
    end
    local realm = self:OtherRulesetRealm()
    local region, faction = key:match("^([^/]+)/.+%-(%a+)$")
    if not (realm and region) then return nil end
    return (region:match("^HC%-(.+)$") or "HC-" .. region) .. "/" .. realm .. "-" .. faction
end

-- Decode this realm's prices and release every other realm's. Core.lua calls it at PLAYER_LOGIN,
-- the first moment the key can match the desktop app's.
function BBB:SettlePrices()
    if type(self.PublicPricesPolicyChanged) == "function" then pcall(self.PublicPricesPolicyChanged, self) end
    local waiting = not self:PricesSettled()
    local key = primeDataKey(self)
    resolvePending(self, key or dataKey(self))
    pcall(packagedPrices.settle, self, key)
    pricesSettled = true
    -- It looks again on the next frame: the player's own scan is read later in this login, and can be all
    -- that names the market.
    if waiting then live.api.tell() end
    -- Until then the key matches nothing, and releasing would discard every chunk for the session.
    if not key then return end
    -- WoW Forever may correct its ruleset after login and settle again under the other key, so keep
    -- that one's chunk.
    local held, login
    local twin = otherRulesetKey(self, key)
    if twin then held, login = pendingPrices[twin], loginPrices[twin] end
    pendingPrices, loginPrices = {}, {}
    if held ~= nil then pendingPrices[twin] = held end
    if held ~= nil and login ~= nil and self.IN_GAME_PRICE_DELIVERY_ENABLED then
        loginPrices[twin] = login
    end
end

--- Whether reading a price now decodes nothing. API.lua asks, so another addon's call never
--- triggers the decode. A market without a session key has nothing pending; a price file can still name
--- it, or the player's own scan be open there.
function BBB:PricesSettled()
    if not pricesSettled then return false end
    if sessionDataKey == nil then return snapshotKey ~= nil or scanSourceState(self) == true end
    return pendingPrices[sessionDataKey] == nil
end

-- Whether the public price table holds any price for this realm. A shared scan does not count: the
-- table never answers from one.
function live.api.holds(self)
    if not priceDeliveryEnabled(self) or not self:PricesSettled() then return false end
    local bucket, now = currentBucket(self)
    if bucket ~= nil and next(bucket.rows) ~= nil or scanSourceState(self) == true then return true end
    if not retailBook then return false end
    local pieces = bucket ~= nil and retailBook.open(self, bucket, now) or nil
    return pieces ~= nil and next(pieces) ~= nil or retailBook.localBook(self) ~= nil
end

-- When the public price table's prices next expire, or nil. A shared scan does not count: the table
-- never answers from one.
function live.api.endsAt(self)
    if not priceDeliveryEnabled(self) or not self:PricesSettled() then return nil end
    local earliest = self:PriceWindowExpiresAt()
    local open = self:PackagedPricesOpen()
    local horizon = BBB.PriceWindowMaxSeconds and BBB.PriceWindowMaxSeconds()
    if open and type(horizon) == "number" and horizon == horizon then
        local ceiling = packagedPrices.builtAt + horizon
        if earliest == nil or ceiling < earliest then earliest = ceiling end
    end
    local function sooner(at)
        if at and (earliest == nil or at < earliest) then earliest = at end
    end
    sooner(scanWindowEnd(self))
    if retailBook then
        local bucket, now = currentBucket(self)
        local pieces = bucket ~= nil and retailBook.open(self, bucket, now) or nil
        sooner(pieces and retailBook.deadline(pieces, bucket, now))
        sooner((select(3, retailBook.localBook(self))))
    end
    return earliest
end

-- ── Prices pasted by the player ──
--   Pack.lua decodes the paste to a table. A paste can come from any install, so the game version
--   must match, and a stamp in the future is refused because it would block every later delivery.
--   Returns true and whether it is now in use, or false and `kill_switch`, `shape`, `game_version`
--   or `window`.
function BBB:AdmitPriceTable(key, payload)
    if not priceDeliveryEnabled(self) then return false, "kill_switch" end
    if type(key) ~= "string" or key == "" or type(payload) ~= "table"
        or type(payload.fields) ~= "table" or type(payload.data) ~= "table" then
        return false, "shape"
    end
    local okVersion, version = false, nil
    if type(self.GetGameVersion) == "function" then
        okVersion, version = pcall(self.GetGameVersion, self)
    end
    if not okVersion or type(version) ~= "string" or payload.gameVersion ~= version then
        return false, "game_version"
    end
    local now = self:ServerNow()
    if not validSafeInteger(payload.downloadTime) or type(now) ~= "number" or now ~= now
        or payload.downloadTime > now + MAX_DELIVERY_LEAD_SECONDS then
        return false, "window"
    end
    local observedAt = payload.observedAt
    if type(observedAt) == "number" and observedAt > now + MAX_DELIVERY_LEAD_SECONDS then
        return false, "window"
    end
    if not windowIsOpen(self, payload) then return false, "window" end
    self:LoadData("PRICES", key, payload)
    if key ~= dataKey(self) then return true, false end
    resolvePending(self, key)
    local bucket = priceIndex[key]
    return true, bucket ~= nil and bucket.fields == payload.fields
end

-- For surfaces the open section's repaint does not reach: a hidden window, the auction dock.
local priceSourcesListeners = {}

--- Registering the same function twice adds it once.
function BBB:RegisterPriceSourcesListener(fn)
    if type(fn) ~= "function" then return false end
    for i = 1, #priceSourcesListeners do
        if rawequal(priceSourcesListeners[i], fn) then return true end
    end
    priceSourcesListeners[#priceSourcesListeners + 1] = fn
    return true
end

-- Tell every surface that prices changed. `peerOnly` means none of the player's own did, so the
-- public price table is not told.
function BBB:NotifyPriceSourcesChanged(peerOnly)
    if type(self.OnScanSnapshotChanged) == "function" then
        pcall(self.OnScanSnapshotChanged, self)
    end
    for i = 1, #priceSourcesListeners do pcall(priceSourcesListeners[i]) end
    if peerOnly ~= true then live.api.tell() end
    local shell = self.UI
    if type(shell) == "table" and type(shell.RepaintOpenSection) == "function" then
        pcall(shell.RepaintOpenSection)
    end
end

local function residentStamp(self)
    local ok, key = pcall(dataKey, self)
    local bucket = ok and key ~= nil and priceIndex[key] or nil
    local stamp = type(bucket) == "table" and bucket.downloadTime or nil
    if validSafeInteger(stamp) then return stamp end
    return nil
end

-- Repeat the login steps for the kinds that arrived after login. Returns those it ran, and whether
-- this realm's prices are now newer. `quiet` skips telling the surfaces.
function BBB:LiveResettle(kinds, quiet)
    quiet = quiet == true
    local unpriced = rawequal(live.unpriced, kinds)
    live.unpriced = nil
    local want = {}
    for _, kind in ipairs(kinds) do want[kind] = true end
    local ran = {}
    local function run(name)
        local fn = self[name]
        if type(fn) == "function" then pcall(fn, self) end
    end
    if want.APP_INFO then
        run("ResolveAppInfoPolicy")
        run("ApplyCollectionPolicy")
        run("RecordRealm")
        run("WireVersionGatedCollectors")
        run("SayHelperNotices")
        ran[#ran + 1] = "APP_INFO"
    end
    if want.WORKFLOW_PLAN then
        run("ResolveWorkflowPlans")
        run("CaptureWorkflowPlanReceipts")
        run("TasksViewRefresh")
        ran[#ran + 1] = "WORKFLOW_PLAN"
    end
    local newer = false
    if want.PRICES then
        local before = residentStamp(self)
        run("SettlePrices")
        local after = residentStamp(self)
        newer = after ~= nil and (before == nil or after > before)
        if not quiet then run("NotifyPriceSourcesChanged") end
        ran[#ran + 1] = "PRICES"
    elseif want.APP_INFO then
        -- A revoked market consent clears the player's own scan, so the price surfaces must hear of
        -- a policy too.
        if not quiet then pcall(self.NotifyPriceSourcesChanged, self, unpriced) end
    elseif want.WORKFLOW_PLAN then
        -- The menus show tasks too.
        local shell = self.UI
        if type(shell) == "table" and type(shell.RepaintOpenSection) == "function" then
            pcall(shell.RepaintOpenSection)
        end
    end
    return ran, newer
end

-- Counts and types only, for `/bbb perf` and the tests. Never return a price here: it would skip
-- `currentBucket`.
function BBB:PriceIndexResidency(key)
    local resident, pending = 0, 0
    for _ in pairs(priceIndex) do resident = resident + 1 end
    for _ in pairs(pendingPrices) do pending = pending + 1 end
    local isResident, heldType = false, nil
    if key ~= nil then
        isResident = priceIndex[key] ~= nil
        local held = pendingPrices[key]
        if held ~= nil then heldType = type(held) end
    end
    return isResident, heldType, resident, pending
end

-- ── WoW Forever price variants ──
--   "<variantId>:<minBuyout>:<marketValue>:<numAuctions>:<observedAt>;..." per item, ids ascending,
--   empty for no value. A variant has no confidence, flags or trend: the server has already left
--   out any figure it does not trust.
local VARIANT_FIELDS = { "itemId", "suffixId", "minBuyout", "marketValue", "numAuctions",
    "observedAt" }
columnsOf[VARIANT_FIELDS] = quoteColumns(VARIANT_FIELDS)
local VARIANT_BUYOUT_COL, VARIANT_MARKET_COL, VARIANT_STAMP_COL = 3, 4, 6
local MAX_PRICE_VARIANT = 99999
-- Far more than any item's variants need, so a longer string is broken.
local MAX_VARIANT_TEXT = 32768

local function variantCell(text)
    if text == "" then return nil end
    return tonumber(text)
end

-- False for anything malformed: a broken string prices no variant.
local function decodeVariants(itemId, text)
    if type(text) ~= "string" or text == "" or #text > MAX_VARIANT_TEXT then return false end
    local rows, last, pos = {}, 0, 1
    while true do
        local stop = string.find(text, ";", pos, true)
        local id, buyout, market, auctions, at = text:sub(pos, (stop or #text + 1) - 1)
            :match("^(%d+):(%d*):(%d*):(%d*):(%d*)$")
        id = tonumber(id)
        if not id or id <= last or id > MAX_PRICE_VARIANT then return false end
        last = id
        rows[id] = { itemId, id, variantCell(buyout), variantCell(market),
            variantCell(auctions), variantCell(at) }
        if not stop then return rows end
        pos = stop + 1
    end
end

local function priceVariantId(variant)
    return type(variant) == "number" and variant >= 1 and variant <= MAX_PRICE_VARIANT
        and variant == math.floor(variant)
end

local function decodedVariants(self, bucket, itemId)
    local memo = bucket.variantMemo
    if not memo or not listableItemId(itemId) or bucket.rows[itemId] == nil
        or not continuousDelivery(self, bucket) then
        return false
    end
    local rows = memo[itemId]
    if rows == nil then
        local ok, decoded = pcall(decodeVariants, itemId, bucket.variants[itemId])
        rows = ok and decoded or false
        memo[itemId] = rows
    end
    return rows
end

-- One variant's row, its buyout above zero or nil, and its stamp. Nil when it has neither buyout
-- nor market value, so the base item answers instead.
local function variantReading(self, bucket, itemId, variant)
    local rows = decodedVariants(self, bucket, itemId)
    local row = rows and rows[variant]
    if not row then return nil end
    local buyout = drawableCopper(row[VARIANT_BUYOUT_COL])
    if buyout == 0 then buyout = nil end
    if not buyout and (drawableCopper(row[VARIANT_MARKET_COL]) or 0) == 0 then return nil end
    return row, buyout, observedStamp(self, row[VARIANT_STAMP_COL])
end

-- Whether the player's scan is newer than what the delivery knows of this item's variants. An
-- undated delivery yields.
local function scanVersionsStand(self, bucket, itemId, scanAt)
    if bucket == nil then return true end
    local knownAt = bucket.variants ~= nil and deliveredStamp(self, bucket) or nil
    if knownAt == nil then
        local _, verdictAt, withheld = deliveredReading(self, bucket, itemId)
        knownAt = withheld and verdictAt or nil
    end
    return knownAt == nil or (type(scanAt) == "number" and scanAt > knownAt)
end

-- Unit price and auction count from the player's own scan.
local function scanVersionReading(self, bucket, itemId, variant)
    if not priceDeliveryEnabled(self) or type(self.ScanVersionPrice) ~= "function" then return nil end
    local unit, auctions, scanAt = self:ScanVersionPrice(itemId, variant)
    unit = drawableCopper(unit)
    if unit == nil or unit == 0 or not scanVersionsStand(self, bucket, itemId, scanAt) then
        return nil
    end
    return unit, auctions
end

-- Other callers get copies, so nothing outside this file can write into the index.
local OWN_READ = {}
local handedRow, handedFields = {}, {}

local function refilled(into, from)
    for key in pairs(into) do into[key] = nil end
    if type(from) ~= "table" then return from end
    for key, value in pairs(from) do into[key] = value end
    return into
end

local function handedOut(row, fields)
    return refilled(handedRow, row), refilled(handedFields, fields)
end

-- Exact versions carry a usual buyout (a median of daily lows), never an item-wide market value.
if retailBook then
    local fields = { "itemId", "minBuyout", "numAuctions", "usualBuyout" }
    columnsOf[fields] = quoteColumns(fields)
    function retailBook.open(self, bucket, now)
        if not priceDeliveryEnabled(self) or not retailBook.delivery(self, bucket)
            or not bucket.retailVariants then return nil end
        local at, fetched = bucket.retailVariantsAt, bucket.downloadTime
        if not validSafeInteger(at) or not validSafeInteger(fetched)
            or fetched > now + MAX_DELIVERY_LEAD_SECONDS or at > fetched
            or fetched - at > 3 * 3600 or now >= fetched + BBB.HELD_VERDICT_MAX_AGE_SECONDS then
            return nil
        end
        return bucket.retailVariants
    end

    function retailBook.localBook(self)
        if priceDeliveryEnabled(self) and retailBook.scan.open and self:GetGameVersion() == "retail" then
            return retailBook.scan.open()
        end
    end

    -- The delivery may omit individual versions. Only a dated absence of the whole item
    -- answers a listing that has no counterpart in that delivery.
    function retailBook.localStands(self, bucket, id, at)
        if not retailBook.delivery(self, bucket) then return true end
        local _, absentAt, absent = deliveredReading(self, bucket, id)
        if not absent or not absentAt then return true end
        return at and at > absentAt, absentAt
    end

    function retailBook.row(self, itemId, key, own, bucket, now)
        if not itemId or BBB.RetailVariantItemId(key) ~= itemId then return nil end
        local map = retailBook.open(self, bucket, now)
        local unit, usual, auctions, stamp = retailBook.read(map and rawget(map, key), bucket, now)
        local at = stamp and observedStamp(self, stamp, now)
        local ends = stamp and math.min(bucket.expiresAt, stamp + BBB.HELD_VERDICT_MAX_AGE_SECONDS)
        local chunks, scanAt, scanEnds = retailBook.localBook(self)
        local scanOpen, fromScan = chunks ~= nil, false
        if not scanOpen then scanOpen, scanEnds = scanSourceState(self) end
        local stands, absentAt
        if not unit or (chunks and scanAt > at) then
            stands, absentAt = retailBook.localStands(self, bucket, itemId, scanAt)
        end
        if chunks and stands then
            local low, count = retailBook.scan.price(chunks, key)
            if low then unit, auctions, fromScan = low, count, true end
        end
        if not bucket and not scanOpen then return nil end
        local row = unit and { itemId, unit, auctions, usual } or nil
        local names = fields
        if own ~= OWN_READ then row, names = handedOut(row, fields) end
        return row, names, ends or (bucket and bucket.expiresAt), bucket and bucket.downloadTime,
            at, unit, fromScan, scanAt, scanEnds, bucket ~= nil, scanOpen, at, false, false, false, nil,
            nil, false, nil, unit, fromScan, unit ~= nil, nil, nil, fromScan and auctions or nil,
            nil, nil, not unit and absentAt or nil
    end

    function BBB.GetRetailVariantPrice(key)
        key = BBB.PlainValue(key)
        local id = BBB.RetailVariantItemId(key)
        if not id then return nil end
        local quote = BBB:ItemPriceQuote(id, nil, key)
        if not quote or not quote.variantExact or not quote.buyout then return nil end
        return quote.buyout, quote.asOf, quote.usualBuyout, quote.auctions
    end

    -- Only listing views need this index. No reference to it escapes the bridge.
    function retailBook.lists(self, bucket, now)
        local map = retailBook.open(self, bucket, now)
        if not map then return nil end
        if not bucket.retailKeys then
            bucket.retailKeys, bucket.retailDates = retailBook.index(map, bucket)
        end
        return bucket.retailKeys, bucket.retailDates
    end

    function BBB:RetailVariantItemIds(into)
        if type(into) ~= "table" then return 0 end
        emptied(into)
        local bucket, now = currentBucket(self)
        local byItem = retailBook.lists(self, bucket, now)
        local chunks, at = retailBook.localBook(self)
        local scanned = chunks and retailBook.scan.lists(chunks)
        if byItem then
            for id, list in pairs(byItem) do
                if now < list.latest + BBB.HELD_VERDICT_MAX_AGE_SECONDS then into[#into + 1] = id end
            end
        end
        if scanned then
            for id in pairs(scanned) do
                local list = byItem and byItem[id]
                if (not list or now >= list.latest + BBB.HELD_VERDICT_MAX_AGE_SECONDS)
                    and retailBook.localStands(self, bucket, id, at) then
                    into[#into + 1] = id
                end
            end
        end
        table.sort(into)
        return #into
    end

    function BBB:RetailVariantKeys(itemId, into)
        if type(into) ~= "table" then return 0 end
        emptied(into)
        if not validSafeInteger(itemId) then return 0 end
        local bucket, now = currentBucket(self)
        local byItem = retailBook.lists(self, bucket, now)
        local list = byItem and byItem[itemId]
        if list then
            for key, stamp in pairs(list.keys) do
                if now < stamp + BBB.HELD_VERDICT_MAX_AGE_SECONDS then into[#into + 1] = key end
            end
        end
        local chunks, at = retailBook.localBook(self)
        if chunks and retailBook.localStands(self, bucket, itemId, at) then
            local scanned = retailBook.scan.lists(chunks)[itemId]
            if scanned then
                for _, key in ipairs(scanned) do
                    local stamp = list and list.keys[key]
                    if not stamp or now >= stamp + BBB.HELD_VERDICT_MAX_AGE_SECONDS then
                        into[#into + 1] = key
                    end
                end
            end
        end
        table.sort(into)
        return #into
    end

    function BBB:RetailSoldTiersHeld()
        local bucket = currentBucket(self)
        return retailBook.delivery(self, bucket) and bucket.fieldCol.soldPerDayTier ~= nil
    end
end

-- Every source's answer for one item. Draw `buyout`: it is the chosen price, and the row's own may
-- not be. `ownBuyout` leaves shared scans out, for money decisions. `downloadTime` and `observedAt`
-- come from the file unchecked. With no row the stamps still come back, since "no prices" differs
-- from "not listed". A `variant` the delivery prices answers from its own row alone, else from the
-- player's newer scan, else as the base item. The returned row and fields are refilled by the next
-- call.
function BBB:GetPriceRow(itemId, variant, own)
    local bucket, now, deliveredContinuous = currentBucket(self)
    if retailBook and type(variant) == "string" then
        return retailBook.row(self, itemId, variant, own, bucket, now)
    end
    local scanBuyout, scanAt, scanEndsAt, scanOpen, scanContinuous, scanLevel, scanGood,
        scanUnits = scanSource(self, itemId)
    local peerBuyout, peerAt, peerEndsAt, peerOpen, peerFrom = peerSource(self, itemId)
    peerOpen = peerOpen == true
    local unpriceable = UNPRICEABLE_ITEM_IDS[itemId] == true
    if unpriceable then scanBuyout, peerBuyout, scanLevel = nil, nil, nil end
    if scanOpen and not unpriceable and priceVariantId(variant)
        and not (bucket and variantReading(self, bucket, itemId, variant)) then
        local unit, auctions = scanVersionReading(self, bucket, itemId, variant)
        if unit then
            return nil, nil, nil, bucket and bucket.downloadTime or nil,
                bucket and bucket.observedAt or nil, unit, true, scanAt, scanEndsAt,
                bucket ~= nil, true, nil, bucket ~= nil and continuousDelivery(self, bucket),
                scanContinuous and true or false, false, peerAt, peerEndsAt, peerOpen, peerFrom,
                unit, true, true, nil, nil, auctions
        end
    end
    if not bucket then
        if not scanOpen and not peerOpen then return nil end
        local buyout, fromScan, fromPeer, ownBuyout, ownFromScan = arbitrateWithPeer(self, nil,
            itemId, scanBuyout, scanAt, peerBuyout, peerAt)
        return nil, nil, nil, nil, nil, buyout, fromScan, scanAt, scanEndsAt,
            false, scanOpen and true or false, nil, false, scanContinuous and true or false,
            fromPeer, peerAt, peerEndsAt, peerOpen, peerFrom, ownBuyout, ownFromScan, false,
            scanLevel, nil, nil, scanGood, scanUnits
    end
    if not unpriceable and priceVariantId(variant) then
        local exact, exactBuyout, exactAt = variantReading(self, bucket, itemId, variant)
        if exact then
            local row, fields = exact, VARIANT_FIELDS
            if own ~= OWN_READ then row, fields = handedOut(row, fields) end
            return row, fields, nil, bucket.downloadTime, bucket.observedAt,
                exactBuyout, false, scanAt, scanEndsAt, true, scanOpen and true or false,
                exactAt, true, scanContinuous and true or false, false, peerAt, peerEndsAt,
                peerOpen, peerFrom, exactBuyout, false, true, nil, bucket.packaged == true or nil
        end
    end
    local buyout, fromScan, fromPeer, row = nil, false, false, nil
    local ownBuyout, ownFromScan = nil, false
    local itemObservedAt = nil
    if not unpriceable then
        row = bucket.rows[itemId]
        if scanBuyout == nil and peerBuyout == nil then
            -- A shortcut: `arbitrateWithPeer` answers the same when nothing else has a price.
            buyout = deliveredCopper(bucket, row)
            ownBuyout = buyout
        else
            buyout, fromScan, fromPeer, ownBuyout, ownFromScan = arbitrateWithPeer(self, bucket,
                itemId, scanBuyout, scanAt, peerBuyout, peerAt)
        end
        if deliveredContinuous or (retailBook and retailBook.delivery(self, bucket)) then
            itemObservedAt = deliveredItemStamp(self, bucket, itemId, now)
        end
    end
    local expiresAt = nil
    if not deliveredContinuous then expiresAt = bucket.expiresAt end
    local fields = bucket.fields
    if own ~= OWN_READ then row, fields = handedOut(row, fields) end
    local observedAt = bucket.observedAt
    if bucket.packaged and not deliveredContinuous and row then
        itemObservedAt = deliveredItemStamp(self, bucket, itemId, now)
        observedAt = itemObservedAt
    end
    return row, fields, expiresAt, bucket.downloadTime,
        observedAt, buyout, fromScan, scanAt, scanEndsAt, true,
        scanOpen and true or false, itemObservedAt, deliveredContinuous,
        scanContinuous and true or false, fromPeer, peerAt, peerEndsAt, peerOpen, peerFrom,
        ownBuyout, ownFromScan, false, scanLevel, bucket.packaged == true or nil, nil, scanGood,
        scanUnits
end

-- "<variantId>:<buyout>:<seenAt>;..." per item, ids ascending: the last price seen for a variant
-- not listed now. It may raise the vendor warning, never clear it, and no value or decision may
-- read it.
local function decodeVariantsLastSeen(text)
    if type(text) ~= "string" or text == "" or #text > MAX_VARIANT_TEXT then return false end
    local rows, last, pos = {}, 0, 1
    while true do
        local stop = string.find(text, ";", pos, true)
        local id, buyout, at = text:sub(pos, (stop or #text + 1) - 1)
            :match("^(%d+):(%d+):(%d+)$")
        id = tonumber(id)
        if not id or id <= last or id > MAX_PRICE_VARIANT then return false end
        last = id
        rows[id] = { tonumber(buyout), tonumber(at) }
        if not stop then return rows end
        pos = stop + 1
    end
end

-- The third result is true where the variant has a price of its own.
local function deliveredLastSeen(self, bucket, itemId, variant)
    if bucket == nil then return nil end
    local memo = bucket.lastSeenMemo
    if bucket.rows[itemId] == nil or not continuousDelivery(self, bucket) then return nil end
    if variantReading(self, bucket, itemId, variant) then return nil, nil, true end
    if not memo then return nil end
    local rows = memo[itemId]
    if rows == nil then
        local ok, decoded = pcall(decodeVariantsLastSeen, bucket.variantsLastSeen[itemId])
        rows = ok and decoded or false
        memo[itemId] = rows
    end
    local entry = rows and rows[variant]
    if not entry then return nil end
    return entry[1], entry[2]
end

--- The last price seen for an item or variant that is not listed now, when, and whether the
--- player's own scan saw it. Nil when it has a current price. For display only; it may raise the
--- vendor warning, never clear it.
function BBB:PriceVariantLastSeen(itemId, variant)
    if retailBook and type(variant) == "string" then
        if not priceDeliveryEnabled(self) or not retailBook.scan.lastSeen or self:GetGameVersion() ~= "retail"
            or not itemId or BBB.RetailVariantItemId(variant) ~= itemId then return nil end
        local quote = self:ItemPriceQuote(itemId, nil, variant)
        if quote and quote.buyout then return nil end
        return retailBook.scan.lastSeen(variant)
    end
    if not listableItemId(itemId) or not priceDeliveryEnabled(self)
        or (variant ~= nil and not priceVariantId(variant)) then
        return nil
    end
    if retailBook and not variant then
        local quote = self:ItemPriceQuote(itemId)
        if quote and quote.lastSeen and not quote.buyout then
            return quote.lastSeen, quote.rowAsOf, false
        end
    end
    local seen, seenAt, exact, own = nil, nil, false, nil
    if variant ~= nil then
        local ok, bucket = pcall(currentBucket, self)
        bucket = ok and type(bucket) == "table" and bucket or nil
        seen, seenAt, exact = deliveredLastSeen(self, bucket, itemId, variant)
        exact = exact or scanVersionReading(self, bucket, itemId, variant) ~= nil
    end
    if exact then return nil end
    if seen == nil and type(self.ScanLastSeen) == "function" then
        local ok
        ok, seen, seenAt = pcall(self.ScanLastSeen, self, itemId, variant)
        if not ok then return nil end
        own = true
    end
    local copper = drawableCopper(seen)
    if not copper or copper < 1 then return nil end
    local at = observedStamp(self, seenAt)
    if not at then return nil end
    return copper, at, own
end

--- Fill `into` with the variants of one item that have a price, ascending, and return how many.
function BBB:PriceVariantIds(itemId, into)
    if type(into) ~= "table" then return 0 end
    local n = 0
    local ok, bucket = pcall(currentBucket, self)
    bucket = ok and type(bucket) == "table" and bucket or nil
    local rows = bucket and decodedVariants(self, bucket, itemId)
    if rows then
        for id in pairs(rows) do
            if variantReading(self, bucket, itemId, id) then
                n = n + 1
                into[n] = id
            end
        end
    end
    if type(self.ScanVersionIds) == "function" and priceDeliveryEnabled(self)
        and listableItemId(itemId) then
        local okOwn, last, scanAt = pcall(self.ScanVersionIds, self, itemId, into, n)
        if not okOwn or last <= n or not scanVersionsStand(self, bucket, itemId, scanAt) then
            last = n
        end
        for i = n + 1, last do
            local id = into[i]
            if not (rows and variantReading(self, bucket, itemId, id)) then
                n = n + 1
                into[n] = id
            end
        end
    end
    for i = #into, n + 1, -1 do into[i] = nil end
    if n > 1 then table.sort(into) end
    return n
end

--- For a walk over every item for sale, which would otherwise keep them all decoded.
function BBB:ReleaseVersionPrices(itemId)
    local ok, bucket = pcall(currentBucket, self)
    local memo = ok and type(bucket) == "table" and bucket.variantMemo
    if memo and listableItemId(itemId) then memo[itemId] = nil end
end

-- 18262 is 2020-01-01: no WoW Forever history is older, and every client's `date()` can show the
-- days it leads to. The last day must also have ended before the delivery was fetched.
local function lineEndCarried(bucket)
    local endDay, fetched = bucket.marketByDayEnd, bucket.downloadTime
    return validSafeInteger(endDay) and validSafeInteger(fetched) and endDay >= 18262
        and endDay < math.floor(fetched / 86400)
end

--- Market value for each of 14 UTC days, oldest first, nil for a day without one, and the day
--- number of the last. For display only; nothing may decide by it.
function BBB:PriceMarketByDay(itemId, into)
    if type(into) == "table" then emptied(into) end
    if not listableItemId(itemId) then return nil end
    local ok, bucket = pcall(currentBucket, self)
    if not ok or type(bucket) ~= "table" or bucket.rows[itemId] == nil
        or not (continuousDelivery(self, bucket) or (retailBook and retailBook.delivery(self, bucket))) then
        return nil
    end
    local lines, endDay = bucket.marketByDay, bucket.marketByDayEnd
    local text = type(lines) == "table" and rawget(lines, itemId) or nil
    -- Fourteen cells of digits need at most 237 characters.
    if type(text) ~= "string" or #text > 237 or string.find(text, "[^%d,]")
        or not lineEndCarried(bucket) then
        return nil
    end
    local series = type(into) == "table" and into or {}
    local day, present, pos = 0, 0, 1
    repeat
        local stop = string.find(text, ",", pos, true)
        local cell = string.sub(text, pos, (stop or #text + 1) - 1)
        day = day + 1
        if day > 14 then return emptied(series) end
        if cell ~= "" then
            -- The desktop app never writes a leading zero.
            local copper = string.byte(cell, 1) ~= 48 and tonumber(cell) or nil
            if not copper or copper > MAX_COPPER then return emptied(series) end
            series[day] = copper
            present = present + 1
        end
        pos = (stop or #text) + 1
    until not stop
    if day ~= 14 or present < 3 then return emptied(series) end
    return series, endDay
end

function BBB:PriceMarketByDayHeld()
    local ok, bucket = pcall(currentBucket, self)
    if not ok or type(bucket) ~= "table"
        or not (continuousDelivery(self, bucket) or (retailBook and retailBook.delivery(self, bucket))) then
        return false
    end
    local lines = bucket.marketByDay
    return type(lines) == "table" and next(lines) ~= nil and lineEndCarried(bucket) or false
end

-- An offered scan has to be newer than this (PeerPrices.lua); the request never states it. Nil for
-- the packaged price file, whose newest row would rule out every scan a guildmate holds.
function BBB:DeliveredObservedAt()
    local bucket = currentBucket(self)
    if not bucket or bucket.packaged then return nil end
    return deliveredStamp(self, bucket)
end

function BBB:PackagedPricesOpen()
    local ok, bucket = pcall(currentBucket, self)
    if not ok or type(bucket) ~= "table" or bucket.packaged ~= true then return false end
    return true, deliveredStamp(self, bucket)
end

--- Only the first call during the requested load counts. WoW Forever hands in a region of
--- faction houses (v1). Retail hands in shared goods or one connected realm (v2).
function BBB:HoldPriceSnapshot(snapshot)
    local region = packagedPrices.receiving
    if region == nil or packagedPrices.held ~= nil then return end
    packagedPrices.held = false
    if type(snapshot) ~= "table" or snapshot.region ~= region
        or not validSafeInteger(snapshot.builtAt) then return end
    if packagedPrices.expectedHouse ~= nil then
        if snapshot.v == 2 and snapshot.house == packagedPrices.expectedHouse
            and type(snapshot.realms) == "table" and type(snapshot.data) == "table" then
            packagedPrices.held = snapshot
        end
    elseif snapshot.v == 1 and type(snapshot.worlds) == "table"
        and type(snapshot.houses) == "table" then
        packagedPrices.held = snapshot
    end
end

function BBB:OnPackagedPricesCombatEnded()
    if not packagedPrices.fight then return end
    packagedPrices.fight = false
    packagedPrices.settle(self, sessionDataKey or primeDataKey(self))
end

function BBB:SalesEstimatesHeld()
    local ok, bucket = pcall(currentBucket, self)
    if not ok or type(bucket) ~= "table" or type(bucket.fieldCol) ~= "table" then return false end
    return bucket.fieldCol.soldPerDay ~= nil
end

function BBB:PriceChangesHeld()
    local ok, bucket = pcall(currentBucket, self)
    local col = ok and type(bucket) == "table" and bucket.fieldCol
    return type(col) == "table" and (col.trend1d or col.trend3d or col.trend7d) ~= nil
end

-- The delivery held, the item's row in it and, on WoW Forever, that row's `valueFlags`: nil where it has no such
-- column, 0 where the cell says nothing.
local function flagsHeld(self, itemId)
    local ok, bucket = pcall(currentBucket, self)
    if not ok or type(bucket) ~= "table" then return nil end
    local row, column = bucket.rows[itemId], bucket.fieldCol.valueFlags
    if column == nil or not continuousDelivery(self, bucket) then return bucket, row, nil end
    local flags = row and row[column]
    if type(flags) ~= "number" or flags < 0 or flags >= 2 ^ 31 or flags ~= math.floor(flags) then flags = 0 end
    return bucket, row, flags
end

-- Whether a row states a sale or an earlier price. The high end of an estimate may stand with no sale behind it.
local function hasPast(row, trend)
    for name, column in pairs(trend) do
        local cell = row[column]
        if name ~= "soldPerDayHigh" and name ~= "soldPerDayTier" and type(cell) == "number" and cell > 0 then
            return true
        end
    end
    return false
end

-- Whether any row does. Sales the website could not read come as empty columns, which say nothing of any one item.
local function anyPast(bucket, columns)
    if columns.past == nil then
        columns.past = false
        for _, row in pairs(columns.trend and bucket.rows or {}) do
            columns.past = hasPast(row, columns.trend)
            if columns.past then break end
        end
    end
    return columns.past
end

--- Whether the delivery held knows no sale and no earlier price of the item, so that listings alone, which one
--- seller can make, say what it is worth. False where nothing in the delivery would say so.
function BBB:ItemWithoutHistory(itemId)
    local bucket, row, flags = flagsHeld(self, itemId)
    if bucket == nil then return false end
    -- Bit 2: this house priced it on no other day. Where the delivery has the flag, nothing else is asked.
    if flags ~= nil then return row == nil or math.floor(flags / 2) % 2 == 1 end
    local columns = columnsOf[bucket.fields] or quoteColumns(bucket.fields)
    if not anyPast(bucket, columns) then return false end
    return row == nil or not hasPast(row, columns.trend)
end

--- Whether the item's delivered price is far from its house's own level or from the other houses' (bits 8 and 16;
--- WoW Forever).
function BBB:PriceDisputed(itemId)
    local _, _, flags = flagsHeld(self, itemId)
    return flags ~= nil and math.floor(flags / 8) % 4 ~= 0
end

function BBB:PriceVariantsHeld()
    local ok, bucket = pcall(currentBucket, self)
    local held = ok and type(bucket) == "table" and bucket.variants
    if type(held) == "table" and next(held) ~= nil then return true end
    if type(self.ScanVersionsHeld) ~= "function" or not priceDeliveryEnabled(self) then return false end
    local okOwn, own = pcall(self.ScanVersionsHeld, self)
    return okOwn and own == true
end

function BBB:PriceWindowExpiresAt()
    local bucket = currentBucket(self)
    if not bucket then return nil end
    if continuousDelivery(self, bucket) then return nil end
    return bucket.expiresAt
end

-- Shown as days and hours from one day up, else hours and minutes.
local function remainingText(self, endsAt)
    local now = self:ServerNow()
    if type(now) ~= "number" then return nil end
    local minutes = math.ceil((endsAt - now) / 60)
    if minutes < 1 then minutes = 1 end
    local hours, rest = math.floor(minutes / 60), minutes % 60
    local unit = BBB.DurationUnitText
    if hours >= 24 then
        local days, hoursLeft = math.floor(hours / 24), hours % 24
        if hoursLeft == 0 then return unit("day", days) end
        return unit("day", days) .. " " .. unit("hour", hoursLeft)
    end
    if hours == 0 then return unit("minute", rest) end
    if rest == 0 then return unit("hour", hours) end
    return unit("hour", hours) .. " " .. unit("minute", rest)
end

-- The time left, whether the window holds rows, and whether the delivery is continuous (which has
-- no time left to show). At least one minute: "0 m" would read as expired.
function BBB:PriceWindowText()
    local bucket = currentBucket(self)
    if not bucket then return nil end
    if continuousDelivery(self, bucket) then
        return nil, next(bucket.rows) ~= nil, true
    end
    local text = remainingText(self, bucket.expiresAt)
    if not text then return nil end
    return text, next(bucket.rows) ~= nil
end

function BBB:ScanPriceWindowText()
    local open, endsAt, continuous = scanSourceState(self)
    if not open then return nil end
    if continuous then return nil, true, true end
    if not endsAt then return nil end
    return remainingText(self, endsAt), false
end

-- The next moment a drawn price can go stale: the earliest deadline of any open source, or nil;
-- whether that is because a source never expires; whether any source is open; and, beside a
-- deadline, whether ages must keep counting until then, as those of WoW Forever's deliveries and
-- own scans do.
function BBB:PriceSurfaceExpiresAt()
    local delivered = self:PriceWindowExpiresAt()
    local bucket
    if delivered == nil then
        bucket = currentBucket(self)
        if type(bucket) == "table" and bucket.packaged == true then
            delivered = packagedPrices.ceiling(packagedPrices.builtAt)
        end
    end
    if retailBook and delivered then
        local held, now = currentBucket(self)
        local map = retailBook.open(self, held, now)
        local ends = map and retailBook.deadline(map, held, now)
        if ends then delivered = math.min(delivered, ends) end
    end
    local scanOpen, scanned, scanContinuous = scanSourceState(self)
    if retailBook and scanOpen then
        local _, _, ends = retailBook.localBook(self)
        if ends then scanned = math.min(scanned or ends, ends) end
    end
    local _, _, peerEnds, peerOpen = peerSource(self, nil)
    local openEnded = continuousDelivery(self, bucket) or (scanOpen and scanContinuous)
    openEnded = openEnded and true or false
    local earliest = delivered
    if scanned and (earliest == nil or scanned < earliest) then earliest = scanned end
    if peerEnds and (earliest == nil or peerEnds < earliest) then earliest = peerEnds end
    if earliest then return earliest, false, true, openEnded end

    -- Nil and false can mean a deadline that could not be read, so the bag line keeps polling; nil
    -- and true needs no poll.
    return nil, openEnded, bucket ~= nil or scanOpen or peerOpen == true
end

-- When an age that stands for all a price source prices next reads differently (BBB:ScanAgeChangesAt): the
-- delivery's, the player's own scan's or a guildmate's.
function BBB:PriceAgesTurnAt()
    local _, sharedAt = peerSource(self, nil)
    local scanAt = type(self.LastScanSavedAt) == "function" and self:LastScanSavedAt()
    local soonest = nil
    for _, at in ipairs({ self:DeliveredObservedAt() or false, scanAt or false, sharedAt or false }) do
        local turn = at and self:ScanAgeChangesAt(at) or nil
        if turn and (soonest == nil or turn < soonest) then soonest = turn end
    end
    return soonest
end

-- ── Prices for the in-game menus ──
--   Built on `GetPriceRow`, so the menus follow the same rules as the tooltip. Which items a file
--   may price is fixed in tests/support/price_fence.lua.

-- Zero counts as no price.
local function marketCopper(cell)
    local copper = drawableCopper(cell)
    if copper and copper > 0 then return copper end
    return nil
end

-- Copper. The delivery flags a listing priced above what a vendor's price makes plausible; that
-- bound is never lower than these, at confidence 1 and 0.
local SOFT_BOUND_FLOOR, HARD_BOUND_FLOOR = 10000, 2000
-- From this many auctions the delivery trusts the count alone.
local WHOLE_MARKET_LISTINGS = 5

-- What a WoW Forever row says against its own figures. Bit 4: a listing is above the vendor bound;
-- `boundFloor` is the least that bound can be. Bits 8 and 16: the price is far from this house's
-- recent level or the other houses'.
local function rowVerdict(confidence, flags, auctions)
    if type(flags) ~= "number" or flags < 0 or flags >= 2 ^ 31 or flags ~= math.floor(flags) then
        return nil, false
    end
    local above = math.floor(flags / 4) % 2 == 1
    if confidence == 0 then return above and HARD_BOUND_FLOOR or nil, false end
    if confidence ~= 1 then return nil, false end
    local disagrees = math.floor(flags / 8) % 4 ~= 0
    if above and not disagrees and type(auctions) == "number"
        and auctions >= WHOLE_MARKET_LISTINGS then
        above = false
    end
    return above and SOFT_BOUND_FLOOR or nil, disagrees
end

-- Whether `buyout` may not value the item: it may be the listing above the bound, or it is the
-- price in dispute. `dispute` is "listed" while the disputed row is still listed and "gone" once it
-- is not; `listing` is that row's own buyout.
local function buyoutUnsupported(buyout, market, boundFloor, dispute, listing)
    if not buyout then return false end
    if boundFloor and buyout > boundFloor then return true end
    if dispute == "listed" then
        if market then return buyout > market end
        return not (listing and buyout < listing)
    end
    return dispute == "gone" and market ~= nil and buyout >= market
end

-- Zero is a count.
local function auctionCount(cell)
    if type(cell) == "number" and cell >= 0 and cell < 2 ^ 31 and cell == math.floor(cell) then
        return cell
    end
    return nil
end

local function marketUnsupported(market, boundFloor, disagrees, notListed)
    return market ~= nil and ((disagrees and notListed)
        or (boundFloor ~= nil and market > boundFloor)) or false
end

-- The delivery's highest confidence.
local TOP_CONFIDENCE = 3

-- WoW Forever only, and never weapons or armor: their cheapest listing can be the honest price
-- while the others ask too much.
local function levelJudged(self, itemId)
    local okVersion, version = pcall(self.GetGameVersion, self)
    if not okVersion or version ~= "forever" or type(self.ItemVersionKind) ~= "function" then
        return false
    end
    local okKind, kind = pcall(self.ItemVersionKind, self, itemId)
    return okKind and kind == "item"
end

-- Whether the row's own buyout is far below its market value: a bargain to buy, not what the item
-- is worth. Judged only where the row has the top confidence, no flag against it and enough
-- auctions.
local function farUnder(self, itemId, quote, buyout, confidence, flags)
    local market, auctions = quote.market, quote.auctions
    if not buyout or not market or quote.marketUnsupported or quote.variantExact
        or confidence ~= TOP_CONFIDENCE or type(flags) ~= "number" or flags < 0
        or flags >= 2 ^ 31 or flags ~= math.floor(flags) or math.floor(flags / 4) % 8 ~= 0 then
        return false
    end
    local percent = BBB.StoredBound(BBB.PRICE_LOW_OUTLIER_PERCENT, 20)
    if not auctions or auctions < BBB.StoredBound(BBB.PRICE_LOW_OUTLIER_MIN_LISTINGS, 10)
        or percent <= 0 or percent > 100 then
        return false
    end
    local bound = math.floor(market * percent / 100)
    if bound <= 0 or buyout >= bound then return false end
    return levelJudged(self, itemId)
end

-- The same for the player's scan, against that scan's own level. The level comes back only where
-- the delivered row's verdict would accept it as a price.
local function sweepFarUnder(self, itemId, quote, buyout, level, boundFloor, dispute, listing)
    if not buyout or type(level) ~= "number" or quote.variantExact then return false, nil end
    local percent = BBB.StoredBound(BBB.PRICE_LOW_OUTLIER_PERCENT, 20)
    if percent <= 0 or percent > 100 then return false, nil end
    local bound = math.floor(level * percent / 100)
    if bound <= 0 or buyout >= bound or not levelJudged(self, itemId) then return false, nil end
    if buyoutUnsupported(level, quote.market, boundFloor, dispute, listing) then
        return true, nil
    end
    return true, level
end

local function quoteStamp(stamp)
    if validExpiry(stamp) then return stamp end
    return nil
end

local function pastQuoteStamp(self, stamp)
    stamp = quoteStamp(stamp)
    if not stamp then return nil end
    local now = self:ServerNow()
    if type(now) ~= "number" or now ~= now or stamp > now then return nil end
    return stamp
end

-- When an undated delivery was fetched; nil where the prices have a date of their own.
function BBB:DeliveredFetchedAt()
    local bucket = currentBucket(self)
    if not bucket or continuousDelivery(self, bucket) then return nil end
    if pastQuoteStamp(self, bucket.observedAt) then return nil end
    return pastQuoteStamp(self, bucket.downloadTime)
end

--- When the newest price held for this realm was read, from any source.
function BBB:NewestPriceAt()
    local newest = nil
    local function consider(at)
        if validExpiry(at) and (newest == nil or at > newest) then newest = at end
    end
    local bucket = currentBucket(self)
    if bucket ~= nil and next(bucket.rows) ~= nil then
        consider(deliveredStamp(self, bucket) or pastQuoteStamp(self, bucket.downloadTime))
    end
    local _, scanAt, _, scanOpen = scanSource(self, nil)
    if scanOpen then consider(scanAt) end
    local _, peerAt = openPeer(self)
    consider(peerAt)
    return newest
end

-- Never `downloadTime`: it says when the prices were fetched, not when they were seen.
local function deliveredQuoteStamp(self, continuous, itemObservedAt, observedAt)
    if continuous then return quoteStamp(itemObservedAt) end
    return pastQuoteStamp(self, itemObservedAt) or pastQuoteStamp(self, observedAt)
end

--- One item's price for the menus, or nil exactly when no source is open.
--- - own*: the same answers without another player's scan, for anything that moves money
--- - *Unsupported, *FarUnder: shown, but must not value the item; `ItemUnitValue` applies this
--- - market is always the delivery's; lastSeen, soldPerDay* and trend* are display only
--- - confidence: a WoW Forever row's, 0 (no figure, or none stated) to 3 (a whole market)
--- - ownLevel, ownUnits: the player's own scan's level of a good, false where its min buyout is not
---   well under it, and the units that are (BBB:ScanLevelsRead)
function BBB:ItemPriceQuote(itemId, into, variant)
    if not priceDeliveryEnabled(self) then return nil end
    if type(self.GetPriceRow) ~= "function" then return nil end
    local row, fields, _, downloadTime, observedAt, buyout, fromScan, scanAt, _,
        deliveredOpen, scanOpen, itemObservedAt, deliveredContinuous, scanContinuous,
        fromPeer, peerAt, _, peerOpen, peerFrom, ownBuyout, ownFromScan, variantExact,
        scanLevel, packaged, scanAuctions, scanGood, scanUnits, retailAbsentAt =
            self:GetPriceRow(itemId, variant, OWN_READ)
    if not (deliveredOpen or scanOpen or peerOpen) then return nil end
    if type(buyout) ~= "number" or buyout ~= buyout or buyout <= 0 then buyout = nil end
    local kind = deliveredContinuous and "continuous" or "delivered"
    local deliveredAt = deliveredQuoteStamp(self, deliveredContinuous, itemObservedAt, observedAt)
    local columns, confidence, flags, market, auctions = nil, nil, nil, nil, nil
    local rowSource, rowAsOf, notListed = nil, nil, false
    local boundFloor, disagrees, sure = nil, false, nil
    if type(row) == "table" and type(fields) == "table" then
        columns = columnsOf[fields] or quoteColumns(fields)
        confidence = columns.confidence and row[columns.confidence]
        flags = columns.valueFlags and row[columns.valueFlags]
        market = columns.marketValue and marketCopper(row[columns.marketValue]) or nil
        rowSource, rowAsOf = kind, deliveredAt
        auctions = auctionCount(columns.numAuctions and row[columns.numAuctions])
        if deliveredContinuous then
            notListed = notListedFlags(flags) or false
            boundFloor, disagrees = rowVerdict(confidence, flags, auctions)
            sure = columns.confidence and (auctionCount(confidence) or 0) or nil
        elseif retailBook and not packaged and itemObservedAt and notListedFlags(flags) then
            notListed = not buyout
            market = nil
        end
    end
    local source, asOf, scanLeads, peerLeads = nil, nil, false, false
    local ownFigure, ownScan, ownSource, ownAsOf = nil, false, nil, nil
    if buyout and fromPeer then
        peerLeads, source, asOf = true, "peer", quoteStamp(peerAt)
        if type(ownBuyout) == "number" and ownBuyout > 0 then ownFigure = ownBuyout end
        if ownFigure and ownFromScan then
            ownScan, ownSource, ownAsOf = true, scanContinuous and "continuous" or "scan",
                quoteStamp(scanAt)
        elseif ownFigure or market then
            ownSource, ownAsOf = kind, deliveredAt
        end
    else
        if buyout and fromScan then
            scanLeads, source, asOf = true, scanContinuous and "continuous" or "scan",
                quoteStamp(scanAt)
        elseif buyout or market then
            source, asOf = kind, deliveredAt
        end
        ownFigure, ownScan, ownSource, ownAsOf = buyout, scanLeads, source, asOf
    end
    local quote = into
    if type(quote) == "table" then
        quote.deliveredOpen = deliveredOpen and true or false
        quote.scanOpen = scanOpen and true or false
        quote.peerOpen = peerOpen and true or false
        quote.fromScan, quote.fromPeer = scanLeads, peerLeads
        quote.buyout, quote.market = buyout, market
        quote.marketSource, quote.marketAsOf = market and kind, market and deliveredAt
        quote.fetchedAt, quote.source, quote.asOf, quote.peerFrom = nil, source, asOf, nil
        quote.auctions, quote.rowSource, quote.rowAsOf = auctions, rowSource, rowAsOf
        quote.lastSeen, quote.notListed = nil, notListed
        quote.rowFromScan, quote.confidence = nil, sure
        quote.soldPerDay, quote.soldPerDayLow, quote.soldPerDayHigh = nil, nil, nil
        quote.soldPerDayTier = nil
        quote.trend1d, quote.trend3d, quote.trend7d = nil, nil, nil
        quote.variantExact = variantExact == true
        quote.packaged = nil
        quote.ownBuyout, quote.ownFromScan = ownFigure, ownScan
        quote.ownSource, quote.ownAsOf = ownSource, ownAsOf
        quote.buyoutUnsupported, quote.ownBuyoutUnsupported = false, false
        quote.marketUnsupported = false
        quote.buyoutFarUnder, quote.ownBuyoutFarUnder = false, false
        quote.buyoutLevel, quote.ownBuyoutLevel = nil, nil
        quote.ownLevel, quote.ownUnits = nil, nil
    else
        quote = {
            deliveredOpen = deliveredOpen and true or false,
            scanOpen = scanOpen and true or false,
            peerOpen = peerOpen and true or false,
            fromScan = scanLeads,
            fromPeer = peerLeads,
            buyout = buyout,
            market = market,
            marketSource = market and kind,
            marketAsOf = market and deliveredAt,
            source = source,
            asOf = asOf,
            auctions = auctions,
            rowSource = rowSource,
            rowAsOf = rowAsOf,
            confidence = sure,
            notListed = notListed,
            variantExact = variantExact == true,
            ownBuyout = ownFigure,
            ownFromScan = ownScan,
            ownSource = ownSource,
            ownAsOf = ownAsOf,
            buyoutUnsupported = false,
            ownBuyoutUnsupported = false,
            marketUnsupported = false,
            buyoutFarUnder = false,
            ownBuyoutFarUnder = false,
        }
    end
    quote.retailAbsentAt = retailAbsentAt
    quote.usualBuyout = variantExact and columns and columns.usualBuyout
        and marketCopper(row[columns.usualBuyout]) or nil
    quote.usualAsOf = quote.usualBuyout and deliveredAt or nil
    if packaged == true then quote.packaged = true end
    if peerLeads and peerFrom ~= nil then quote.peerFrom = peerFrom end
    if columns and columns.trend then
        for name, column in pairs(columns.trend) do
            local cell = row[column]
            if type(cell) == "number" then quote[name] = cell end
        end
    end
    if deliveredOpen and not deliveredContinuous and not deliveredAt then
        local fetchedAt = pastQuoteStamp(self, downloadTime)
        if fetchedAt then quote.fetchedAt = fetchedAt end
    end
    if quote.fromScan and variantExact then
        quote.auctions = auctionCount(scanAuctions)
        quote.rowSource, quote.rowAsOf, quote.rowFromScan = quote.source, quote.asOf, true
    end
    -- How a disputed row weighs on its own buyout, and on a newer one from a scan.
    local rowDispute, newerDispute, listing = nil, nil, nil
    if disagrees then
        rowDispute = not notListed and "listed" or nil
        newerDispute = notListed and "gone" or "listed"
        listing = columns.minBuyout and marketCopper(row[columns.minBuyout]) or nil
    end
    -- A scan newer than the price file replaces the listings that file judged, so only its
    -- confidence-0 bound still holds.
    local scanFloor, scanDispute = boundFloor, newerDispute
    if packaged and (itemObservedAt == nil
        or (quoteStamp(scanAt) ~= nil and scanAt > itemObservedAt)) then
        scanFloor, scanDispute = confidence == 0 and boundFloor or nil, nil
    end
    if quote.ownFromScan then
        quote.ownLevel, quote.ownUnits = scanGood, scanUnits
        if scanGood and buyoutUnsupported(scanGood, quote.market, scanFloor, scanDispute, listing) then
            quote.ownLevel, quote.ownUnits = false, nil
        end
    end
    if boundFloor or disagrees then
        quote.marketUnsupported = marketUnsupported(market, boundFloor, disagrees, notListed)
        local floor, dispute = boundFloor, rowDispute
        if scanLeads then
            floor, dispute = scanFloor, scanDispute
        elseif peerLeads then
            dispute = newerDispute
        end
        quote.buyoutUnsupported = buyoutUnsupported(buyout, market, floor, dispute, listing)
        floor, dispute = boundFloor, rowDispute
        if ownScan then floor, dispute = scanFloor, scanDispute end
        quote.ownBuyoutUnsupported = buyoutUnsupported(ownFigure, market, floor, dispute, listing)
    end
    -- Each buyout is compared with its own source's level, never another's. A shared scan has none.
    if peerLeads then
        if ownScan then
            quote.ownBuyoutFarUnder, quote.ownBuyoutLevel = sweepFarUnder(self, itemId, quote,
                ownFigure, scanLevel, scanFloor, scanDispute, listing)
        elseif deliveredContinuous then
            quote.ownBuyoutFarUnder = farUnder(self, itemId, quote, ownFigure, confidence, flags)
        end
        -- A shared price at or below a far-under one is the same bargain or a cheaper one. It gets
        -- no level, because the quote names the other player's scan and age.
        if quote.ownBuyoutFarUnder and buyout <= ownFigure then quote.buyoutFarUnder = true end
    elseif scanLeads then
        quote.buyoutFarUnder, quote.buyoutLevel = sweepFarUnder(self, itemId, quote, buyout,
            scanLevel, scanFloor, scanDispute, listing)
        quote.ownBuyoutFarUnder, quote.ownBuyoutLevel = quote.buyoutFarUnder, quote.buyoutLevel
    elseif deliveredContinuous and farUnder(self, itemId, quote, buyout, confidence, flags) then
        quote.buyoutFarUnder, quote.ownBuyoutFarUnder = true, true
    end
    -- Retail carries a last sighting without any current market value or confidence.
    if notListed and not buyout and itemObservedAt and retailBook and not deliveredContinuous then
        local seen = columns.lastSeenBuyout and row[columns.lastSeenBuyout]
        if validSafeInteger(seen) and seen <= MAX_COPPER and validSafeInteger(observedAt)
            and itemObservedAt <= observedAt and auctions == 0 and not fromScan
            and (not columns.minBuyout or not marketCopper(row[columns.minBuyout]))
            and (not columns.marketValue or not marketCopper(row[columns.marketValue])) then
            quote.lastSeen = seen
        end
    elseif notListed and buyout == nil and market and itemObservedAt ~= nil then
        local seen = columns.lastSeenBuyout and drawableCopper(row[columns.lastSeenBuyout])
        if type(confidence) == "number" and confidence > 0 and seen and seen >= 1 then
            quote.lastSeen = seen
        end
    end
    return quote
end

--- The quote without other players' scans, for anything that moves money. `held` is a quote already
--- read for this item, to save a second read.
function BBB:OwnItemPriceQuote(itemId, variant, held)
    local quote = held
    if quote == nil then quote = self:ItemPriceQuote(itemId, nil, variant) end
    if type(quote) ~= "table" or not quote.fromPeer then return quote end
    local own = {}
    for key, value in pairs(quote) do own[key] = value end
    local buyout = tonumber(quote.ownBuyout)
    own.buyout = (buyout ~= nil and buyout > 0) and buyout or nil
    own.fromScan = own.buyout ~= nil and quote.ownFromScan == true
    own.source, own.asOf = quote.ownSource, quote.ownAsOf
    own.fromPeer, own.peerFrom, own.peerLed = false, nil, true
    own.buyoutUnsupported = quote.ownBuyoutUnsupported == true
    own.buyoutFarUnder = quote.ownBuyoutFarUnder == true
    own.buyoutLevel = quote.ownBuyoutLevel
    return own
end

--- A variant price from the player's scan with a single auction behind it. Nothing else has checked
--- it, so offer it to the player instead of filling it in.
function BBB:QuoteOfOneSeller(quote)
    return type(quote) == "table" and quote.rowFromScan == true
        and (tonumber(quote.auctions) or 1) < 2
end

--- When a quote's figure was read; `basis` is "market", "row" (the auction count) or nil for the
--- leading figure. An undated delivery answers when it was fetched, the latest it can have been
--- read.
function BBB:QuoteFigureStamp(quote, basis)
    if type(quote) ~= "table" then return nil end
    local at, source
    if basis == "market" then
        at, source = quote.marketAsOf, quote.marketSource
    elseif basis == "row" then
        at, source = quote.rowAsOf, quote.rowSource
    else
        at, source = quote.asOf, quote.source
    end
    at = quoteStamp(at)
    if at == nil and source == "delivered" then at = quoteStamp(quote.fetchedAt) end
    return at
end

--- How a listing at `unitCopper` compares: "undercut" (a cheaper one is held), "lowest", "stale",
--- "none" (no price held), or nil where it cannot be judged. Never judged at a goblin house, whose
--- market the prices do not describe.
function BBB:PriceQuoteHeldVerdict(quote, unitCopper)
    if type(quote) ~= "table" or type(unitCopper) ~= "number" then return nil end
    local unit = drawableCopper(unitCopper)
    if not unit or unit <= 0 then return nil end
    local okVersion, version = pcall(self.GetGameVersion, self)
    if not okVersion or (version ~= "retail" and version ~= "forever") then return nil end
    if version == "forever" and type(self.IsNeutralAuctionHouse) == "function" then
        local okHouse, neutral = pcall(self.IsNeutralAuctionHouse, self)
        if not okHouse or neutral == true then return nil end
    end
    local figure, unsupported, at
    if quote.fromPeer then
        figure, unsupported = quote.ownBuyout, quote.ownBuyoutUnsupported
        at = quoteStamp(quote.ownAsOf)
        if at == nil and quote.ownSource == "delivered" then at = quoteStamp(quote.fetchedAt) end
    else
        figure, unsupported = quote.buyout, quote.buyoutUnsupported
        at = self:QuoteFigureStamp(quote)
    end
    figure = drawableCopper(figure)
    if not figure or figure <= 0 or unsupported then
        -- A price that cannot be judged is not the same as no price.
        local buyout, own = drawableCopper(quote.buyout), drawableCopper(quote.ownBuyout)
        local market = drawableCopper(quote.market)
        if (buyout or 0) > 0 or (own or 0) > 0 or (market or 0) > 0 then return nil end
        return "none"
    end
    if at == nil then return nil end
    local now, maxAge = self:ServerNow(), tonumber(self.HELD_VERDICT_MAX_AGE_SECONDS)
    if type(now) ~= "number" or now ~= now or not maxAge or maxAge ~= maxAge
        or at > now + MAX_DELIVERY_LEAD_SECONDS then
        return nil
    end
    if now - at > maxAge then return "stale", figure, at end
    return figure < unit and "undercut" or "lowest", figure, at
end

--- Other addons call this too, so its first answer stays copper. A new one asks BootyBayBrokerAPI (API.md).
--- What one of this item is worth: the buyout, else the market value, skipping any the row's
--- verdict rejects; `basis` "market" reverses the order. Every value shown must use this copper and
--- never the quote's `buyout`, which may be a bargain or an implausible listing. Returns copper,
--- which figure gave it ("buyout" or "market"), and the quote.
function BBB:ItemUnitValue(itemId, into, variant, basis)
    local quote = self:ItemPriceQuote(itemId, into, variant)
    if not quote then return nil end
    if retailBook and type(variant) == "string" and self:QuoteOfOneSeller(quote) then
        return nil, nil, quote
    end
    if basis == "market" and quote.market and not quote.marketUnsupported then
        return quote.market, "market", quote
    end
    if quote.buyout and not quote.buyoutUnsupported then
        if not quote.buyoutFarUnder then return quote.buyout, "buyout", quote end
        if quote.buyoutLevel then return quote.buyoutLevel, "buyout", quote end
    end
    if quote.market and not quote.marketUnsupported then return quote.market, "market", quote end
    return nil, nil, quote
end

-- ── Many items' unit values in one walk ─────────────────────────────────────
-- For CraftQueue.lua alone, which takes it off `BBB` at load. Resolves the price sources once for a
-- loop over many items. Answers `unit, delivered, scan, peer`: `unit(itemId, basis)` gives the
-- copper `ItemUnitValue` would, floored, and the rest say which sources are open. Never hold `unit`
-- past the loop, because it keeps the sources as they stood. Nil where another addon replaced a
-- reader, whose own answers then count.
local unitReaders = { ItemUnitValue = BBB.ItemUnitValue, ItemPriceQuote = BBB.ItemPriceQuote,
    GetPriceRow = BBB.GetPriceRow }

function BBB._unitWalk(self)
    for name, reader in pairs(unitReaders) do
        if self[name] ~= reader then return nil end
    end
    local bucket, _, continuous = currentBucket(self)
    local _, _, _, scanOpen = scanSource(self, nil)
    local peerOpen = openPeer(self) ~= nil
    scanOpen = scanOpen and true or false
    local rows = bucket and bucket.rows
    local columns = bucket and columnsOf[bucket.fields]
    local farUnderPercent = BBB.StoredBound(BBB.PRICE_LOW_OUTLIER_PERCENT, 20)
    local into = {}
    local function whole(itemId, basis)
        local copper = self:ItemUnitValue(itemId, into, nil, basis)
        return copper and math.floor(copper) or nil
    end
    local function unit(itemId, basis)
        -- Only the full reader chooses between several sources.
        if scanOpen or peerOpen then return whole(itemId, basis) end
        local row = bucket and not UNPRICEABLE_ITEM_IDS[itemId] and rows[itemId] or nil
        if row == nil then return nil end
        local buyout = deliveredCopper(bucket, row)
        local market = columns.marketValue and marketCopper(row[columns.marketValue]) or nil
        if retailBook and columns.valueFlags and notListedFlags(row[columns.valueFlags]) then
            return whole(itemId, basis)
        end
        if continuous then
            -- Rows that `rowVerdict` or `farUnder` could judge go to the full reader, so these
            -- tests must stay at least as wide as theirs.
            local flags = columns.valueFlags and row[columns.valueFlags]
            if (type(flags) == "number" and math.floor(flags / 4) % 8 ~= 0)
                or (buyout and market and buyout * 100 < market * farUnderPercent) then
                return whole(itemId, basis)
            end
        end
        if basis == "market" and market then return market end
        return buyout or market
    end
    return unit, bucket ~= nil, scanOpen, peerOpen
end

-- A continuous delivery never expires, so its age is the only sign of how old it is: an unreadable
-- one says "unknown" instead of vanishing.
local TICKING_AGE = { ticking = true }
local STILL_AGE = { units = 2 }

local function continuousAgeText(self, stamp, fromScan, still, bare)
    local unknown
    if fromScan then
        unknown = BBB.LocaleLabel("TOOLTIP_FOREVER_SCAN_ITEM_AGE_UNKNOWN",
            "your scan · age unknown")
    else
        unknown = BBB.LocaleLabel("TOOLTIP_FOREVER_ITEM_AGE_UNKNOWN", "age unknown")
    end
    local now = self:ServerNow()
    if type(now) ~= "number" or now ~= now or now <= 0 then return unknown, false end
    if type(stamp) ~= "number" or stamp ~= stamp or stamp <= 0 or stamp >= 2 ^ 53
        or stamp ~= math.floor(stamp) or stamp > now
    then
        return unknown, false
    end
    local seconds = math.floor(now - stamp)
    local age = BBB.AgeSpanText(seconds, still and STILL_AGE or TICKING_AGE)
    local ticking = not still
    if age == nil then
        if fromScan then
            return BBB.LocaleLabel("TOOLTIP_FOREVER_SCAN_ITEM_AGE_JUST_NOW",
                "your scan · just now"), ticking
        end
        if bare then return BBB.LocaleLabel("STATUS_AGE_JUST_NOW", "just now"), ticking end
        return BBB.LocaleLabel("TOOLTIP_FOREVER_ITEM_AGE_JUST_NOW", "updated just now"),
            ticking
    end
    if fromScan then
        return BBB.FormatLabel("TOOLTIP_FOREVER_SCAN_ITEM_AGE",
            "your scan · %s ago", age), ticking
    end
    if bare then return BBB.FormatLabel("UI_AGE_AGO", "%s ago", age), ticking end
    return BBB.FormatLabel("TOOLTIP_FOREVER_ITEM_AGE", "updated %s ago", age), ticking
end

-- Nil for a bad or future stamp, which `ScanAgeText` would word as "unknown".
local function finiteAge(self, stamp)
    if type(self.ScanAgeText) ~= "function" then return nil end
    if type(stamp) ~= "number" or stamp ~= stamp or stamp <= 0 then return nil end
    local now = self:ServerNow()
    if type(now) ~= "number" or now ~= now or stamp > now then return nil end
    return self:ScanAgeText(stamp)
end

--- The source and age of a quote's figure ("market", "row" for the auction count, nil for the
--- leading one), and whether the text must refresh every second. `still` is for text painted once;
--- `bare` drops "updated" under a column that already says it. A delivery dated only by its fetch
--- says "delivered".
function BBB:PriceAgeText(quote, figure, still, bare)
    if type(quote) ~= "table" then return nil end
    bare = bare == true
    local source, asOf, fromScan
    if figure == "market" then
        source, asOf, fromScan = quote.marketSource, quote.marketAsOf, false
    elseif figure == "row" then
        source, asOf, fromScan = quote.rowSource, quote.rowAsOf, quote.rowFromScan == true
    else
        source, asOf, fromScan = quote.source, quote.asOf, quote.fromScan == true
    end
    if source == "continuous" then
        return continuousAgeText(self, asOf, fromScan, still == true or bare, bare)
    end
    local age
    if source == "scan" or source == "delivered" or source == "peer" then
        age = finiteAge(self, asOf)
    end
    if not age and source == "delivered" then
        local fetched = finiteAge(self, quote.fetchedAt)
        if fetched then
            return BBB.FormatLabel("TOOLTIP_DELIVERY_FETCHED_AGED", "delivered %s", fetched),
                false
        end
    end
    if not age then return nil end
    if source == "peer" then
        local from = type(quote.peerFrom) == "string" and BBB.SafeEcho(quote.peerFrom, 48) or ""
        if from == "" then return nil end
        if bare then
            return BBB.FormatLabel("CRAFT_AGE_PEER", "%s's scan · %s", from, age), false
        end
        return BBB.FormatLabel("TOOLTIP_PEER_AGED", "%s's scan · updated %s", from, age), false
    end
    if source == "scan" then
        if bare then
            -- `ScanAgeText` already includes "ago", so take the bare span here.
            local span = BBB.AgeSpanText(self:ServerNow() - asOf)
            if span == nil then
                return BBB.LocaleLabel("TOOLTIP_FOREVER_SCAN_ITEM_AGE_JUST_NOW",
                    "your scan · just now"), false
            end
            return BBB.FormatLabel("TOOLTIP_FOREVER_SCAN_ITEM_AGE", "your scan · %s ago", span),
                false
        end
        return BBB.FormatLabel("TOOLTIP_SCAN_AGED", "your scan · updated %s", age), false
    end
    if bare then return age, false end
    return BBB.FormatLabel("TOOLTIP_DELIVERY_AGED", "updated %s", age), false
end

-- The client's own coin letters ("G/S/K" on deDE, "з/с/м" on ruRU). Read at each call: this file
-- loads before the locales.
local function clientMoneySymbol(globalName)
    local symbol = rawget(_G, globalName)
    if type(symbol) == "string" and symbol ~= "" then return symbol end
    return nil
end

-- Copper to "12g 34s 56c", or nil for anything that is not an amount; it never raises. Returns the
-- text, the whole copper, then gold, silver and copper apart.
function BBB:FormatMoney(copper)
    copper = tonumber(copper)
    if not copper or copper ~= copper or copper < 0 or copper > MAX_COPPER then
        return nil
    end
    copper = math.floor(copper)
    local g = math.floor(copper / 10000)
    local s = math.floor((copper % 10000) / 100)
    local c = copper % 100
    local text = ("%d%s %d%s %d%s"):format(
        g, clientMoneySymbol("GOLD_AMOUNT_SYMBOL")
            or BBB.LocaleLabel("MONEY_GOLD_SYMBOL", "g"),
        s, clientMoneySymbol("SILVER_AMOUNT_SYMBOL")
            or BBB.LocaleLabel("MONEY_SILVER_SYMBOL", "s"),
        c, clientMoneySymbol("COPPER_AMOUNT_SYMBOL")
            or BBB.LocaleLabel("MONEY_COPPER_SYMBOL", "c"))
    return text, copper, g, s, c
end

-- Only gold here is digit-grouped. `FormatMoney`'s text is read back by `ParseMoneyText`, which
-- does not know a German "." separator.
local function coin(value, denomination)
    local digits = ("%d"):format(value)
    if denomination == "Gold" and value >= 1000 and type(BBB.GroupDigits) == "function" then
        local ok, grouped = pcall(BBB.GroupDigits, digits)
        if ok and type(grouped) == "string" then digits = grouped end
    end
    return ("%s|TInterface\\MoneyFrame\\UI-%sIcon:0:0:2:0|t"):format(digits, denomination)
end

-- Leading zero coins are dropped, but copper always shows and a zero between coins stays ("1g 0s
-- 0c"): a missing coin leaves the reader guessing. The client's `GetCoinTextureString` drops every
-- zero.
function BBB:FormatMoneyIcons(copper)
    local text, _, gold, silver, coppers = self:FormatMoney(copper)
    if not text then return nil end
    -- Another addon may have replaced `FormatMoney` with one that returns only the text.
    if type(gold) ~= "number" or type(silver) ~= "number" or type(coppers) ~= "number" then
        return text
    end
    local copperPart = coin(coppers, "Copper")
    if gold > 0 then
        return coin(gold, "Gold") .. " " .. coin(silver, "Silver") .. " " .. copperPart
    end
    if silver > 0 then
        return coin(silver, "Silver") .. " " .. copperPart
    end
    return copperPart
end

-- For chat: `FormatMoneyIcons`' rule with letters ("2s 60c", not "0g 2s 60c").
function BBB:FormatChatMoney(copper)
    if type(self.FormatMoney) ~= "function" then return nil end
    local text, _, gold, silver, coppers = self:FormatMoney(copper)
    if type(text) ~= "string" then return nil end
    if type(gold) ~= "number" or type(silver) ~= "number" or type(coppers) ~= "number" then
        return text
    end
    local g, s, c = text:match("^%d+(%S*) %d+(%S*) %d+(%S*)$")
    if g == nil then return text end
    local copperPart = coppers .. c
    if gold > 0 then
        local digits = ("%d"):format(gold)
        if gold >= 1000 and type(BBB.GroupDigits) == "function" then
            local ok, grouped = pcall(BBB.GroupDigits, digits)
            if ok and type(grouped) == "string" then digits = grouped end
        end
        return digits .. g .. " " .. silver .. s .. " " .. copperPart
    end
    if silver > 0 then return silver .. s .. " " .. copperPart end
    return copperPart
end

-- ── Money typed by the player ──
--   Reads bare copper, "12g 40s 5c" in any order, coin icons, and the client's, locale's or English
--   letters. Refuses what could be misread, such as a decimal point: a comma is a decimal mark in
--   half the locales.

local function moneyUnitMarks()
    local marks = {}
    local function add(mark, scale)
        if type(mark) ~= "string" or mark == "" or mark:find("%d") then return end
        marks[#marks + 1] = { text = mark:lower(), scale = scale }
    end
    for _, unit in ipairs({
        { "GOLD_AMOUNT_SYMBOL", "MONEY_GOLD_SYMBOL", "g", 10000 },
        { "SILVER_AMOUNT_SYMBOL", "MONEY_SILVER_SYMBOL", "s", 100 },
        { "COPPER_AMOUNT_SYMBOL", "MONEY_COPPER_SYMBOL", "c", 1 },
    }) do
        add(clientMoneySymbol(unit[1]), unit[4])
        add(BBB.LocaleLabel(unit[2], unit[3]), unit[4])
        add(unit[3], unit[4])
    end
    -- Longest first, so no mark is taken for the start of a longer one.
    table.sort(marks, function(a, b) return #a.text > #b.text end)
    return marks
end

local COIN_SCALE = { gold = 10000, silver = 100, copper = 1 }

function BBB:ParseMoneyText(text)
    if type(text) == "number" then
        if text ~= text or text < 0 or text > MAX_COPPER or text ~= math.floor(text) then
            return nil
        end
        return text
    end
    if type(text) ~= "string" then return nil end
    local ok, copper = pcall(function()
        local source = text:lower()
        local marks = moneyUnitMarks()
        local total, seen, units, bare = 0, {}, 0, nil
        local at, n = 1, #source
        while at <= n do
            local space = source:match("^%s+", at)
            if space then at = at + #space end
            if at > n then break end
            local digits = source:match("^[%d,]+", at)
            if not digits then return nil end
            at = at + #digits
            -- A comma only groups thousands, in exact threes.
            if digits:find(",", 1, true) then
                local head, rest = digits:match("^(%d+)(,.*)$")
                if not head or #head > 3 or rest:gsub(",%d%d%d", "") ~= "" then
                    return nil
                end
            end
            local value = tonumber((digits:gsub(",", "")))
            if not value then return nil end
            local between = source:match("^%s*", at)
            local scale
            local texture, rest = source:match("^|t[^|]-ui%-(%a+)icon[^|]*|t()", at + #between)
            if texture then
                scale = COIN_SCALE[texture]
                if not scale then return nil end
                at = rest
            else
                local from = at + #between
                for _, mark in ipairs(marks) do
                    if source:sub(from, from + #mark.text - 1) == mark.text then
                        scale = mark.scale
                        at = from + #mark.text
                        break
                    end
                end
            end
            if scale then
                if seen[scale] then return nil end
                seen[scale] = true
                units = units + 1
                total = total + value * scale
            else
                -- A number without a unit is copper only when nothing else was typed.
                if bare ~= nil or units > 0 then return nil end
                if digits:find(",", 1, true) then return nil end
                bare = value
            end
        end
        if bare ~= nil then
            if units > 0 then return nil end
            total = bare
        elseif units == 0 then
            return nil
        end
        if total ~= total or total < 0 or total > MAX_COPPER then return nil end
        return math.floor(total)
    end)
    if not ok then return nil end
    return copper
end

-- Tells the desktop app which realms this account plays, whose prices it should fetch. Nothing is
-- written until the client names its build, which decides the key: a wrong row would stay beside
-- the right one.
function BBB:RecordRealm()
    -- Kept on this PC and never uploaded, so it needs no consent.
    if type(self.RecordIdentityWitness) == "function" then
        pcall(self.RecordIdentityWitness, self)
    end
    -- Before a trade is booked beside those of a dead Hardcore character (Ledger.lua).
    if type(self.SealHardcoreFile) == "function" then pcall(self.SealHardcoreFile, self) end
    if not (self.db and self.db.global) then return end
    -- Before `primeDataKey` replaces the ruleset this session was keyed under. On a contradiction
    -- the reset runs this function again.
    if not self:ConfirmRulesetKey() then return end
    -- Before the consent check: prices need the key even when nothing may be uploaded.
    primeDataKey(self)
    self:GetGameVersion()
    if BBB.INTERFACE == nil then return end
    if not self:MarketCollectionConsented() then return end
    -- The desktop app makes requests from each row, so never use `GetRegionKey`'s display fallback.
    local region = self:GetUploadRegionKey()
    if not region then return end
    if not self:ConfirmRulesetKey(region) then return end
    -- Rows for realms without prices are written too; the desktop app decides what they mean.

    -- A placeholder name would stay in the registry and be asked for from then on. In a region only
    -- supposed no realm keys an upload, but the one known there has prices to fetch.
    local realm = self:GetUploadRealmName()
        or self:RegionUnsettled() and self:GetKnownRealmName() or nil
    if not realm then return end
    local realms = self:GlobalTable("realms")
    if not realms then return end
    -- A faction the client does not name is not "Neutral": the realm keeps the one it had.
    local faction, realmKey = self:GetUploadFaction(), realm
    local before = realms[region .. "/" .. realm]
    if faction == nil then faction = type(before) == "table" and before.faction or "Neutral" end
    if self.IS_CLASSIC then
        -- A Pandaren before the faction choice has no auction house, and a "-Neutral" row would be
        -- asked for from then on.
        if faction ~= "Alliance" and faction ~= "Horde" then return end
        realmKey = realm .. "-" .. faction
        -- Remove such a row written by mistake.
        realms[region .. "/" .. realm .. "-Neutral"] = nil
    end
    local key = region .. "/" .. realmKey
    if sessionRealmPrior[key] == nil then sessionRealmPrior[key] = realms[key] or false end

    realms[key] = {
        region = region,
        realm = realm,
        faction = faction,
        gameVersion = self:GetGameVersion(),
        dataKey = key,
        -- Keeps one account's realms out of the next one's: the desktop app drops rows of another
        -- generation.
        collectionGeneration = self:CollectionGeneration(),
        -- Left out, not 0, when the client gives no time.
        lastSeen = self:ServerNow(),
    }
    self:PruneRealms(key)
end

-- Realms kept. Change it only against the saved file's budget (Collectors.lua).
BBB.REALMS_MAX = BBB.REALMS_MAX or 50

-- Drop the least recently seen realms, never `keepKey`. A NaN or infinite `lastSeen` counts as
-- oldest, or that row would never leave.
function BBB:PruneRealms(keepKey)
    local realms = self:GlobalTable("realms")
    if not realms then return end
    local cap = BBB.StoredBound(BBB.REALMS_MAX, 50)
    local n = 0
    for _ in pairs(realms) do n = n + 1 end
    while n > cap do
        local oldestKey, oldestAt
        for k, v in pairs(realms) do
            if k ~= keepKey then
                local at = tonumber(type(v) == "table" and v.lastSeen) or 0
                if at ~= at or at <= -math.huge or at >= math.huge then at = 0 end
                if not oldestKey or at < oldestAt then
                    oldestKey, oldestAt = k, at
                end
            end
        end
        if not oldestKey then break end -- only the current realm remains
        realms[oldestKey] = nil
        n = n - 1
    end
end
