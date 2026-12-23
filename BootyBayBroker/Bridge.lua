-- Bridge.lua — the desktop-app <-> addon data bridge (AppData/LoadData pattern) and
-- the price arbitration. The WORKFLOW_PLAN family it receives is WorkflowPlan.lua's.
-- In: the desktop writes AppData.lua (and its live-slot copies) as BBB:LoadData calls:
-- APP_INFO (consent policy and generation, every sync) and one PRICES chunk per realm
-- (a Classic grant, a Retail TTL window, or WoW Forever's continuous delivery); and, on a
-- WoW Forever install holding no fresh delivery for its market, BootyBayBroker Data's prices
-- (HoldPriceSnapshot, inside the load packagedPrices asks for).
-- Out: Scanner.lua's exports, and RecordRealm's realm registry (every market this
-- account plays, priced or not: the desktop's planners filter rows themselves).
-- Invariants: every price read goes through currentBucket, which re-checks the window
-- at read time; the chunk sandbox (loadDataChunk) confines globals, not resources.

local _, BBB = ...

-- In-memory price index, keyed by data key ("US/Atiesh-Alliance") then itemId (a WoW
-- Forever bucket also holds each item's packed variant rows, decoded on first read). A
-- FILE-LOCAL, not a BBB field: BBB is registered with AceAddon where any addon can read
-- it, and a public index would let a read skip currentBucket's read-time expiry check.
-- No other shipped file may even name it (test_locales' INDEX_INTERNALS). Every read is
-- public and answers only through that check: the per-item reads, PriceVariantLastSeen,
-- PriceMarketByDay, and PricedItemIds and PriceVariantIds, which answer ids alone.
local priceIndex = {}

-- Price chunks the desktop wrote, still undecoded, under the literal key it used
-- (file-local for the same reason: an undecoded chunk is the delivered rows verbatim).
-- AppData.lua is sourced before PLAYER_LOGIN, when the client may not yet name its
-- realm, region or a Pandaren's faction, so a load-time key can differ from the
-- desktop's. Decoding is deferred: only the current realm's chunk is ever executed,
-- and Core:OnEnable releases the rest through SettlePrices once identity is stable.
local pendingPrices = {}
local pendingAppInfo = nil
-- True while ResolveAppInfoPolicy applies that queue (an apply that raises leaves it set).
local appInfoDraining = false

-- The login file's line for a key while it waits undecoded and carries a market-value-by-day
-- table, the string pendingPrices holds until a live slot's line, which never carries the
-- table, replaces it there. resolvePending decodes it first when that slot's line is the first
-- this key decodes, so the slot's line keeps its by-day lines. Released with its key's pending
-- line (decoded, a later login line, a settle's release, a withdrawal), and never kept while the
-- kill switch is off.
local loginPrices = {}

local function validSafeInteger(n)
    return type(n) == "number" and n > 0 and n < 2 ^ 53 and n == math.floor(n)
end

-- How far ahead of this client's clock an expiry a conforming writer stamped can sit:
-- the ceiling BBB.PriceWindowMaxSeconds answers (a week, and an hour of clock skew). A
-- literal, because that accessor's stored value may be lowered and a task plan's
-- expiry, which is held to this, must not follow it.
local MAX_STAMP_LEAD_SECONDS = 7 * 24 * 60 * 60 + 60 * 60

-- How far ahead of the clock a policy sequence may sit: a century. The desktop app
-- mints `max(previous + 1, its millisecond clock)`, so one mint under a PC clock set
-- ahead keeps its sequence ahead for good, and a tight lead would refuse that install's
-- every policy. Any lead closes the hole: a floor inside it is one the desktop app
-- reads back and mints above, and it reads none at or past 2 ^ 52.
local MAX_SEQUENCE_LEAD_SECONDS = 100 * 365 * 24 * 60 * 60

-- How far ahead of the clock a stamp of something that already happened may sit (a
-- delivery's fetch or observation instant, a plan's generation): the desktop app
-- stamps the first from the PC's clock, which is not the realm's.
local MAX_DELIVERY_LEAD_SECONDS = 300

-- The current realm's data key, memoized for the session (GetDataKey is not free and a
-- hover repeats it). Filled only from a post-PLAYER_LOGIN caller (SettlePrices,
-- RecordRealm), and only once realm, upload region and build are read and, on Classic,
-- the faction is not Neutral: each refusal is a way the memo could outlive its input.
-- A refused prime falls through to a live computation; the memo is never the truth.
local sessionDataKey
local pricePoolEligible = false

-- Whether this session's price settle has run under a resolved identity (SettlePrices),
-- so the realm's chunk has had the addon's own read. A ruleset reset clears it until the
-- settle that follows.
local pricesSettled = false

local function primeDataKey(self)
    if not self:GetUploadRealmName() then return nil end
    -- The region through the FAIL-CLOSED accessor: GetRegionKey's "US" display fallback
    -- memoized here would pin a region this client is not in. (A public-test client is
    -- refused too, which loses only the memo.)
    if not self:GetUploadRegionKey() then return nil end
    -- The build decides the key's SHAPE (a Classic faction suffix, a SoD-/HC- prefix):
    -- a client that has not named its build computes a key the desktop never wrote.
    -- GetGameVersion re-asks the client, so BBB.INTERFACE read after it is current.
    self:GetGameVersion()
    if BBB.INTERFACE == nil then return nil end
    -- Retail is unaffected: its key carries no faction suffix, so a neutral
    -- Pandaren there already points at the one valid bucket.
    if self.IS_CLASSIC then
        local faction = self:GetFactionKey()
        if faction ~= "Alliance" and faction ~= "Horde" then return nil end
    end
    sessionDataKey = self:GetDataKey()
    return sessionDataKey
end

local function dataKey(self)
    -- Re-attempt the prime: the memo is refused while identity settles, and caching the
    -- refusal would trade a settled session for a saved pcall.
    -- The final arm refuses an unresolvable UPLOAD region, so a price bucket and the
    -- player-facing price surfaces (CanReceivePriceDelivery) close on one identity:
    -- otherwise a client that cannot name its region would draw a `US/<Realm>` chunk
    -- (wrong-region prices on a shared realm name) with its toggle closed. No served
    -- client reaches it; it is the addon's own guarantee, whatever AppData.lua says.
    if sessionDataKey then return sessionDataKey end
    local primed = primeDataKey(self)
    if primed then return primed end
    if not self:GetUploadRegionKey() then return nil end
    local key = self:GetDataKey()
    -- Where the realm ladder runs, a realm no reading names keys no lookup: the
    -- placeholder would build a key the desktop app never writes. A normalized realm keeps
    -- no "-", and the ladder refuses the placeholder as a name, so this segment is it.
    if BBB.FIRST_OPEN == true and type(key) == "string" then
        local realm = key:match("/(.+)$")
        if realm == "UnknownRealm" or (realm and realm:find("^UnknownRealm%-")) then return nil end
    end
    return key
end

-- The registry rows THIS session wrote, by key: what each key held before the
-- session's first write of it, or false where it held nothing (RecordRealm fills it).
local sessionRealmPrior = {}

-- Withdraw the registry rows this session wrote under a NORMAL WoW Forever key once the
-- client positively reports Hardcore: each gets back what it held before this session,
-- or goes. Rows this session did not write, and Hardcore rows, are untouched. For
-- Core's ResetRulesetIdentity.
function BBB:RetractRulesetRealms()
    if type(self.ForeverRulesetHardcore) ~= "function" or not self:ForeverRulesetHardcore() then
        return
    end
    local g = self.db and self.db.global
    local realms = type(g) == "table" and g.realms or nil
    for key, prior in pairs(sessionRealmPrior) do
        if not key:find("^HC%-") then
            if type(realms) == "table" then realms[key] = prior or nil end
            sessionRealmPrior[key] = nil
        end
    end
end

-- Forget the data key memo and the pool memo: both cache a ruleset reading (the `HC-`
-- prefix), and the pool memo may cache a fallback build reading. For Core's
-- ResetRulesetIdentity and OnIdentitySettled; both refill on the next lookup.
function BBB:ResetPriceIdentity()
    sessionDataKey = nil
    pricePoolEligible = false
    pricesSettled = false
end

-- The write-time ruleset check every persisted key goes through (the realm registry, the
-- scan export, the character record, the ledger's market). It checks both `key` (the
-- key about to be written, which can be stale) and the session's memoized data key.
-- On a contradiction it resets the session identity (Core.lua ResetRulesetIdentity)
-- and refuses; under FOREVER_RULESET_FAIL_CLOSED an unreadable reading refuses and
-- resets nothing. Returns whether the write may proceed, and whether a refusal was a
-- contradiction. Feature-detected, so a scoped table without the predicate writes.
function BBB:ConfirmRulesetKey(key)
    if type(self.RulesetAgrees) ~= "function" then return true, false end
    local agrees, contradicted = self:RulesetAgrees(key)
    if agrees and sessionDataKey then
        agrees, contradicted = self:RulesetAgrees(sessionDataKey)
    end
    if agrees then return true, false end
    if contradicted and type(self.ResetRulesetIdentity) == "function" then
        self:ResetRulesetIdentity()
    end
    return false, contradicted and true or false
end

-- One report per dataType: a file carrying the same malformed chunk on every login
-- names it once.
BBB._loadDataFaults = BBB._loadDataFaults or {}

-- How many distinct fault names one session spells out: the names come from
-- AppData.lua, so without a cap a file emitting a thousand dataTypes would print a
-- thousand lines.
local MAX_FAULT_KEYS = 8

-- Where every name past the cap folds, so the next failure still says something once.
local FOLDED_FAULT_KEY = "…"

-- The dedupe key for the fold: a private table, because every key AppData.lua can
-- supply is a string and a file-chosen "…" must not pre-empt the fold.
local FOLDED_FAULT_SENTINEL = {}

-- A compile error quotes the offending token, which in a PRICES chunk is delivered
-- market data (`'}' expected near '13500'`), so the `near '…'` tail is dropped. Then
-- SafeEcho: runtime messages also quote names the file chose (a `|c…|H…|h` link),
-- capped at a sentence's length rather than a token's.
local FAULT_TEXT_MAX = 160

local function scrubFault(err)
    return BBB.SafeEcho((tostring(err):gsub("%s+near%s+'.*$", "")), FAULT_TEXT_MAX)
end

local function reportFault(self, faultKey, err)
    if not self.Print then return end
    -- Sanitized before it is printed or stored: the name is a string AppData.lua wrote,
    -- and `|` would draw a coloured, clickable link. Keying on the sanitized form also
    -- bounds every stored key. Unguarded: this print is the only sign the bridge broke.
    faultKey = BBB.SafeEcho(faultKey)
    if type(BBB.NoteFault) == "function" then
        BBB.NoteFault("data", scrubFault(err), "AppData " .. faultKey)
    end
    local faults = self._loadDataFaults
    if faults[faultKey] then return end
    local named = 0
    for _ in pairs(faults) do named = named + 1 end
    if named >= MAX_FAULT_KEYS then
        -- Past the cap only the fold is recorded, against the sentinel, so nothing the
        -- file writes can occupy it.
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

-- Sandbox for executing an AppData chunk ("return { ... }" of pure data): an EMPTY
-- environment per call, via setfenv on 5.1 (whose loadstring ignores env) or load's env
-- argument on 5.2+, so a corrupt or hostile chunk cannot read or write globals. It does
-- NOT bound resources (the string metatable is reachable; a loop cannot be
-- interrupted), and it is not an escalation boundary: WoW runs the OUTER AppData.lua as
-- ordinary addon code first. Returns the value, or nil and a reason for the
-- once-per-type fault report.
-- The compile runs under pcall too: PUC 5.1 reports a compiler limit (too many
-- constants, memory) through the error handler in force before loadstring returns nil,
-- and a hover runs under the client's global one.
-- A chunk's run as loadDataChunk answers it: the value, nil and how many values it returned,
-- or nil and the fault. `name` names the chunk in its errors.
local function chunkAnswer(ok, ...)
    if ok then return (...), nil, select("#", ...) end
    return nil, (...)
end

local function loadDataChunk(chunk, name)
    name = name or "BBB-AppData"
    local env = setmetatable({}, {})
    local compiled, fn, err
    if loadstring then                       -- Lua 5.1 / LuaJIT (the WoW client)
        -- No setfenv, no execution: an unsandboxed chunk would get the real _G.
        if not setfenv then return nil, "this client cannot sandbox the chunk" end
        -- Refuse a precompiled chunk (first byte ESC): 5.1's loadstring has no mode
        -- argument, and setfenv says nothing about malformed bytecode, which LuaJIT does
        -- not verify. A delivered chunk is always source.
        if type(chunk) == "string" and chunk:byte(1) == 27 then
            return nil, "this chunk is precompiled, not source"
        end
        compiled, fn, err = pcall(loadstring, chunk, name)
        if compiled and fn then setfenv(fn, env) end
    else                                     -- Lua 5.2+
        compiled, fn, err = pcall(load, chunk, name, "t", env)
    end
    if not compiled then return nil, fn or "chunk did not compile" end
    if not fn then return nil, err or "chunk did not compile" end
    local value, fault, count = chunkAnswer(pcall(fn))
    return value, fault, count
end

-- One realm's decoded payload as a bucket. `resident`, the bucket it replaces, lends a
-- continuous payload with no by-day or variants key its tables. `text`: the payload is a
-- delivered line's text, not a table (a paste).
local function priceBucket(payload, resident, text)
    -- `or {}` substitutes for nil only: any other wrong type sails through it and
    -- dies at the first ipairs.
    local fields = type(payload.fields) == "table" and payload.fields or {}
    local rows = type(payload.data) == "table" and payload.data or {}
    local fieldCol = {}
    -- Only string names are indexed: a NaN name would raise "table index is NaN" and
    -- cost the realm its whole bucket.
    for i, name in ipairs(fields) do
        if type(name) == "string" then fieldCol[name] = i end
    end
    local itemIdCol = fieldCol.itemId or 1
    local index = {}
    for _, row in ipairs(rows) do
        local itemId = type(row) == "table" and row[itemIdCol] or nil
        -- A disk-borne 0/0 id would raise "table index is NaN".
        if itemId and itemId == itemId then index[itemId] = row end
    end
    local variants, variantMemo, lastSeen, lastSeenMemo = nil, nil, nil, nil
    local byDay, byDayEnd, carried = nil, nil, false
    if payload.deliveryMode == "continuous" and payload.gameVersion == "forever" then
        if type(payload.marketByDay) == "table" then
            byDay, byDayEnd = payload.marketByDay, payload.marketByDayEnd
        elseif payload.marketByDay == nil and resident then
            -- No live slot carries the table, so keeping the resident's costs no wholeness.
            byDay, byDayEnd = resident.marketByDay, resident.marketByDayEnd
        end
        if type(payload.variants) == "table" then
            variants, variantMemo = payload.variants, {}
            if type(payload.variantsLastSeen) == "table" then
                lastSeen, lastSeenMemo = payload.variantsLastSeen, {}
            end
        elseif payload.variants == nil and resident then
            -- A payload with no variants key (the paste record carries none) keeps the
            -- realm's resident tables; each variant figure is dated by its own instant.
            variants, variantMemo = resident.variants, resident.variantMemo
            lastSeen, lastSeenMemo = resident.variantsLastSeen, resident.lastSeenMemo
            carried = variants ~= nil or lastSeen ~= nil
        end
    end
    return {
        downloadTime = payload.downloadTime,
        -- Every table here but the by-day lines is one delivered line's own (live.resident
        -- holds a slot's line only over such a bucket): false for a paste, and wherever
        -- variant tables were carried over.
        wholeLine = text == true and not carried,
        -- When the MARKET was observed (downloadTime is when the desktop fetched it).
        -- Per chunk: the server's max(captured_at) over the rows served, so the age of
        -- the freshest figure; individual rows may be much older. Only a Forever
        -- continuous chunk carries per-row instants (itemObservedAt). Optional and
        -- unvalidated here; readers prefer it over downloadTime and validate it.
        observedAt = payload.observedAt,
        -- Forever's open-ended delivery, kept raw and checked against the live client
        -- at every read; a hand-edited or older payload falls back to expiresAt.
        gameVersion = payload.gameVersion,
        deliveryMode = payload.deliveryMode,
        -- Per-item observation instants. The helper renders JSON object keys as Lua
        -- numbers, so lookup is direct and does not allocate tostring(itemId) on the
        -- tooltip and bag hot paths. Values remain untrusted until read.
        itemObservedAt = type(payload.itemObservedAt) == "table" and payload.itemObservedAt or nil,
        -- A continuous WoW Forever chunk's packed variant rows, one string per item id,
        -- kept undecoded: GetPriceRow decodes an item's string the first time a link asks.
        variants = variants,
        variantMemo = variantMemo,
        -- Its last-seen strings beside them (PriceVariantLastSeen), for the item tooltip and
        -- the vendor warning, which they may raise and never clear.
        variantsLastSeen = lastSeen,
        lastSeenMemo = lastSeenMemo,
        -- Its market value by day, one string an item and the UTC day number of every
        -- line's newest cell, kept as delivered: PriceMarketByDay decodes one item's line
        -- when that item is read. A payload with no table keeps the resident one.
        marketByDay = byDay,
        marketByDayEnd = byDayEnd,
        -- The delivery window, unvalidated here: checked at read time (currentBucket),
        -- because a bucket decoded once is read for hours.
        expiresAt = payload.expiresAt,
        fields = fields,
        fieldCol = fieldCol,
        rows = index,
    }
end

-- Index one realm's decoded payload. Only ever reached for the CURRENT realm (see
-- resolvePending), which is why there is no key comparison left here: the caller
-- has already decided this bucket is the one that will be read.
local function applyPrices(key, payload, text)
    priceIndex[key] = priceBucket(payload, priceIndex[key], text)
end

-- Decode and index one chunk for `key`. Returns the bucket or nil.
local function decodeChunk(self, key, chunk)
    local payload, fault = chunk, nil
    if type(chunk) == "string" then payload, fault = loadDataChunk(chunk) end
    if fault then
        reportFault(self, "PRICES", fault)
        return nil
    end
    if type(payload) ~= "table" then return nil end
    -- An older chunk never replaces a resident one (only a live slot or a paste reaches
    -- a resident key), provided the resident stamp is one the clock could have produced
    -- (at most MAX_DELIVERY_LEAD_SECONDS ahead): a future-dated chunk must not pin the
    -- index against every later delivery.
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
    -- Contained: this runs from an accessor (a hover, /bbb status).
    local ok, err = pcall(applyPrices, key, payload, type(chunk) == "string")
    if not ok then
        reportFault(self, "PRICES", err)
        return nil
    end
    return priceIndex[key]
end

-- Decode and index the pending chunk for `key`, if any. Returns the bucket or nil.
-- The chunk is released either way, so a chunk that cannot be read is not retried
-- on every subsequent hover.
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

-- The semantic tuple recorded beside the policy floor, VERSIONED by the payload's shape:
-- "v1" the four original fields, "v2" adds the tasks lane (`taskSyncEnabled` present
-- in any state), "v3" the ledger and professions lanes (either key present), "v4" the
-- item-history lane (`itemHistorySyncEnabled` present). At an
-- equal sequence a payload of another version is a fingerprint mismatch that refuses
-- the whole payload (every lane disarms until the next sequence advance), never a
-- per-lane guess. The upload watermarks are deliberately NOT in the tuple: they are
-- evidence of what was sent, not policy, and the helper's own fingerprint cannot see
-- them either, so an acknowledgement at an equal sequence must not read as new policy.
-- `sightingsSyncEnabled` and `worldFactsSyncEnabled` are compared fields that move no
-- version, so a build that cannot see one still reads this build's recording as its own
-- policy. `rule` names the recording build: 6 reads the world-facts key, 5 the sightings
-- key, 4 only the v4 key, and a tuple without one was recorded before either
-- (sameAsOlderRecording).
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

-- No generation and no lane key: a payload that carries no policy (the packaged placeholder).
local function carriesNoPolicy(payload)
    if payload.collectionGeneration ~= nil then return false end
    for key, value in pairs(appInfoSemanticTuple(payload)) do
        if key ~= "tupleVersion" and key ~= "rule" and value ~= nil then return false end
    end
    return true
end

-- A tuple persisted before the version field existed was built from a four-field
-- payload, so a missing version is "v1"; otherwise the first post-upgrade login would
-- refuse the helper's equal-sequence re-render.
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
end

-- An addon build that predates a key may have recorded this very sequence from the same
-- payload (an addon swapped in while the game ran, the sequence carried in by a live
-- slot): it saw the payload without that key. Equal to what that build would have
-- recorded is the same policy, since the helper mints one tuple per sequence. A
-- recording without `rule` saw neither the v4 key nor the two lanes' keys after it, one
-- with `rule = 4` neither of those two, one with `rule = 5` all but the world-facts key;
-- any other is this build's own and is never compared this way. A recording without
-- `rule` may come from a build that stopped at an earlier version, and its own version
-- says which keys it could see: v2 none of the v3 keys, v1 not the tasks key either.
local function sameAsOlderRecording(payload, stored)
    if type(stored) ~= "table"
        or (stored.rule ~= nil and stored.rule ~= 4 and stored.rule ~= 5) then
        return false
    end
    local older = {}
    for key, value in pairs(payload) do older[key] = value end
    older.worldFactsSyncEnabled = nil
    if stored.rule ~= 5 then older.sightingsSyncEnabled = nil end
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

-- ── Upload acknowledgements (the `*UploadedThrough` watermarks) ──────────────
-- What the helper has already ACCEPTED from a queue, per lane, as `{deviceRef,
-- captureOrdinal, generation}`: rows at or below the ordinal for that (deviceRef,
-- generation) may be reclaimed. EVIDENCE, NEVER AUTHORIZATION: no consent predicate
-- reads one. FAIL CLOSED WHOLE-STAMP: a ref that is not lowercase hex of at most 32
-- bytes, or an ordinal or generation outside the safe-integer contract, drops the
-- entire stamp (a queue is easier to re-send than to un-delete).
local APP_INFO_UPLOAD_LANES = {
    receipts = "receiptsUploadedThrough",
    ledger = "ledgerUploadedThrough",
    professions = "professionsUploadedThrough",
}
local MAX_UPLOAD_STAMP_DEVICE_REF_BYTES = 32

-- File-local, so the accessors below are the only path to a validated stamp.
local appInfoWatermarks = {}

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

-- THE REFS BEFORE THE RENEWAL (`receiptsUploadedThroughPriorRefs`): a queue reclaims
-- only rows captured under the ref a stamp names, so rows captured before a device
-- token renewal need stamps of their own. The helper renders at most eight
-- (savedvars.rs MAX_RECEIPT_PRIOR_REF_STAMPS), each a whole stamp; the LIST fails
-- closed whole (a non-stamp entry, a non-position key, or more than eight reads as
-- empty). Receipts only; kept under `priorRefs`, which BBB:UploadedThrough never
-- answers for.

-- The LEDGER lane's acknowledgements, one per per-character store:
-- `ledgerStoresUploadedThrough = {generation = G, stores = {[storeRef] = ordinal}}`.
-- Every store counts its ordinals from 1, so one device-wide stamp cannot serve it.
-- Fail closed PER ENTRY (a store with a bad ref or ordinal reads as unacknowledged); a
-- bad generation or table, or more than 256 entries (upload_ledger.rs
-- MAX_RENDERED_LEDGER_STORE_STAMPS), drops the whole map. A storeRef is sixteen
-- lowercase hex characters (Ledger.lua LEDGER_STORE_REF_BYTES). The `sightings` lane's
-- `sightingStoresUploadedThrough` is a map of its own on the same terms, read whether or
-- not the ledger's is there, and so is the `world_facts` lane's
-- `worldFactStoresUploadedThrough`.
local ledgerStoreWatermarks = nil
local sightingStoreWatermarks = nil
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
    local stamps = { priorRefs = {} }
    for lane, key in pairs(APP_INFO_UPLOAD_LANES) do
        stamps[lane] = uploadedThroughStamp(payload[key])
    end
    -- Positions 1..8 and nothing else, each a whole stamp: n integer keys in that
    -- range, every one of 1..n present, is exactly the list 1..n with no hole.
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
        stamps.priorRefs.receipts = prior
    end
    appInfoWatermarks = stamps
    ledgerStoreWatermarks = storeStampMap(payload.ledgerStoresUploadedThrough)
    sightingStoreWatermarks = storeStampMap(payload.sightingStoresUploadedThrough)
    worldFactStoreWatermarks = storeStampMap(payload.worldFactStoresUploadedThrough)
end

-- The named lane's acknowledgement, as a FRESH table per call so a consumer
-- cannot mutate the resident stamp, or nil when the helper acknowledged nothing
-- this lane can use. The lane names are `receipts`, `ledger` and `professions`.
function BBB:UploadedThrough(lane)
    if APP_INFO_UPLOAD_LANES[lane] == nil then return nil end
    local stamp = appInfoWatermarks[lane]
    if type(stamp) ~= "table" then return nil end
    return {
        deviceRef = stamp.deviceRef,
        captureOrdinal = stamp.captureOrdinal,
        generation = stamp.generation,
    }
end

-- The named lane's acknowledgements for its origin refs BEFORE the current one, as a
-- fresh list of fresh stamps (each shaped like `BBB:UploadedThrough`'s answer), or nil
-- when the helper rendered none this lane can use. Only `receipts` answers.
function BBB:UploadedThroughPriorRefs(lane)
    local stamps = appInfoWatermarks.priorRefs and appInfoWatermarks.priorRefs[lane]
    if type(stamps) ~= "table" then return nil end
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

-- One ledger store's acknowledgement, `{captureOrdinal, generation}`, as a FRESH table,
-- or nil when the helper acknowledged nothing for the store `storeRef` names.
function BBB:LedgerStoreUploadedThrough(storeRef)
    local held = ledgerStoreWatermarks
    if type(held) ~= "table" or type(storeRef) ~= "string" then return nil end
    local ordinal = held.stores[storeRef]
    if ordinal == nil then return nil end
    return { captureOrdinal = ordinal, generation = held.generation }
end

-- One sightings store's acknowledgement, on LedgerStoreUploadedThrough's terms.
function BBB:SightingStoreUploadedThrough(storeRef)
    local held = sightingStoreWatermarks
    if type(held) ~= "table" or type(storeRef) ~= "string" then return nil end
    local ordinal = held.stores[storeRef]
    if ordinal == nil then return nil end
    return { captureOrdinal = ordinal, generation = held.generation }
end

-- One world-facts store's acknowledgement, on LedgerStoreUploadedThrough's terms.
function BBB:WorldFactStoreUploadedThrough(storeRef)
    local held = worldFactStoreWatermarks
    if type(held) ~= "table" or type(storeRef) ~= "string" then return nil end
    local ordinal = held.stores[storeRef]
    if ordinal == nil then return nil end
    return { captureOrdinal = ordinal, generation = held.generation }
end

-- ── Why the last policy was refused ─────────────────────────────────────────
-- applyAppInfo refuses a policy fail-closed (an unreadable sequence or floor, an
-- unsequenced payload once a floor exists, a regression, a different policy at the
-- floor's sequence, or an unreadable chunk). The reason is kept as one word of this
-- closed set for `/bbb status`; session-scoped, cleared by the next accepted policy, and
-- AppInfoRefusal hands out only the word.
BBB.APP_INFO_REFUSALS = {
    "unreadable", "sequence_unreadable", "floor_unreadable", "unsequenced",
    "sequence_regression", "sequence_conflict",
}

local appInfoRefusal = nil
-- Whether the payload last refused as "unsequenced" carried no policy at all (no
-- generation and no lane key: the packaged placeholder), for BBB:SweepKeptHere.
local unsequencedBare = false

local function refuseAppInfo(reason)
    appInfoRefusal = reason
    return false
end

-- Why the desktop app's policy was refused this session, as one word of
-- `BBB.APP_INFO_REFUSALS`, or nil where nothing has been refused since the last one
-- this addon accepted.
function BBB:AppInfoRefusal()
    return appInfoRefusal
end

-- Whether the AppData.lua this session read is the packaged placeholder refused over the
-- floor the desktop app left (an addon manager put it back): the app's own file was
-- replaced, and its lanes stay shut until it writes the file again and the player reloads.
function BBB:AppDataReplaced()
    return appInfoRefusal == "unsequenced" and unsequencedBare == true
end

-- An accepted policy may arm or disarm the item-flow producers (ItemFlow.lua), the
-- sightings capture (Sightings.lua) and the world-facts capture (WorldFacts.lua), which
-- listen for their events only while armed, and holds a whole-market read and a page-by-page
-- walk under way to the lane as it now stands (ReplicateScan.lua, BrowseWalk.lua).
local function appInfoAccepted(self)
    -- A policy accepted ends a replaced settings file's episode (Notices.lua).
    local g = appInfoStore(self)
    if g then g.appDataReplacedSaid = nil end
    for _, name in ipairs({ "ItemFlowPolicyChanged", "SightingsPolicyChanged",
        "WorldFactsPolicyChanged", "ReplicateLaneMoved", "BrowseWalkLaneMoved" }) do
        local changed = self[name]
        if type(changed) == "function" then pcall(changed, self) end
    end
end

-- Carry out a revocation's delete for the policy in force where no resettle may follow (a
-- policy accepted outside a live receive, or in a receive refused after it). The login and
-- LiveResettle carry out their own, for the policy a whole batch settled on, and tell the
-- price surfaces; a refused receive whose policy moved tells them here (`tell`), since a
-- revocation clears the exports.
local function carryOutPolicy(self, tell)
    if pendingAppInfo ~= nil or rawget(self, "db") == nil then return end
    local apply = self.ApplyCollectionPolicy
    if type(apply) == "function" then pcall(apply, self) end
    if tell and type(self.NotifyPriceSourcesChanged) == "function" then
        pcall(self.NotifyPriceSourcesChanged, self)
    end
end

-- ── The release switch, held for the session ────────────────────────────────
-- The action families `APP_INFO.actionFamiliesDisabled` named in ANY payload this
-- session read, refused ones included: the switch only takes presses away, so it needs
-- none of the floor's protection, and a payload the floor refuses, or an older render
-- at the sequence in force, must not put a press back. Only a strictly newer accepted
-- policy (or an unsequenced one, which nothing orders) replaces the set. Session
-- memory, never saved: a /reload starts from the login file.
local familiesOff = { names = {}, count = 0, added = 0 }

-- The desktop app writes at most the nine family names; the bounds are for a file that
-- is not its work.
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

-- Add the payload's list to the set; `replace` empties the set first. Contained: the
-- list is whatever AppData.lua wrote.
local function holdFamiliesOff(payload, replace)
    if replace then familiesOff.names, familiesOff.count = {}, 0 end
    local listed = payload.actionFamiliesDisabled
    if type(listed) == "table" then pcall(walkFamilies, listed) end
end

-- The highest policy sequence this client's clock allows, or nil where the clock is no
-- epoch reading (nothing is bounded then, and a floor that took one too high is set
-- aside at the next dated read). A sequence past it is not the desktop app's work, and
-- recorded as the floor it would refuse every honest policy after it for as long as
-- the saved file lives: the desktop app mints above no floor that high.
local function policySequenceCeiling(self)
    local now = self:ServerNow()
    if type(now) ~= "number" or now ~= now or now < 1e9 then return nil end
    return (now + MAX_SEQUENCE_LEAD_SECONDS) * 1000
end

local function applyAppInfo(self, payload)
    -- Before every refusal below.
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

    -- A saved floor past the ceiling orders nothing: the policy that follows is taken
    -- as the first one and recorded over it. It still counts as a floor for the
    -- unsequenced payload above, and for IsStandalone.
    local orders = hasFloor and not (ceiling ~= nil and floor > ceiling)

    local tuple = appInfoSemanticTuple(payload)
    local rerecord = false
    if orders then
        if sequence < floor then return refuseAppInfo("sequence_regression") end
        if sequence == floor and not sameAppInfoTuple(tuple, g.appDataPolicySemanticTuple) then
            if not sameAsOlderRecording(payload, g.appDataPolicySemanticTuple) then
                return refuseAppInfo("sequence_conflict")
            end
            rerecord = true
        end
    end

    self.appInfo = payload
    appInfoRefusal = nil
    -- A re-render at the sequence in force may be the older of the two.
    if not orders or sequence > floor then holdFamiliesOff(payload, true) end
    -- AFTER the floor comparison, so a refused payload never moves a queue's
    -- prune point; the watermarks ride an ACCEPTED payload only.
    applyAppInfoWatermarks(payload)
    if not orders or sequence > floor or rerecord then
        g.appDataPolicySequenceFloor = sequence
        g.appDataPolicySemanticTuple = tuple
    end
    appInfoAccepted(self)
    return true
end

-- A stamped instant off disk, held to a positive SAFE integer: `> 0` alone admits
-- `1/0`, a window with no end. Shared by the price window and the plan family's
-- expiresAt, validUntil and legend asOf stamps, so no lane admits what another refuses.
local function validExpiry(e)
    return type(e) == "number" and e > 0 and e < 2 ^ 53 and e == math.floor(e)
end

-- The WORKFLOW_PLAN family is WorkflowPlan.lua, loaded next. The two files share one
-- table, which that file takes off BBB at load: the three validators and the two clock
-- leads it reads from here, and the ingest and withdrawal the live receive below calls.
local planBridge = {
    appInfoStore = appInfoStore,
    validExpiry = validExpiry,
    validSafeInteger = validSafeInteger,
    MAX_STAMP_LEAD_SECONDS = MAX_STAMP_LEAD_SECONDS,
    MAX_DELIVERY_LEAD_SECONDS = MAX_DELIVERY_LEAD_SECONDS,
}
BBB._planBridge = planBridge

-- ── The live receive ────────────────────────────────────────────────────────
-- A live slot (LiveSlots.lua) is a copy of AppData.lua loaded AFTER login. While a slot
-- runs (BeginLiveReceive .. EndLiveReceive) its chunks are HELD, then applied together:
-- the policy first through the same sequence floor, and the slot's task list (or its
-- absence) and prices only if that policy was accepted. A stale slot or a placeholder
-- lands nothing, and its refusal is the slot's: /bbb status and the receipts lane keep
-- describing the policy and plan in force. `arrivals` names what landed since the last
-- LiveResettle.
local live = { arrivals = {}, receive = nil }

-- The public price table's seam (API.lua takes it off BBB._apiBridge at load, where a
-- manifest lists that file). Its "moved", once API.lua has set one, hears that this realm's
-- prices settled for the session and every notice to the price surfaces but one about
-- another player's shared scan, which the public call never answers. Only this table is
-- published, never `live`, whose `receive` holds undecoded price lines.
live.api = { moved = nil }
function live.api.tell()
    local moved = live.api.moved
    if type(moved) == "function" then pcall(moved) end
end
BBB._apiBridge = live.api

-- The download stamp, observation instant and window end a PRICES line's text leads with,
-- and whether it is a continuous delivery, or nil where its head is not exactly the desktop
-- app's renderer's (render.rs): `downloadTime`, any `observedAt`, then `expiresAt` and the
-- rows or the continuous mode, each stamp a whole second.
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
        if not validSafeInteger(expires) or not head:find("^fields={", rows) then return nil end
    elseif not head:find('^deliveryMode="continuous",', at) then
        return nil
    end
    return stamp, observed, expires, rows == nil
end

-- Whether a live slot's line for `key` is the delivery already resident there, on Retail
-- and WoW Forever: the resident chunk is one whole delivered line (its by-day lines may be
-- an earlier line's, which no slot carries), the slot's head names its own kind, download
-- stamp, observation instant and window end, and nothing newer waits undecoded, so
-- decoding it again would change nothing.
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

-- The farm documents (FARM_YIELDS, FARM_ROUTES, CHEST_PLACES, FARM_INSTANCES, FARM_OFF): WoW Forever's reader,
-- FarmDocuments.lua, takes this table at load, leaves its envelope on it and closes it at its
-- first login work. Each type's string is held here as delivered, in memory alone, until the
-- reader settles it, with the word a refused line left and the lines refused as live. The
-- login file alone carries them, one line a type: a second line of a type, a line inside a live
-- receive or one once the window closed changes nothing in use, and no live receive withdraws one.
local farm = {
    caps = { FARM_YIELDS = 1048576, FARM_ROUTES = 4194304, CHEST_PLACES = 1048576,
        FARM_INSTANCES = 1048576, FARM_OFF = 65536 },
    held = {}, refused = {}, live = {}, taken = {}, envelope = nil, closed = false,
}
BBB._farmDocumentsBridge = farm

-- One farm line, refused quietly with its word or its one string held. No chat line: a
-- refusal is the reader's /bbb status row.
local function takeFarmDocument(dataType, key, chunk)
    if BBB.FARM_DOCUMENTS_DELIVERY_ENABLED ~= true then return end
    if live.receive or farm.closed then
        farm.live[dataType] = (farm.live[dataType] or 0) + 1
        -- The word the login file's own line left stands.
        if not farm.taken[dataType] then farm.refused[dataType] = "live" end
        return
    end
    -- One line a type: a second one leaves the first's copy and its word as they stand.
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
    -- Each LF of the document is two characters of the chunk.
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
    if farm.caps[dataType] ~= nil then
        takeFarmDocument(dataType, key, chunk)
        return
    end
    if dataType == "PRICES" then
        -- Stashed undecoded under the desktop's literal key (see pendingPrices); a
        -- non-string key is a no-op.
        if type(key) == "string" then
            if live.receive then
                live.receive.prices[key] = chunk
            else
                pendingPrices[key] = chunk
                -- The login file's line (a paste hands over a table).
                loginPrices[key] = self.IN_GAME_PRICE_DELIVERY_ENABLED and type(chunk) == "string"
                    and chunk:find("marketByDay=", 1, true) and chunk or nil
                live.arrivals.PRICES = true
            end
        end
        return
    end

    -- THE LENGTH GUARD, before the decode and so before any compile: an over-cap plan
    -- chunk is refused whole as `truncated`, quietly (it is data the addon skips, not
    -- a file it cannot read).
    if dataType == "WORKFLOW_PLAN" and type(chunk) == "string"
        and #chunk > planBridge.MAX_WORKFLOW_PLAN_CHUNK_CHARS then
        if live.receive then live.receive.unreadable[dataType] = true end
        planBridge.recordWorkflowPlanFault("truncated")
        return
    end

    local payload, fault = chunk, nil
    if type(chunk) == "string" then payload, fault = loadDataChunk(chunk) end
    -- A chunk that will not compile, cannot be sandboxed or throws is a FILE fault,
    -- raised so LoadData's pcall reports it once per type; a payload of the wrong SHAPE
    -- is skipped quietly. A plan fault also lands in the plan's own rejection state
    -- first: `truncated` when the parser hit `<eof>` (a chunk cut off by the byte
    -- budget), else `validation_failed` (a best-effort split; both fail closed).
    if fault then
        if live.receive then live.receive.unreadable[dataType] = true end
        if dataType == "WORKFLOW_PLAN" then
            planBridge.recordWorkflowPlanFault(
                tostring(fault):find("<eof>", 1, true) and "truncated"
                    or "validation_failed")
        elseif dataType == "APP_INFO" then
            -- A policy the addon could not read is one it refused.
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

    -- A live slot's policy and task list wait for the end of the slot (see `live`).
    if live.receive and (dataType == "APP_INFO" or dataType == "WORKFLOW_PLAN") then
        local held = live.receive[dataType]
        held[#held + 1] = payload
        return
    end

    if dataType == "APP_INFO" then
        -- `key` is ignored: the policy is account-wide. `collectionGeneration` is a
        -- random 48-bit account-era nonce compared for exact equality; it does not order
        -- writes. `policySequence` does, persisted as a floor beside the semantic tuple:
        -- unsequenced APP_INFO is valid only while no floor was ever accepted, and a
        -- corrupt floor fails closed.
        if applyAppInfo(self, payload) then
            live.arrivals.APP_INFO = true
            carryOutPolicy(self)
        end
    elseif dataType == "WORKFLOW_PLAN" then
        -- `key` is ignored: a plan is account-scoped. The one place a plan enters the
        -- addon, after the shared decode, sandbox, fault report and type check above.
        if planBridge.applyWorkflowPlan(self, payload) then
            live.arrivals.WORKFLOW_PLAN = true
        end
    end
end

-- Called by AppData.lua (written by the desktop helper).
--   dataType : "PRICES" | "APP_INFO" | "WORKFLOW_PLAN" | ...
--   key      : data key, e.g. "US/Atiesh-Alliance" or "Global"
--   chunk    : a Lua string "[[return {downloadTime=..,fields={..},data={..}}]]"
function BBB:LoadData(dataType, key, chunk)
    -- Contained per call: WoW runs AppData.lua as addon code with no pcall, so a raise
    -- here would abort every remaining statement in that file, a consent revocation
    -- included, whatever order the renderer emits.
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

-- Hold every chunk a live slot hands LoadData until `EndLiveReceive` (see `live`). A
-- second Begin before an End starts over: what the first slot held never lands.
function BBB:BeginLiveReceive()
    live.receive = {
        APP_INFO = {}, WORKFLOW_PLAN = {}, prices = {}, unreadable = {},
        priorRefusal = appInfoRefusal, priorBare = unsequencedBare,
        priorPlanFault = planBridge.planFault(),
        priorFamiliesOff = familiesOff.added,
    }
    return true
end

-- Apply what the slot held; answer the kinds that landed and, when nothing landed, the
-- APP_INFO_REFUSALS word for why, and whether the slot handed over no line at all (the
-- empty file the desktop app writes outside its live windows). The slot must carry a
-- policy the floor accepts (every render leads with one; a slot without one is
-- `unsequenced`, as the placeholder is). `discard` drops what was held (a failed load),
-- answered as `unreadable`. The one thing a refused slot lands is its release switch
-- (`familiesOff`), and the open section repaints when that took a press away. A slot that
-- landed answers a fourth value: true where it moved nothing a surface draws (this realm's
-- line is the delivery already resident, which is not decoded again, the policy is the one
-- in force at its sequence, no press was switched off and no task list landed or left), for
-- LiveResettle's `quiet`.
function BBB:EndLiveReceive(discard)
    local held = live.receive
    live.receive = nil
    if held == nil then return {}, "unsequenced", false end
    local refused = nil
    if discard or held.unreadable.APP_INFO then refused = "unreadable" end
    if not refused and #held.APP_INFO == 0 then refused = "unsequenced" end
    local store = appInfoStore(self)
    local floor = store and store.appDataPolicySequenceFloor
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
    if refused then
        appInfoRefusal, unsequencedBare = held.priorRefusal, held.priorBare
        planBridge.restorePlanFault(held.priorPlanFault)
        -- A policy accepted before the refusal stays in force with no resettle to come.
        if accepted then carryOutPolicy(self, moved) end
        local shell = self.UI
        if familiesOff.added > held.priorFamiliesOff and type(shell) == "table"
            and type(shell.RepaintOpenSection) == "function" then
            pcall(shell.RepaintOpenSection)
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
    -- A slot is a whole render, and the desktop app withdraws a task list (a revoked
    -- entitlement, another account) only by leaving its line out: no line, no plan, as
    -- at a login over the same file. A line the slot could not read withdraws nothing.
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
    -- The same holds for prices: the desktop app takes a realm's delivery out (a withdrawn
    -- feed, a refused read) only by leaving its line out, so a slot with no line for this
    -- realm takes its delivered prices out of the session.
    if current and held.prices[current] == nil
        and (priceIndex[current] ~= nil or pendingPrices[current] ~= nil) then
        priceIndex[current] = nil
        pendingPrices[current] = nil
        loginPrices[current] = nil
        anyPrices = true
    end
    if anyPrices then kinds[#kinds + 1] = "PRICES" end
    for _, kind in ipairs(kinds) do live.arrivals[kind] = true end
    local quiet = same and not moved and not planAccepted and not planWithdrawn
        and familiesOff.added == held.priorFamiliesOff
    -- A slot that moved only a task list or a switched-off press moved no price source of the
    -- player's own: the resettle of these kinds tells the price surfaces and not the public table.
    live.unpriced = (same and not moved) and kinds or nil
    return kinds, nil, nil, quiet
end

-- The kinds LoadData has landed since the last `LiveResettle`, as a list, cleared.
function BBB:TakeLiveArrivals()
    local kinds = {}
    for _, kind in ipairs({ "APP_INFO", "WORKFLOW_PLAN", "PRICES" }) do
        if live.arrivals[kind] then kinds[#kinds + 1] = kind end
    end
    live.arrivals = {}
    return kinds
end

-- AppData.lua ran as addon Lua before any consumer, so `BBB.appInfo` may be anything.
local function policy(self)
    local p = self.appInfo
    if type(p) ~= "table" then return nil end
    return p
end

--- The install's region as the HELPER read it (`.build.info`, `APP_INFO.clientRegion`):
--- "US", "EU" or nil. Install metadata, never authorization, and outside
--- appInfoSemanticTuple so naming or correcting it is not a new policy. Read by
--- Constants.lua's WoW Forever region rule and /bbb probe.
function BBB:HelperClientRegion()
    local p = policy(self)
    local region = p and p.clientRegion
    if region == "US" or region == "EU" then return region end
    return nil
end

--- The realm rows the desktop app carries for WoW Forever's GUID realm ids
--- (`APP_INFO.realmRows`: region code -> realm id -> the realm's name as the client spelled
--- it), a fresh copy, or nil. Identity.lua reads them ahead of the shipped rows. Anything
--- malformed is no rows at all: a region that is not a code, an id that is not a positive
--- whole number, a name BBB.PlausibleRealmName refuses, or more than 400 rows. Data, never
--- authorization, and outside appInfoSemanticTuple and the helper's fingerprint.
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

--- The table APP_INFO carries as its realm rows, itself and unvalidated, or false: a
--- reader that holds an answer compares it by identity to see a carried table arrive or
--- leave, at no cost.
function BBB:HelperRealmRowsSource()
    local p = policy(self)
    local carried = p and p.realmRows
    if type(carried) == "table" then return carried end
    return false
end

-- `BBB:HelperRealmRows`, validated once for each table APP_INFO carries and held on `live`
-- beside it, or false.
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

--- One row of `BBB:HelperRealmRows`, for a reader that asks on every resolution: the name
--- carried for `id` in `region` or nil, and whether a well-formed carried table stands at
--- all.
function BBB:HelperRealmRow(region, id)
    local rows = live.heldRealmRows(self)
    if not rows then return nil, false end
    local byId = rows[region]
    return type(byId) == "table" and byId[id] or nil, true
end

--- The carried rows of `region` as `BBB:HelperRealmRow` reads them (id -> name), the held
--- table itself, or nil: for a reader that walks them, which must not write to it.
function BBB:HelperRealmRowsOf(region)
    local rows = live.heldRealmRows(self)
    local byId = rows and rows[region]
    if type(byId) == "table" then return byId end
    return nil
end

--- Whether the website has switched WoW Forever's GUID realm rows off for this release
--- (`APP_INFO.realmRowsOff`): only an explicit `true` counts. While it holds, Identity.lua
--- reads no row, shipped or carried, and no realm id. A switch that only ever removes a
--- reading, outside the semantic tuple and the helper's fingerprint, read at call time so a
--- live slot's APP_INFO switches it without a /reload.
function BBB:HelperRealmRowsOff()
    local p = policy(self)
    return p ~= nil and p.realmRowsOff == true
end

--- The addon version the desktop app installed here (`APP_INFO.addonOnDisk`, a
--- MAJOR.MINOR.PATCH string), or false: on a standalone install and for any other value.
--- Data, outside appInfoSemanticTuple and the helper's fingerprint.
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

-- The site a notice may name, with its own subdomains; any other address is refused.
local NOTICE_HOME = "bootybaybroker.com"

--- Whether a notice's text, already in form, may be said: a letter or digit in it, no web
--- address, no domain but the site's own, and nothing shaped like a numeric address (four
--- dotted numbers, or hex groups between two colons; a release's three stay sayable).
--- Notices.lua asks it again before it prints.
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

--- The operator's notice the desktop app carries from the website (`APP_INFO.notice`), a
--- fresh copy, or false: on a standalone install and for anything but `id` (1 to 40 of
--- a-z, 0-9 and -), `text` (1 to 100 of A-Z, a-z, 0-9, the space and . , : ; ! ? ( ) / - +,
--- and BBB.NoticeTextSayable), an optional MAJOR.MINOR.PATCH `untilAddonVersion` and
--- `expiresAt` in epoch seconds at most 30 days past the server clock.
--- Data that authorizes nothing, outside appInfoSemanticTuple and the helper's fingerprint.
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

--- The highest per-envelope `svSchema` the helper's parser reads
--- (`APP_INFO.maxSvSchema`), or 2. It decides only whether the scan export may be
--- written packed (BBB.SCAN_SV_SCHEMA_PACKED), so every unknown or out-of-contract
--- value reads as 2. A capability, outside appInfoSemanticTuple and the helper's
--- fingerprint, so adding or dropping it at an equal sequence is not a mismatch.
function BBB:HelperMaxSvSchema()
    local p = policy(self)
    local advertised = p and p.maxSvSchema
    if validSafeInteger(advertised) then return advertised end
    return 2
end

-- The per-scan row figure a desktop app may name: every desktop app reads a 200,000-row
-- scan whole, and one that reads the stamp a larger scan carries reads 1,000,000, the most
-- this build's export carries.
local HELPER_SCAN_ROWS_FLOOR = 200000
local HELPER_SCAN_ROWS_CEILING = 1000000

--- The per-scan row figure the desktop app that writes this install names
--- (`APP_INFO.maxScanRows`: the website's figure held to its own reader's ceiling, and from
--- desktop app 1.52.12 that ceiling, 1,000,000, until it hears the figure), or nil where it
--- names none: only a whole number from 200,000 to 1,000,000 is one, and a desktop app
--- before 1.52.12 writes no key until it hears the website's figure. A capability, outside
--- the semantic tuple, read at call time.
function BBB:HelperScanRowsFigure()
    local p = policy(self)
    local advertised = p and p.maxScanRows
    if validSafeInteger(advertised) and advertised >= HELPER_SCAN_ROWS_FLOOR
        and advertised <= HELPER_SCAN_ROWS_CEILING then
        return advertised
    end
    return nil
end

--- The most auction rows one WoW Forever scan may carry for the desktop app that writes
--- this install: the figure it names (HelperScanRowsFigure) where it reads the stamp a scan
--- past 200,000 rows carries (BBB.SCAN_SV_SCHEMA_LARGE), else 200,000, which every desktop
--- app reads whole. A desktop app before 1.52.12 names no figure until an uploaded scan's
--- answer teaches it the website's, so its first upload stays at 200,000 rows; 1.52.12 names
--- 1,000,000 until then. ScanStore.lua takes it only beside maxSvSchema 5 (BBB:ScanRowCap).
function BBB:HelperMaxScanRows()
    local large = BBB.SCAN_SV_SCHEMA_LARGE
    if type(large) == "number" and self:HelperMaxSvSchema() >= large then
        local figure = self:HelperScanRowsFigure()
        if figure then return figure end
    end
    return HELPER_SCAN_ROWS_FLOOR
end

--- How many live slots the desktop app keeps beside this install (`APP_INFO.liveSlots`),
--- or nil (an older desktop app writes none, and no slot is touched). Held to
--- 1..BBB.LIVE_SLOT_COUNT on Retail and WoW Forever and 1..BBB.LIVE_SLOT_COUNT_CLASSIC
--- elsewhere: a count past it is no offer, never clamped, since a smaller ring would name
--- other slots than the desktop app's. A capability, outside the semantic tuple.
function BBB:HelperLiveSlots()
    local p = policy(self)
    local count = p and p.liveSlots
    local most = tonumber(BBB.LIVE_SLOT_COUNT) or 24
    local okVersion, version = pcall(self.GetGameVersion, self)
    if not okVersion or (version ~= "retail" and version ~= "forever") then
        most = math.min(most, tonumber(BBB.LIVE_SLOT_COUNT_CLASSIC) or 24)
    end
    if validSafeInteger(count) and count <= most then return count end
    return nil
end

--- The seconds each live slot's window spans (`APP_INFO.liveSlotWindowSeconds`), or nil.
--- Held to one minute .. one day: outside that no window names a slot the desktop app
--- refreshes. Outside the semantic tuple, as `HelperLiveSlots` is.
function BBB:HelperLiveSlotWindowSeconds()
    local p = policy(self)
    local seconds = p and p.liveSlotWindowSeconds
    if validSafeInteger(seconds) and seconds >= 60 and seconds <= 86400 then
        return seconds
    end
    return nil
end

--- The desktop app install's paste token (`APP_INFO.pasteToken`): 32 lowercase hex
--- characters minted once and written into every file and copied price string. `/bbb
--- paste` admits only this token, so another install's text imports nothing and a
--- standalone install admits no paste. A capability, outside the semantic tuple.
function BBB:HelperPasteToken()
    local p = policy(self)
    local token = p and p.pasteToken
    if type(token) == "string" and #token == 32 and not token:find("[^0-9a-f]") then
        return token
    end
    return nil
end

--- The highest ledger wire schema the helper composes (`APP_INFO.maxLedgerSchema`), or 1.
--- Item-flow capture (Ledger.lua BBB:ItemFlowArmed) needs 2, so an older helper that
--- would skip the item store never meets a row of it. A capability, outside
--- appInfoSemanticTuple and the helper's fingerprint, read at call time so a live slot's
--- APP_INFO switches it without a /reload.
function BBB:HelperMaxLedgerSchema()
    local p = policy(self)
    local advertised = p and p.maxLedgerSchema
    if validSafeInteger(advertised) then return advertised end
    return 1
end

--- The highest sightings store shape the helper drains (`APP_INFO.maxSightingsSchema`),
--- or 0. Capture (Sightings.lua BBB:SightingsArmed) needs 1, so a helper that would never
--- drain the store never meets a row of it. A capability on HelperMaxLedgerSchema's
--- terms: outside the semantic tuple, read at call time.
function BBB:HelperMaxSightingsSchema()
    local p = policy(self)
    local advertised = p and p.maxSightingsSchema
    if validSafeInteger(advertised) then return advertised end
    return 0
end

--- The highest world-facts store shape the helper drains (`APP_INFO.maxWorldFactsSchema`),
--- or 0, on HelperMaxSightingsSchema's terms: capture (WorldFacts.lua BBB:WorldFactsArmed)
--- needs 1.
function BBB:HelperMaxWorldFactsSchema()
    local p = policy(self)
    local advertised = p and p.maxWorldFactsSchema
    if validSafeInteger(advertised) then return advertised end
    return 0
end

--- Whether the desktop app uploads a WoW Forever sweep of a neutral goblin auction house
--- as a market of its own (`APP_INFO.neutralHouseScans`). Only an explicit `true` counts:
--- an older desktop app writes none, and the scan lane then stands down at that house. A
--- capability, outside the semantic tuple.
function BBB:HelperNeutralHouseScans()
    local p = policy(self)
    return p ~= nil and p.neutralHouseScans == true
end

--- Whether the desktop app delivers prices to the installs it writes with no scan
--- (`APP_INFO.deliveryWithoutScan`). Only an explicit `true` counts: an older desktop app
--- writes none, and a Classic realm's prices there still follow a scan. A capability,
--- outside the semantic tuple, read at call time so a live slot's APP_INFO switches it
--- without a /reload.
function BBB:HelperDeliveryWithoutScan()
    local p = policy(self)
    return p ~= nil and p.deliveryWithoutScan == true
end

-- Called under pcall: AppData.lua is addon code, so the list may be any value at all.
-- The walk is bounded because every surface asks on every paint; the desktop app
-- writes at most the nine family names.
local function listsFamily(listed, family)
    local visited = 0
    for _, name in pairs(listed) do
        visited = visited + 1
        if visited > 64 then return false end
        if name == family then return true end
    end
    return false
end

--- Whether the website switched action family `family` off for this addon release
--- (`APP_INFO.actionFamiliesDisabled`, an array of family names the desktop app writes
--- only when it is non-empty). Read at call time, so a live slot's list takes effect
--- without a /reload: true when the session's held set (`familiesOff`) or the accepted
--- policy names it. Only a readable listing counts: an absent or empty list, a value
--- that is not a table and an entry that is not a string switch nothing off. Outside the
--- semantic tuple: it takes presses away and opens nothing, so a re-render that adds it
--- at an equal sequence is the same policy. Never true on a standalone install
--- (IsStandalone), whose only lists are lines it refused. Allocates nothing, because
--- the surfaces ask it on every paint.
function BBB:HelperActionFamilyDisabled(family)
    if type(family) ~= "string" then return false end
    if not familiesOff.names[family] then
        local p = policy(self)
        local listed = p and p.actionFamiliesDisabled
        if type(listed) ~= "table" then return false end
        local ok, hit = pcall(listsFamily, listed, family)
        if not (ok and hit == true) then return false end
    end
    local ok, alone = pcall(self.IsStandalone, self)
    return not (ok and alone == true)
end

-- The wire contract is a positive SAFE integer, and a hand-edited AppData.lua can carry
-- 1.5 or 1e999, which would 422 every upload envelope it is copied onto. STORE AND
-- COMPARE AS A NUMBER, NEVER AS TEXT: the 48-bit generation needs 15 digits, and Lua's
-- number->string is %.14g, so tostring, concatenation or a string key corrupts about
-- two thirds of the space. The `< 2 ^ 53` bound must not be tightened.
local function validGeneration(g)
    return validSafeInteger(g)
end

-- The validated account/consent epoch, or nil. Envelope writers stamp THIS rather
-- than reading appInfo.collectionGeneration directly, so an out-of-contract value
-- can never reach an upload envelope.
function BBB:CollectionGeneration()
    local p = policy(self)
    local g = p and p.collectionGeneration
    if validGeneration(g) then return g end
    return nil
end

-- Has the desktop app ever written its policy to THIS install? Distinct from "every
-- lane is off". The packaged AppData.lua omits every policy key on purpose (explicit
-- falses would read as a revocation and wipe captures when an addon manager clobbers
-- it), while the renderer always writes `collectionGeneration` and a lane key per lane,
-- a revocation as an explicit false. So no generation AND no lane key is the
-- placeholder's signature; both halves are needed. Not a consent decision: every
-- predicate already fails closed here; this explains WHY to the status surfaces.
function BBB:CollectionPolicyUnwritten()
    local p = policy(self)
    if p == nil then return true end
    if p.collectionGeneration ~= nil then return false end
    return p.marketCollectionEnabled == nil
        and p.characterCollectionEnabled == nil
        and p.localGoldCaptureEnabled == nil
end

--- Whether this session holds no collection policy for certain: the database is open and
--- its policy floor absent or a whole number; no APP_INFO waits for it, is being applied or
--- is held by a live slot; and the one in force is none or carries nothing (no sequence, no
--- generation, no lane key, no region). Fails closed: a floor whose read raises raises here,
--- and an apply that raised in the queue's drain leaves the session loaded. Constants.lua's
--- WoW Forever region rule reads further only here.
function BBB:CollectionPolicyAbsent()
    if pendingAppInfo ~= nil or appInfoDraining or live.receive ~= nil then return false end
    local g = appInfoStore(self)
    if not g then return false end
    local floor = g.appDataPolicySequenceFloor
    if floor ~= nil and not validSafeInteger(floor) then return false end
    local p = policy(self)
    return p == nil or (p.policySequence == nil and p.clientRegion == nil and carriesNoPolicy(p))
end

-- Is this install running WITHOUT the desktop app (STANDALONE)? Only where no helper
-- has EVER written: no policy (CollectionPolicyUnwritten) AND no
-- appDataPolicySequenceFloor. The floor carries the weight: a hand-replaced install
-- loads the same placeholder, but its floor survives, the placeholder is refused as
-- "unsequenced", and its lanes stay shut until the next sync. Fails closed on every
-- unknown (no database yet, an unreadable db.global or floor). It opens only the local
-- sweep lane (ScanSweepAllowed), grants no consent, and is read at call time.
function BBB:IsStandalone()
    if not self:CollectionPolicyUnwritten() then return false end
    local g = appInfoStore(self)
    if not g then return false end
    return g.appDataPolicySequenceFloor == nil
end

-- Is the policy in force the desktop app's own, accepted and sequenced, naming no generation
-- and no lane: an app installed here that was never signed in? Nothing refused since.
function BBB:AppNotSignedIn()
    if appInfoRefusal ~= nil or not self:CollectionPolicyUnwritten() then return false end
    local p = policy(self)
    return p ~= nil and validSafeInteger(p.policySequence)
end

-- The sentence for a policy that grants and revokes nothing (CollectionPolicyUnwritten), on
-- every surface that names it: the sign-in a desktop app never signed in waits on
-- (AppNotSignedIn), or else the wait for the app to write its file again.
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

-- Does the game run on a Mac, where the desktop app does not? The client's IsMacClient,
-- feature-detected: absent or raising answers false, so the sentences that name the app
-- as a source keep their ordinary wording.
function BBB:GameRunsOnMac()
    return BBB.ClientCall(rawget(_G, "IsMacClient")) == true
end

-- Fetch a db.global sub-table, healing a corrupt one first: AceDB's copyDefaults leaves
-- a pre-existing truthy non-table scalar in place, and the first index would throw
-- inside a safecalled handler, silently stopping the lane. The `type(g)` guard covers a
-- cached scalar section, answered nil rather than replaced (a section is the whole
-- account's data). Mirrors Names.lua bucketFor.
function BBB:GlobalTable(name)
    local g = self.db and self.db.global
    if type(g) ~= "table" then return nil end
    if type(g[name]) ~= "table" then g[name] = {} end
    return g[name]
end

-- Fetch a db.profile sub-table, or nil where it cannot be read. Unlike GlobalTable:
--   * the read is pcall'd, `[name]` included: `db.profile` layers defaults over the
--     saved section and can RAISE while being evaluated, and a section with a raising
--     `__index` throws on the index;
--   * it heals nothing: a profile sub-table is the PLAYER'S STORED CHOICE, and an
--     unreadable preference is not "off" (the CMD_CLOSED_*_UNREADABLE sentences).
-- readProfileSection is a shared upvalue, not a closure per call (the tooltip hook
-- re-enters this several times a second); the `db` test is for cost, not safety.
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

-- Do prices reach this install with no scan? Only on an install the desktop app writes
-- (IsStandalone false) whose app says it delivers that way (HelperDeliveryWithoutScan), or
-- on WoW Forever and Retail, whose delivery never needed a scan under any desktop app;
-- never on a market only the player's own sweep prices (LocalSweepOnlyMarket); and on WoW
-- Forever only while a fresh delivery for this realm is held (FreshDeliveryHeld), since an
-- app that is not signed in, or whose file an addon manager replaced, delivers nothing. The
-- one rule behind every sentence that tells the player the app delivers their prices, and
-- the automatic scan's default off Retail (AutoscanEnabled); elsewhere the player's own scan
-- prices the realm, and on an older app's Classic install it still earns the window. Read
-- at call time. An unreadable install answers false, so nothing promises a delivery it
-- cannot vouch for.
function BBB:PricesDeliveredWithoutScan()
    local okVersion, version = pcall(self.GetGameVersion, self)
    if not okVersion then return false end
    if not self:HelperDeliveryWithoutScan() then
        if not (okVersion and (version == "forever" or version == "retail")) then
            return false
        end
    end
    local okLocal, sweepsLocally = pcall(self.LocalSweepOnlyMarket, self)
    if okLocal and sweepsLocally == true then return false end
    local ok, alone = pcall(self.IsStandalone, self)
    if not (ok and alone == false) then return false end
    if okVersion and version == "forever" then
        local okHeld, held = pcall(self.FreshDeliveryHeld, self)
        return okHeld and held == true
    end
    return true
end

-- Does the auction house get scanned on its own when it opens, and whose choice is that
-- ("player" or "default")? The one rule every automatic start and every sentence about
-- it reads. A boolean `scanner.enabled` is the player's `/bbb autoscan on|off`; unset, a
-- Retail market takes RETAIL_AUTOSCAN_DEFAULT on every install, an install the app
-- delivers with no scan (PricesDeliveredWithoutScan) waits for the player's press, and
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

-- What the install decides while the player has not chosen (AutoscanEnabled's rule).
function BBB:AutoscanDefault()
    local okRetail, retail = pcall(self.RetailOwnScanMarket, self)
    if okRetail and retail == true then
        return self.RETAIL_AUTOSCAN_DEFAULT == true
    end
    local ok, delivered = pcall(self.PricesDeliveredWithoutScan, self)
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
end

-- Is this a WoW Forever install the desktop app has written whose market lane it does not
-- grant: the key omitted (its token unavailable, no generation, a grant in flight, a lane never
-- decided, a desktop app never signed in, or an addon manager's placeholder over the floor) or
-- an explicit false (a sign-out or a withdrawal), on a market a consented install would upload?
-- Its sweeps are KEPT HERE: the local store alone, marked, never exported (ReplicateScan.lua's
-- kept visit, ScanStore.lua StoreExport). Every unknown answers false, a raise included: a
-- payload still queued, an unreadable store, policy or floor, a policy refused for any reason
-- but "unsequenced", a market key that is neither absent nor a boolean. Where the policy in
-- force writes no lane, an accepted sequenced one (no generation and no lane key: a desktop app
-- that has granted and revoked nothing) opens it while nothing has been refused since; else only
-- the packaged placeholder refused over a valid floor does, where the policy the floor recorded
-- left the market absent, granted or revoked.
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
    if self:MarketCollectionConsented() then return false end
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

-- May this client run an auction-house SWEEP at all? The scan-permission seam every
-- sweep entry asks (Scanner.lua's automatic start, `/bbb scan` and retry;
-- ReplicateScan.lua's visit and write). Disjoint ways in: a consented install sweeps
-- for the upload (ScanCollectionAllowed), and a STANDALONE install, or a WoW Forever
-- install whose market lane the desktop app does not grant (SweepKeptHere), sweeps for its
-- own prices into the local store the helper never reads. Each needs
-- IsScanUploadSupported. A market with no scan lane, and a Retail market, sweep only into
-- that local store (Constants.lua LocalSweepOnlyMarket, RetailOwnScanMarket), whatever the
-- desktop app's policy says: a revocation keeps that store (Core.lua ApplyCollectionPolicy).
-- What a sweep may upload still asks ScanCollectionAllowed.
function BBB:ScanSweepAllowed(region)
    if self:ScanCollectionAllowed(region) then return true end
    if self:SweepKeptHere(region) then return true end
    if self:LocalSweepOnlyMarket(region) or self:RetailOwnScanMarket(region) then return true end
    return self:IsStandalone() and self:IsScanUploadSupported(region)
end

function BBB:BmahCollectionAllowed(region)
    return self:MarketCollectionConsented() and self:IsBmahUploadSupported(region)
end

-- The RAW character-sync consent bit, for a sentence about the player's own setting:
-- CharacterCollectionAllowed folds capability in, and deriving "character sync is off"
-- from it would blame the player on a client with no lane. Never a gate.
function BBB:CharacterCollectionConsented()
    local p = policy(self)
    return p ~= nil
        and p.characterCollectionEnabled == true
        and validGeneration(p.collectionGeneration)
end

function BBB:CharacterCollectionAllowed(region)
    return self:CharacterCollectionConsented() and self:IsCharacterUploadSupported(region)
end

-- Local-only gold capture: the SEPARATE, weaker localGoldCaptureEnabled flag the
-- desktop writes from `local_gold_capture OR character_sync_consent`. It authorizes
-- ONLY the minimal gold capture (Gold.lua), never inventory, auctions or any upload.
-- Flavor-agnostic (an offline net-worth view on every client); the only requirement is
-- a resolvable region, whose HC-/SoD- prefix keeps isolated economies apart.
function BBB:LocalGoldCaptureAllowed(region)
    region = region or self:GetUploadRegionKey()
    local p = policy(self)
    return p ~= nil
        and p.localGoldCaptureEnabled == true
        and validGeneration(p.collectionGeneration)
        and region ~= nil
end

-- The task-sync/receipts consent lane: authorizes RECEIPT CAPTURE
-- (WorkflowReceipts.lua) and nothing else; plan download and `/bbb tasks` are
-- delivery, not collection. A payload without the key answers false. Never
-- cross-gated, and flavor-agnostic (upload eligibility is decided at drain time).
function BBB:TaskSyncAllowed()
    local p = policy(self)
    return p ~= nil
        and p.taskSyncEnabled == true
        and validGeneration(p.collectionGeneration)
end

-- The `ledger` consent lane: its own key, never `taskSyncEnabled` reused (no lane is
-- gated on another's consent). It authorizes the DRAIN only: Ledger.lua records to the
-- player's own disk always, because a mail invoice is readable only while the mail is
-- unread, and this decides which rows the helper may read. Flavor-agnostic.
function BBB:LedgerSyncAllowed()
    local p = policy(self)
    return p ~= nil
        and p.ledgerSyncEnabled == true
        and validGeneration(p.collectionGeneration)
end

-- The `ledger` lane's capture floor: the highest evidence stamp on disk when the lane
-- was last GRANTED; rows at or below it never drain. Every unknown or out-of-contract
-- value reads 0 ("no floor"), never a repaired number. Read at call time. Deliberately
-- NOT in appInfoSemanticTuple: the helper settles a floor in a second write at an
-- unchanged policySequence, which as a tuple member would disarm every lane.
function BBB:LedgerCaptureFloor()
    local p = policy(self)
    local floor = p and p.ledgerCaptureFloor
    if validSafeInteger(floor) then return floor end
    return 0
end

-- The `item_history` consent lane: its own key, never `ledgerSyncEnabled` reused. Unlike
-- the money ledger it gates CAPTURE: item-flow rows are written only while it reads
-- granted (Ledger.lua BBB:ItemFlowArmed). Flavor-agnostic.
function BBB:ItemHistorySyncAllowed()
    local p = policy(self)
    return p ~= nil
        and p.itemHistorySyncEnabled == true
        and validGeneration(p.collectionGeneration)
end

-- The `item_history` lane's capture floor, the ledger floor's contract: item rows stamped
-- at or below it never drain, so the item store drops them. Not in appInfoSemanticTuple.
function BBB:ItemHistoryCaptureFloor()
    local p = policy(self)
    local floor = p and p.itemHistoryCaptureFloor
    if validSafeInteger(floor) then return floor end
    return 0
end

-- The `loot_sightings` lane: its own key, never another lane's grant reused. It gates
-- CAPTURE, as item history does (Sightings.lua BBB:SightingsArmed).
function BBB:SightingsSyncAllowed()
    local p = policy(self)
    return p ~= nil
        and p.sightingsSyncEnabled == true
        and validGeneration(p.collectionGeneration)
end

-- The `loot_sightings` lane's capture floor, the item-history floor's contract: rows
-- captured at or before it never upload, so the store drops them. Not in
-- appInfoSemanticTuple.
function BBB:SightingsCaptureFloor()
    local p = policy(self)
    local floor = p and p.sightingsCaptureFloor
    if validSafeInteger(floor) then return floor end
    return 0
end

-- The `world_facts` lane: its own key, never another lane's grant reused. It gates CAPTURE,
-- as the sightings lane does (WorldFacts.lua BBB:WorldFactsArmed).
function BBB:WorldFactsSyncAllowed()
    local p = policy(self)
    return p ~= nil
        and p.worldFactsSyncEnabled == true
        and validGeneration(p.collectionGeneration)
end

-- The `world_facts` lane's capture floor, in epoch seconds: a row on or before its UTC day
-- never uploads, so the store drops it. Not in appInfoSemanticTuple.
function BBB:WorldFactsCaptureFloor()
    local p = policy(self)
    local floor = p and p.worldFactsCaptureFloor
    if validSafeInteger(floor) then return floor end
    return 0
end

-- The `tasks` lane's capture floor, the same contract for the receipts queue: rows at
-- or below it are refused by the helper's own send-time permit (sync.rs
-- receipt_within_consent), so WorkflowReceipts.lua drops them once per floor advance.
-- Not in appInfoSemanticTuple, for the same reason.
function BBB:ReceiptsCaptureFloor()
    local p = policy(self)
    local floor = p and p.receiptsCaptureFloor
    if validSafeInteger(floor) then return floor end
    return 0
end

-- Is this bucket's delivered window still open? FAIL CLOSED on every unknown: no or an
-- out-of-contract expiry, and no usable clock (a clock at or below the epoch is checked
-- here too, not delegated: this is the gate between a file and an in-game price, and
-- test_entitlement covers this arm on its own). `now < expiresAt`: the stamp is the
-- first instant NOT open. The stamp is held strictly (validExpiry), the clock only to
-- positivity. And a HORIZON (BBB.PriceWindowMaxSeconds, shared with the scan-fresh
-- lane): a window further away than a conforming desktop could write is refused, not
-- clamped, so one hand edit cannot make an entitlement permanent. `now`, where the
-- caller has already read the clock (packagedPrices.open), is that reading.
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
    -- Continuous delivery has no expiry: one beside continuous provenance is a
    -- malformed payload, refused rather than read as either half.
    if continuous then return bucket.expiresAt == nil end
    local expiresAt = bucket.expiresAt
    if not validExpiry(expiresAt) then return false end
    if not (now < expiresAt) then return false end -- luacheck: ignore 581 (NaN-safe)
    local horizon = BBB.PriceWindowMaxSeconds and BBB.PriceWindowMaxSeconds()
    -- A build without the accessor keeps the pre-horizon behaviour.
    if type(horizon) ~= "number" or horizon ~= horizon then return true end
    return (expiresAt - now) <= horizon
end

-- Ceiling on a formattable copper amount, an order of magnitude past the gold cap: `%d`
-- of a larger finite double renders nonsense like "9223372036854775807g".
local MAX_COPPER = 10 ^ 12

-- ── The second source, and the rule that arbitrates between them ────────────
-- A player's own completed sweep prices the realm the moment it banks; delivery only
-- after the next /reload. Scanner.lua owns that snapshot and its own read-time window
-- (openScanPrices, a mirror of currentBucket); what lives HERE is which source each
-- item's figure is drawn from, in the shared accessors so the tooltip and the bag total
-- cannot disagree. The scan accessors are feature-detected (a client whose TOC loads
-- no ScanPrices.lua has none).

-- When the delivered bucket's data was observed, or nil. `observedAt` only: the fetch
-- instant (downloadTime) always follows the upload of the sweep that earned the window,
-- so counting it would make an unstamped chunk the newer reading of everything.
-- Without it the delivery cannot prove it is newer and yields. Held to validExpiry's
-- shape (`1/0` would be fresher than every stamp forever) and to the clock: a stamp
-- further ahead than MAX_DELIVERY_LEAD_SECONDS dates nothing, or it would outrank the
-- player's own sweep and every peer's for as long as the chunk stayed. `now`, where the
-- caller has read the clock (packagedPrices.leads), is that reading.
local function deliveredStamp(self, bucket, now)
    local stamp = bucket.observedAt
    if not validExpiry(stamp) then return nil end
    now = now or self:ServerNow()
    if type(now) ~= "number" or now ~= now or stamp > now + MAX_DELIVERY_LEAD_SECONDS then
        return nil
    end
    return stamp
end

-- The addon's kill switch, read at call time in the shared readers themselves (and
-- again at the render sites): it grants nothing and takes everything, for every current
-- and future surface.
local function priceDeliveryEnabled(self)
    return self.IN_GAME_PRICE_DELIVERY_ENABLED and true or false
end

-- The scan-fresh source's answer for one item: its figure (nil when the sweep did not
-- list it), the sweep's stamp, and when the source stops answering; the stamps come back
-- whenever the source is open, whether or not it holds the item. Last, the sweep's own
-- level for the item where it set that figure aside (ScanPrices.lua).
local function scanSource(self, itemId)
    if not priceDeliveryEnabled(self) then return nil end
    if type(self.ScanPriceFor) ~= "function" then return nil end
    local value, at, endsAt, open, continuous, level = self:ScanPriceFor(itemId)
    -- Backward compatibility for a co-resident/older Scanner implementation and
    -- for the narrow test seams that predate the explicit presence bit.
    if open == nil then open = endsAt ~= nil end
    return value, at, endsAt, open, continuous, level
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

-- A per-item or per-variant observation instant held to the stamp shape and to the clock,
-- with the chunk stamp's lead (deliveredStamp): one inside the lead reads as now, for age
-- and ordering alike, since the server's clock may run a little ahead of the realm's.
local function observedStamp(self, stamp)
    if not validExpiry(stamp) then return nil end
    local now = self:ServerNow()
    if type(now) ~= "number" or now ~= now or now < 1
        or stamp > now + MAX_DELIVERY_LEAD_SECONDS then
        return nil
    end
    if stamp > now then return math.floor(now) end
    return stamp
end

local function deliveredItemStamp(self, bucket, itemId)
    local stamps = type(bucket) == "table" and bucket.itemObservedAt or nil
    return observedStamp(self, type(stamps) == "table" and stamps[itemId] or nil)
end

-- A copper amount a surface would actually render, or nil. Local and numeric rather than
-- a FormatMoney call, because this runs per arbitrated item on the hottest paths (a
-- Retail tooltip re-dispatches several times a second; every priced bag slot) and
-- FormatMoney allocates. The same predicate as FormatMoney, arm for arm (tonumber, NaN,
-- non-negative, the ceiling, the floor), and tests pin the pair.
local function drawableCopper(cell)
    local copper = tonumber(cell)
    if not copper or copper ~= copper then return nil end
    if copper < 0 or copper > MAX_COPPER then return nil end
    return math.floor(copper)
end

-- Item ids that stand for MANY items, so no id-keyed figure describes the one held:
-- every caged battle pet is the Pet Cage, 82800, with its species only in the link.
-- Answered as unlisted by GetPriceRow and GetField, and never listed by PricedItemIds
-- (AHSearch.lua's AH_SEARCH_VARIANT_ITEM_IDS is the search's side).
local UNPRICEABLE_ITEM_IDS = { [82800] = true }

-- The not-listed verdict a WoW Forever row carries: valueFlags bit 32, read off a whole
-- number in [0, 2^31) (Tooltip.lua's notListedNow holds the same predicate).
local function notListedFlags(flags)
    return type(flags) == "number" and flags >= 0 and flags < 2 ^ 31
        and flags == math.floor(flags) and math.floor(flags / 32) % 2 == 1
end

-- WHICH source's min buyout this item draws, PER ITEM AND PER FIGURE: a partial sweep
-- and a delivery each cover what the other may not. An item only one open source holds
-- is drawn from it. When both hold it the NEWER reading wins; a delivery with no
-- observation stamp yields to a sweep that has one (provable beats unprovable). Market
-- value is never arbitrated: an aggregate over time has no single-sweep candidate.
-- The delivered min buyout for one item, validated to copper, the stamp it can prove,
-- and whether the delivery WITHHOLDS the buyout. Only a continuous row the bucket holds
-- can withhold: the server sends no minBuyout there as a verdict (not listed now, or
-- the value gate), so it competes with the other sources like a figure would. A
-- not-listed verdict (valueFlags bit 32) is made by the house's newest complete sweep but
-- dated by the chunk's observedAt, the newest row the server served, which is no earlier
-- than that sweep; any other is dated by the item's own instant.
local function deliveredReading(self, bucket, itemId)
    if not bucket then return nil, nil, false end
    local row = bucket.rows[itemId]
    local col = bucket.fieldCol.minBuyout
    local delivered = row and col and drawableCopper(row[col]) or nil
    -- A zero is no more a price than an absent cell (marketCopper's rule), so it reads as
    -- one: no figure to lead, and on a continuous row the same withholding verdict.
    if delivered == 0 then delivered = nil end
    if not delivered then
        if not (row and col and continuousDelivery(self, bucket)) then return nil, nil, false end
        local flagsCol = bucket.fieldCol.valueFlags
        local stamp
        if notListedFlags(flagsCol and row[flagsCol]) then
            local sweptAt, now = deliveredStamp(self, bucket), self:ServerNow()
            if sweptAt and type(now) == "number" and sweptAt <= now then stamp = sweptAt end
        end
        return nil, stamp or deliveredItemStamp(self, bucket, itemId), true
    end
    if continuousDelivery(self, bucket) then
        return delivered, deliveredItemStamp(self, bucket, itemId), false
    end
    return delivered, deliveredStamp(self, bucket), false
end

-- `buyout, fromScan, verdictAt`: the third is the stamp of a withholding verdict that
-- left no buyout, which a peer figure must be newer than to lead.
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

-- The PEER source (PeerPrices.lua): a guildmate's or groupmate's scan, as `map, at,
-- endsAt, from`, or nil when it may price nothing. The one validated read, so the
-- per-item answer and PricedItemIds cannot disagree about whether it is open.
-- Contained: it arrived from another client.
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

-- The peer source's answer for one item: the figure, the scan's stamp, when the source
-- closes, and whose scan it was.
local function peerSource(self, itemId)
    local map, at, endsAt, from = openPeer(self)
    if not map then return nil end
    return map[itemId], at, endsAt, true, from
end

-- The arbitrated buyout with the peer source folded in: `buyout, fromScan, fromPeer`,
-- then the delivered/scan winner the peer source had no part in and whether that is the
-- sweep's, which is what a money decision reads where a peer figure leads.
-- A peer figure leads only when STRICTLY newer than the delivered/scan winner's stamp,
-- and never displaces a winner with no provable stamp. An item only the peer holds is
-- drawn from the peer, unless a newer delivered verdict withholds its buyout.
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

-- ── BootyBayBroker Data (WoW Forever) ───────────────────────────────────────
-- BootyBayBroker Data, an addon of its own, is one LoadOnDemand folder a region
-- (BootyBayBrokerData_US, BootyBayBrokerData_EU) whose Prices.lua hands this file one
-- continuous chunk per faction house and each world's two houses (HoldPriceSnapshot). An
-- install holding no fresh delivery for the market asks for it, standalone or not
-- (packagedPrices.unserved): once a session, a frame after a settle names a US or EU faction
-- key on WoW Forever, out of combat, with the kill switch on. A delivery that stops being
-- fresh mid-session loads nothing until the next settle (a /reload at the latest). A hand-in
-- counts only while that load runs; the realm's own house is decoded through the delivery's
-- sandbox and bucket builder, and every string is let go. The bucket is read through
-- currentBucket alone, whole, only where no delivery is open or the open one is not fresh and
-- yields to it (packagedPrices.leads), and only until PriceWindowMaxSeconds past the build,
-- which lets it go. Nothing of it passes through LoadData, APP_INFO or the saved variables,
-- and it is file-local for priceIndex's reason.
-- `asked`: the session's one load ran; `due`: a frame holds it; `fight`: combat holds it;
-- `listening`: the fight's end is heard; `receiving`: the region whose folder is loading now;
-- `held`: that load's hand-in, false once a call of another shape spent it.
local packagedPrices = { asked = false, due = false, fight = false, listening = false,
    receiving = nil, held = nil, bucket = nil, key = nil, builtAt = nil, FAULT = {} }

-- When a build at `builtAt` stops pricing, or nil where the horizon cannot be read.
function packagedPrices.ceiling(builtAt)
    local horizon = BBB.PriceWindowMaxSeconds and BBB.PriceWindowMaxSeconds()
    if type(builtAt) ~= "number" or type(horizon) ~= "number" or horizon ~= horizon then
        return nil
    end
    return builtAt + horizon
end

-- Whether a build at `builtAt` may price at `now`: before its ceiling, and no further ahead
-- of the clock than a delivery may sit.
function packagedPrices.dated(builtAt, now)
    local ceiling = packagedPrices.ceiling(builtAt)
    return type(now) == "number" and now == now and ceiling ~= nil and now < ceiling
        and builtAt <= now + MAX_DELIVERY_LEAD_SECONDS
end

-- A normal-ruleset WoW Forever faction key as the file's world map spells it, "us/<world>"
-- with the world folded to lowercase ASCII letters and digits, its faction and the folder
-- of its region; nil for any other key (Hardcore's `HC-US`, KR, TW, the goblin house).
function packagedPrices.world(key)
    if type(key) ~= "string" then return nil end
    local region, realm, faction = key:match("^(%u%u)/(.+)%-(%a+)$")
    if (region ~= "US" and region ~= "EU") or (faction ~= "Alliance" and faction ~= "Horde") then
        return nil
    end
    return region:lower() .. "/" .. (realm:lower():gsub("[^a-z0-9]", "")), faction,
        "BootyBayBrokerData_" .. region
end

-- The slowest regular WoW Forever delivery comes every 8 hours, so one not refreshed for a day
-- means the app is not delivering; the data file then leads only where its newest reading is
-- the later one (packagedPrices.leads).
packagedPrices.FRESH_SECONDS = 26 * 3600

-- Whether a delivered `bucket` is fresh: open, holding a row, and fetched (downloadTime) less
-- than FRESH_SECONDS from the clock either way, since a WoW Forever delivery has no expiry to
-- end it. `now`, where the caller has read the clock, is that reading.
function packagedPrices.fresh(self, bucket, now)
    if type(bucket) ~= "table" or next(bucket.rows) == nil then return false end
    now = now or self:ServerNow()
    local fetched = bucket.downloadTime
    return windowIsOpen(self, bucket, now) and validSafeInteger(fetched)
        and math.abs(now - fetched) < packagedPrices.FRESH_SECONDS
end

-- The delivered bucket for `key`, a line still waiting read first.
function packagedPrices.delivered(self, key)
    if pendingPrices[key] ~= nil then return resolvePending(self, key) or priceIndex[key] end
    return priceIndex[key]
end

-- The one rule BootyBayBroker Data is loaded by: no fresh delivery for `key` is held.
function packagedPrices.unserved(self, key, now)
    return not packagedPrices.fresh(self, packagedPrices.delivered(self, key), now)
end

-- Whether the held data `bucket` may lead `delivered`, a delivery that is not fresh, by their
-- newest readings (deliveredStamp): where no delivery is open or the open one holds no row,
-- where only the data's reads (an undated delivery cannot prove it is newer and yields), or
-- where both read and the data's is the later. Where the data's cannot be read, or neither
-- can, the delivery keeps pricing.
function packagedPrices.leads(self, bucket, delivered, now)
    if not windowIsOpen(self, delivered, now) or next(delivered.rows) == nil then return true end
    local deliveredAt = deliveredStamp(self, delivered, now)
    local heldAt = deliveredStamp(self, bucket, now)
    if deliveredAt == nil then return heldAt ~= nil end
    return heldAt ~= nil and heldAt > deliveredAt
end

--- Whether a fresh delivery from the desktop app is held for this realm's market now: the
--- rule BootyBayBroker Data is loaded by (packagedPrices.unserved), read by the automatic
--- scan's default on WoW Forever and by the own scan's window on Retail. False for a realm
--- with no market key.
function BBB:FreshDeliveryHeld()
    local key = dataKey(self)
    if key == nil then return false end
    return not packagedPrices.unserved(self, key)
end

-- The folder this install asks for to price `key`, or nil: the kill switch, another edition,
-- a key no house answers, a fresh delivery for that market.
function packagedPrices.wanted(self, key)
    if not priceDeliveryEnabled(self) then return nil end
    local okVersion, version = pcall(self.GetGameVersion, self)
    if not okVersion or version ~= "forever" then return nil end
    local _, _, folder = packagedPrices.world(key)
    if folder == nil or not packagedPrices.unserved(self, key) then return nil end
    return folder
end

-- A `C_AddOns` member, or the global of the same name an older client has, or nil.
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

-- Whether the client names `folder` among its add-ons: an answer that is not MISSING.
function packagedPrices.present(folder)
    local info = packagedPrices.api("GetAddOnInfo")
    if info == nil then return false end
    local ok, name, _, _, _, reason = pcall(info, folder)
    if not ok then return false end
    name, reason = BBB.PlainValue(name), BBB.PlainValue(reason)
    return name ~= nil and reason ~= "MISSING"
end

-- From SettlePrices with the key known, and from a fight's end: the session's one load of a
-- folder the client names, a frame on, so a settle inside a hover compiles nothing there.
function packagedPrices.settle(self, key)
    if packagedPrices.asked or packagedPrices.due or packagedPrices.fight then return end
    local folder = packagedPrices.wanted(self, key)
    if not folder or not packagedPrices.present(folder) then return end
    packagedPrices.due = true
    if not BBB.ClientAfter(0, function() pcall(packagedPrices.load, self) end) then
        packagedPrices.due = false
    end
end

-- A hand-in's house that cannot be read: one line a session, on the AppData faults' latch
-- under a key no AppData.lua name can take, and outside its cap.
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

-- Keep `key`'s house of a hand-in, decoded as a delivery is, with no by-day line and no
-- variants; true where one was kept. A build the clock puts outside its window is not decoded.
function packagedPrices.keep(self, key, held)
    local now = self:ServerNow()
    if not packagedPrices.dated(held.builtAt, now) then return false end
    local world, faction = packagedPrices.world(key)
    local pair = world and held.worlds[world]
    local house = type(pair) == "table" and pair[faction == "Alliance" and 1 or 2] or nil
    local chunk = type(house) == "number" and held.houses[house] or nil
    if type(chunk) ~= "string" then return false end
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

-- The session's one load, where the install still asks for it; in combat it waits for the
-- fight's end. A load the client refused or that raised keeps nothing it ran.
function packagedPrices.load(self)
    packagedPrices.due = false
    if packagedPrices.asked then return end
    local key = sessionDataKey or primeDataKey(self)
    local folder = packagedPrices.wanted(self, key)
    if not folder then return end
    if BBB.ClientInCombat() then
        if not packagedPrices.listening and type(self.AddEventListener) == "function" then
            packagedPrices.listening = pcall(self.AddEventListener, self, "PLAYER_REGEN_ENABLED",
                "OnPackagedPricesCombatEnded")
        end
        packagedPrices.fight = packagedPrices.listening
        return
    end
    local load = packagedPrices.api("LoadAddOn")
    if load == nil then return end
    packagedPrices.asked = true
    packagedPrices.receiving, packagedPrices.held = folder:sub(-2):lower(), nil
    local ok, loaded = pcall(load, folder)
    if ok then loaded = BBB.PlainValue(loaded) end
    local held = packagedPrices.held
    packagedPrices.receiving, packagedPrices.held = nil, nil
    if not (ok and loaded) or type(held) ~= "table" then return end
    local okKeep, kept = pcall(packagedPrices.keep, self, key, held)
    if not okKeep then
        packagedPrices.fault(self, kept)
    elseif kept then
        self:NotifyPriceSourcesChanged()
    end
end

-- The bucket where it may price `key` now: kept for that key, no fresh delivery for it held
-- and any other open one yielding to it (packagedPrices.leads), inside PriceWindowMaxSeconds
-- of the build (a build further ahead of the clock than a delivery may sit dates nothing), and
-- open as a continuous delivery is. A build past its ceiling lets the bucket go; a delivery
-- only stands in front of it.
function packagedPrices.open(self, key)
    local bucket = packagedPrices.bucket
    if bucket == nil or key ~= packagedPrices.key then return nil end
    local now, builtAt = self:ServerNow(), packagedPrices.builtAt
    local ceiling = packagedPrices.ceiling(builtAt)
    if type(now) == "number" and ceiling ~= nil and now >= ceiling then
        packagedPrices.bucket, packagedPrices.key, packagedPrices.builtAt = nil, nil, nil
        return nil
    end
    if not packagedPrices.dated(builtAt, now) or not windowIsOpen(self, bucket, now) then
        return nil
    end
    local delivered = packagedPrices.delivered(self, key)
    if packagedPrices.fresh(self, delivered, now)
        or not packagedPrices.leads(self, bucket, delivered, now) then
        return nil
    end
    return bucket
end

-- The price bucket for the current realm, or nil, decoding the pending chunk on first
-- use if SettlePrices never ran. THE ONE READ-ELIGIBILITY AND EXPIRY CHOKE POINT:
-- every delivered-price route reaches the index through here (HasPrices, GetPriceRow,
-- GetField and the money accessors, PriceWindowExpiresAt/Text, PriceSurfaceExpiresAt,
-- ItemPriceQuote and ItemUnitValue through GetPriceRow, PricedItemIds, PriceVariantIds,
-- PriceVariantLastSeen, PriceMarketByDay, PriceMarketByDayHeld and PackagedPricesOpen;
-- test_entitlement's every_price_surface_inherits_the_one_expiry_check enumerates them, and
-- test_market_by_day holds the by-day two), so pool and window checks live here, never at a
-- surface. Only the current realm's chunk is decoded. An expired bucket stays resident
-- but unreadable. Where no delivered bucket is open, or the open one is not fresh and a held
-- BootyBayBroker Data bucket leads it (packagedPrices.leads), that bucket answers, whole,
-- behind the same kill switch and pool gate.
local function currentBucket(self)
    -- The kill switch here at the choke, before the pool memo (which caches success); read
    -- in place, since every priced item of a paint passes here.
    if not self.IN_GAME_PRICE_DELIVERY_ENABLED then return nil end
    -- A local AppData.lua is no proof of a serving lane: without the pool gate a stale
    -- or injected chunk could price plain Era. Only success is cached.
    if not pricePoolEligible then
        if not self:HasPricePool() then return nil end
        pricePoolEligible = true
    end
    local key = dataKey(self)
    -- A line still waiting is read now even beside a resident delivery (one loaded outside a
    -- live receive after the settle): resolvePending keeps the resident over an older one.
    local bucket = priceIndex[key]
    if pendingPrices[key] ~= nil then bucket = resolvePending(self, key) or priceIndex[key] end
    if not windowIsOpen(self, bucket) then return packagedPrices.open(self, key) end
    if packagedPrices.bucket == nil then return bucket end
    return packagedPrices.open(self, key) or bucket
end

-- Can this realm's surfaces draw ANY figure now, from any source? An open scan window
-- always has rows (Scanner.lua refuses an empty snapshot); a delivered window can be
-- empty.
function BBB:HasPrices()
    local bucket = currentBucket(self)
    if bucket ~= nil and next(bucket.rows) ~= nil then return true end
    local scanOpen = scanSourceState(self)
    if scanOpen then return true end
    local _, _, _, peerOpen = peerSource(self, nil)
    return peerOpen == true
end

-- An id a client could hold and one figure could describe: a whole number in [1, 2^31)
-- outside UNPRICEABLE_ITEM_IDS. A disk-borne key is whatever applyPrices admitted (a
-- string, a fraction, a negative), so the test is not decoration.
local function listableItemId(id)
    return type(id) == "number" and id >= 1 and id < 2 ^ 31 and id == math.floor(id)
        and not UNPRICEABLE_ITEM_IDS[id]
end

-- Every key of a caller's array cleared, for an answer of nil: nothing it held may read
-- as an id afterwards.
local function emptied(into)
    for key in pairs(into) do into[key] = nil end
    return nil
end

--- The ids of every item an OPEN source holds a row for on this realm, written into the
--- caller-owned array `into` at 1..n with the tail past n cleared, or nil with `into`
--- emptied when no source is open (the kill switch, the pool gate, every window closed).
--- Ids only, never a figure: a surface reads each row's figures through ItemPriceQuote.
--- Returns `n, deliveredOpen, scanOpen, peerOpen, scanLeads, peerLeads, peerFrom`.
--- `scanLeads` and `peerLeads` say whether that open source can lead a row's buyout:
--- beside a finite delivery with an observation stamp, false is proved (every item the
--- source holds is delivered with a buyout of its own observed no earlier than the scan,
--- so arbitrateBuyout gives each to the delivery), and true may be more than the rows
--- show; elsewhere they are the open bits. `peerFrom` names whose scan the peer source is.
--- Order is unspecified.
function BBB:PricedItemIds(into)
    if type(into) ~= "table" then return nil end
    if not priceDeliveryEnabled(self) then return emptied(into) end
    local held = #into
    local okBucket, bucket = pcall(currentBucket, self)
    local rows = okBucket and type(bucket) == "table" and bucket.rows or nil
    local deliveredOpen = rows ~= nil
    -- The stamp a finite delivery proves its buyouts by, and their column.
    local deliveredAt = rows and not continuousDelivery(self, bucket)
        and deliveredStamp(self, bucket) or nil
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
    -- The player's own sweep is appended, then compacted in place against the bucket.
    -- Open is read off the raw count: an open snapshot always holds rows (HasPrices).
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
                        -- An older sweep still leads a row priced by its market value alone.
                        local own = col and drawableCopper(row[col])
                        scanLeads = own == nil or own <= 0
                    end
                end
            end
            n = kept
            if n > scanFrom then scanLeads = true end
        end
    end
    local map, peerAt, _, peerFrom = openPeer(self)
    local peerLeads = false
    if map then
        -- Newer than the delivery, or than a sweep that leads, it can displace either.
        peerLeads = not deliveredAt or peerAt > deliveredAt
            or (scanLeads and (scanAt == nil or peerAt > scanAt))
        -- The sweep's ids as a set only when both it and the peer contribute.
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
                elseif not peerLeads then
                    if row == nil then
                        peerLeads = scanAt == nil or peerAt > scanAt
                    else
                        local own = col and drawableCopper(row[col])
                        peerLeads = own == nil or own <= 0
                    end
                end
            end
        end
    end
    if not (deliveredOpen or scanOpen or map) then return emptied(into) end
    -- The stale tail: what the caller held, what the sweep appended, and anything past
    -- both (a raising appender).
    local stop, i = math.max(held, written), n + 1
    while i <= stop or into[i] ~= nil do
        into[i] = nil
        i = i + 1
    end
    return n, deliveredOpen, scanOpen, map ~= nil, scanLeads, peerLeads, map and peerFrom or nil
end

-- Decode the current realm's pending chunk and release every other one; from
-- Core:OnEnable at PLAYER_LOGIN, the first point the key can match the desktop's. Not
-- from RecordRealm, which returns early without market consent: delivery is a
-- separate axis. Once the key is known it also asks for BootyBayBroker Data
-- (packagedPrices.settle).
function BBB:SettlePrices()
    local key = primeDataKey(self)
    resolvePending(self, key or dataKey(self))
    -- Release the other realms' chunks only once identity resolved: a key computed
    -- while realm, region, faction or build is unread matches nothing the desktop wrote,
    -- and wiping then would discard every chunk for the session.
    if not key then return end
    local first = not pricesSettled
    pricesSettled = true
    if first then live.api.tell() end
    pcall(packagedPrices.settle, self, key)
    -- On WoW Forever this realm's other-ruleset twin survives: a ruleset corrected after
    -- login re-settles under it (Core.lua ResetRulesetIdentity). At most one string, and the
    -- login line a live slot's line replaced there.
    local twin, held, login
    if self:GetGameVersion() == "forever" then
        twin = key:match("^HC%-(.+)$") or ("HC-" .. key)
        held, login = pendingPrices[twin], loginPrices[twin]
    end
    pendingPrices, loginPrices = {}, {}
    if held ~= nil then pendingPrices[twin] = held end
    if held ~= nil and login ~= nil and self.IN_GAME_PRICE_DELIVERY_ENABLED then
        loginPrices[twin] = login
    end
end

--- Whether a read of this realm's prices now decodes nothing: this session's settle has run
--- under a resolved identity and no chunk waits undecoded under the realm's key. For a
--- caller that must never be the read that decodes a chunk, and so reports one that does
--- not load (API.lua). Reads no index, bucket or snapshot.
function BBB:PricesSettled()
    return pricesSettled and sessionDataKey ~= nil and pendingPrices[sessionDataKey] == nil
end

-- When one of the sources the public price call answers from next stops answering by the
-- clock (the delivered window, BootyBayBroker Data's ceiling, the own scan's), or nil where
-- none is finite or this realm's prices are not settled. Another player's shared scan is
-- left out. Decodes nothing.
function live.api.endsAt(self)
    if not priceDeliveryEnabled(self) or not self:PricesSettled() then return nil end
    local earliest = self:PriceWindowExpiresAt()
    local open = self:PackagedPricesOpen()
    local horizon = BBB.PriceWindowMaxSeconds and BBB.PriceWindowMaxSeconds()
    if open and type(horizon) == "number" and horizon == horizon then
        local ceiling = packagedPrices.builtAt + horizon
        if earliest == nil or ceiling < earliest then earliest = ceiling end
    end
    local scanned = scanWindowEnd(self)
    if scanned and (earliest == nil or scanned < earliest) then earliest = scanned end
    return earliest
end

-- ── A PRICES chunk handed over as a TABLE (the paste lane) ───────────────────
-- Pack.lua decodes the paste's chunks into tables, admitted here under the window a
-- file chunk is read under (windowIsOpen) plus three rules: `gameVersion` must be the
-- running client's (a paste can come from any install's card), `downloadTime` must be a
-- safe integer at most MAX_DELIVERY_LEAD_SECONDS past ServerNow (a future-dated chunk
-- would refuse every later delivery as "older"), and `observedAt` may be no further
-- ahead than that either. currentBucket's read-time checks still apply, so admission
-- only adds refusals. This realm's chunk is settled at once
-- through resolvePending. Answers true and whether the chunk is now resident; or false
-- and one word: `kill_switch`, `shape`, `game_version` or `window`.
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

-- The callbacks NotifyPriceSourcesChanged runs, for a surface the open section's
-- repaint cannot reach (a hidden window, the auction dock).
local priceSourcesListeners = {}

--- Call `fn()` after every NotifyPriceSourcesChanged (a live slot, a paste, a peer
--- snapshot landing or closing), each pcall'd, after OnScanSnapshotChanged and before the
--- open section's repaint. Answers true once registered (a second registration of the
--- same function is the first), false for a non-function. Reads and answers no figure.
function BBB:RegisterPriceSourcesListener(fn)
    if type(fn) ~= "function" then return false end
    for i = 1, #priceSourcesListeners do
        if rawequal(priceSourcesListeners[i], fn) then return true end
    end
    priceSourcesListeners[#priceSourcesListeners + 1] = fn
    return true
end

-- A delivered chunk arrived after login (a live slot, a paste): send the scan
-- snapshot's change notification too (Bags.lua OnScanSnapshotChanged re-arms through
-- PriceSurfaceExpiresAt), run the registered listeners and repaint the open section.
-- Every redraw re-reads the accessors. `peerOnly` true says no price source of the player's
-- own moved (another player's shared scan, or a live slot that brought only a task list or a
-- switched-off press), which the public price table is not told.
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

-- The download stamp of this realm's resident delivered chunk, or nil.
local function residentStamp(self)
    local ok, key = pcall(dataKey, self)
    local bucket = ok and key ~= nil and priceIndex[key] or nil
    local stamp = type(bucket) == "table" and bucket.downloadTime or nil
    if validSafeInteger(stamp) then return stamp end
    return nil
end

-- Re-run the post-login steps for kinds that arrived after PLAYER_LOGIN (a list; nil
-- takes what LoadData recorded since the last resettle):
--   APP_INFO      — the deferred policy queue, ApplyCollectionPolicy (so a revocation
--                   in a live slot reaches the game at once), the realm registry, the
--                   collector wiring (both idempotent) and the open section's repaint;
--   WORKFLOW_PLAN — the deferred plan queue, the receipts sweep and the Tasks repaint;
--   PRICES        — SettlePrices, then the surfaces' notification.
-- Each step under its own pcall. Answers the kinds it ran, and whether this realm's
-- delivered chunk is now one with a later download stamp than before (LiveSlots.lua's
-- timer backs off when a slot brought none). `quiet` true (EndLiveReceive's fourth answer)
-- runs the steps but tells no price surface: nothing they draw moved.
function BBB:LiveResettle(kinds, quiet)
    quiet = quiet == true
    local unpriced = kinds ~= nil and rawequal(live.unpriced, kinds)
    live.unpriced = nil
    local want = {}
    if type(kinds) == "table" then
        for _, kind in ipairs(kinds) do want[kind] = true end
        for _, kind in ipairs(kinds) do live.arrivals[kind] = nil end
    else
        for _, kind in ipairs(self:TakeLiveArrivals()) do want[kind] = true end
    end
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
        -- What it carries for a running game (Notices.lua, Retail and WoW Forever).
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
        -- A policy can close the player's own sweep (ApplyCollectionPolicy clears the
        -- export store under a market revocation), which no PRICES line announces, so
        -- the price surfaces hear of it as they hear of a delivered chunk; the open
        -- section repaints inside that notification.
        if not quiet then pcall(self.NotifyPriceSourcesChanged, self, unpriced) end
    elseif want.WORKFLOW_PLAN then
        -- A task list feeds the local-first menus too, so the open section repaints.
        local shell = self.UI
        if type(shell) == "table" and type(shell.RepaintOpenSection) == "function" then
            pcall(shell.RepaintOpenSection)
        end
    end
    return ran, newer
end

-- Residency of the price index: whether `key` is resident, the Lua type of the undecoded
-- chunk still held for it (or nil), and the two totals. Read by the suite and by
-- `/bbb perf`'s realm counts (Core.lua `slash.perfPrices`). Presence and type only, never
-- a bucket, row, chunk or window: widening it would hand back the bypass priceIndex is
-- file-local to close.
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

-- ── WoW Forever price variants ───────────────────────────────────────────────
-- A continuous WoW Forever chunk may carry `variants = { [itemId] = "<variantId>:
-- <minBuyout>:<marketValue>:<numAuctions>:<observedAt>;..." }`, variants ascending, an
-- empty cell for an absent value. An item's string decodes into rows under these column
-- names, so a reader finds the market value and auction count by name as on a base row,
-- and finds no confidence, flags, last-seen or trend column: the server's value gate is
-- the only verdict on a variant figure, and those columns describe the item.
local VARIANT_FIELDS = { "itemId", "suffixId", "minBuyout", "marketValue", "numAuctions",
    "observedAt" }
local VARIANT_BUYOUT_COL, VARIANT_MARKET_COL, VARIANT_STAMP_COL = 3, 4, 6
local MAX_PRICE_VARIANT = 99999
-- Far past the largest variant set a house holds for one item; a longer string is not one
-- the helper writes.
local MAX_VARIANT_TEXT = 32768

local function variantCell(text)
    if text == "" then return nil end
    return tonumber(text)
end

-- One item's packed string as `{ [variantId] = row }`, or false for no string and for any
-- text that is not exactly the form above: a malformed string prices no variant at all.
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

-- One item's decoded variant rows, decoded once per bucket, or false: only on a continuous
-- WoW Forever bucket that carries the item's base row.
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

-- The delivered row of one price variant, its min buyout (validated copper above zero,
-- else nil) and its own observation instant: only on a continuous WoW Forever bucket that
-- carries the item's base row, else nil. A row with neither figure (the server's value
-- gate emptied both) is nil too, so the base item answers it. The bucket is
-- currentBucket's, so the variant read inherits every read-time choke the base read has.
local function variantReading(self, bucket, itemId, variant)
    local rows = decodedVariants(self, bucket, itemId)
    local row = rows and rows[variant]
    if not row then return nil end
    local buyout = drawableCopper(row[VARIANT_BUYOUT_COL])
    if buyout == 0 then buyout = nil end
    if not buyout and (drawableCopper(row[VARIANT_MARKET_COL]) or 0) == 0 then return nil end
    return row, buyout, observedStamp(self, row[VARIANT_STAMP_COL])
end

-- Whether the player's own scan of `scanAt` still says who lists `itemId`'s price variants
-- beside `bucket`: not where that was read later, by the delivery's newest reading where it
-- carries variants, else by the verdict its item row withholds the min buyout with. One that
-- cannot be dated yields, as arbitrateBuyout has it.
local function scanVersionsStand(self, bucket, itemId, scanAt)
    if bucket == nil then return true end
    local knownAt = bucket.variants ~= nil and deliveredStamp(self, bucket) or nil
    if knownAt == nil then
        local _, verdictAt, withheld = deliveredReading(self, bucket, itemId)
        knownAt = withheld and verdictAt or nil
    end
    return knownAt == nil or (type(scanAt) == "number" and scanAt > knownAt)
end

-- What the player's own scan read of one price variant, behind scanSource's switch and beside
-- `bucket` (scanVersionsStand): its min buyout and how many auctions stood behind it, or nil
-- (ScanPrices.lua ScanVersionPrice).
local function scanVersionReading(self, bucket, itemId, variant)
    if not priceDeliveryEnabled(self) or type(self.ScanVersionPrice) ~= "function" then return nil end
    local unit, auctions, scanAt = self:ScanVersionPrice(itemId, variant)
    unit = drawableCopper(unit)
    if unit == nil or unit == 0 or not scanVersionsStand(self, bucket, itemId, scanAt) then
        return nil
    end
    return unit, auctions
end

-- GetPriceRow's row and column names as a caller outside this file gets them.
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

-- The current realm's price read, in one resolution per draw. Returns, in order:
--   row, fields                  the delivered row and fields map (nil when no bucket);
--   expiresAt                    the finite window's close (nil for continuous);
--   downloadTime, observedAt     carried verbatim from disk: validate each separately
--                                before rendering (observedAt is optional);
--   buyout, fromScan             the ARBITRATED min buyout in copper and whether it is
--                                the player's own sweep (render this, not the row);
--   scanAt, scanEndsAt           the sweep's stamp and close, while its window is open;
--   deliveredOpen, scanOpen      explicit source presence (an open-ended source has no
--                                deadline to use as a proxy);
--   itemObservedAt               a continuous delivery's validated per-item stamp;
--   deliveredContinuous, scanContinuous   the open-ended provenance bits;
--   fromPeer, peerAt, peerEndsAt, peerOpen, peerFrom   the peer source's half;
--   ownBuyout, ownFromScan       the min buyout arbitrated with the peer source left
--                                out, and whether it is the player's own sweep;
--   variantExact                 the answer is the price variant `variant` names;
--   scanLevel                    the sweep's own level for the item where it set its
--                                min buyout aside (ScanPriceFor), nil for a variant's row;
--   packaged                     true where the delivered half is BootyBayBroker Data's,
--                                else nil;
--   scanAuctions                 how many auctions stood behind a price variant's min buyout
--                                from the player's own scan, nil for any other answer.
-- The window returns come back even when this item has no row ("no window" differs
-- from "not in the data"). A scan- or peer-only draw has no delivered half. An item no
-- figure can describe (UNPRICEABLE_ITEM_IDS) answers like an unlisted one.
-- `variant`, optional: a WoW Forever price variant (Containers.PriceVariantOf). Where the
-- delivery holds a figure for that variant, the answer is that variant's row: its min buyout, its market
-- value and auction count by name, its own observation instant as `itemObservedAt`, and
-- no sweep or peer figure, since both are keyed by the base item and describe any
-- variant; a newer any-variant sweep of the player's never displaces it. Where it holds
-- none and the player's own scan read that variant after all the delivery knows of it
-- (scanVersionsStand), the answer is that reading alone, with no delivered row, since that
-- describes any variant. Anywhere else the answer is exactly the base item's.
-- `row` and `fields` are copies, refilled at the next call, so nothing holding the addon
-- table writes into the index; this file's own readers pass OWN_READ and read it in place.
function BBB:GetPriceRow(itemId, variant, own)
    local bucket = currentBucket(self)
    local scanBuyout, scanAt, scanEndsAt, scanOpen, scanContinuous, scanLevel =
        scanSource(self, itemId)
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
            scanLevel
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
    if not unpriceable then
        buyout, fromScan, fromPeer, ownBuyout, ownFromScan = arbitrateWithPeer(self, bucket,
            itemId, scanBuyout, scanAt, peerBuyout, peerAt)
        row = bucket.rows[itemId]
    end
    local deliveredContinuous = continuousDelivery(self, bucket)
    local itemObservedAt = not unpriceable and deliveredContinuous
        and deliveredItemStamp(self, bucket, itemId) or nil
    local expiresAt = nil
    if not deliveredContinuous then expiresAt = bucket.expiresAt end
    local fields = bucket.fields
    if own ~= OWN_READ then row, fields = handedOut(row, fields) end
    return row, fields, expiresAt, bucket.downloadTime,
        bucket.observedAt, buyout, fromScan, scanAt, scanEndsAt, true,
        scanOpen and true or false, itemObservedAt, deliveredContinuous,
        scanContinuous and true or false, fromPeer, peerAt, peerEndsAt, peerOpen, peerFrom,
        ownBuyout, ownFromScan, false, scanLevel, bucket.packaged == true or nil
end

-- A continuous WoW Forever chunk may also carry `variantsLastSeen = { [itemId] =
-- "<variantId>:<lastSeenBuyout>:<lastSeenAt>;..." }`, variants ascending, every cell
-- present: the min buyout the newest sighting of a variant no current row holds saw.
-- For the item tooltip, and for the vendor warning, which it may raise and never clear:
-- GetPriceRow, the quote and every total, mark or other decision never read it.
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

-- `bucket`'s last sighting of one price variant, or nil; then true where the variant has a
-- delivered row of its own.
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

--- BBB:PriceVariantLastSeen(itemId, variant) -> copper, at, own
--- The min buyout the newest sighting of one WoW Forever price variant saw and when, or, with
--- no variant, of the item itself: the delivery's, else the player's own scans' (ScanPrices.lua
--- ScanLastSeen), `own` then true: what an earlier one saw that its newest does not list, or a
--- variant its newest read before the delivery found it gone (scanVersionsStand).
--- Display only, for the item tooltip and the posting editor's offer; the delivery's may also
--- raise the vendor warning, never clear it. No quote, total, mark or other decision reads
--- either. nil behind every read-time choke (currentBucket, openScanPrices), for an item in
--- UNPRICEABLE_ITEM_IDS or one whose string does not decode, for a figure under one copper or
--- an instant past the clock's lead, and whenever the variant has a price of its own
--- (GetPriceRow): a last-seen figure never stands beside an exact one.
function BBB:PriceVariantLastSeen(itemId, variant)
    if not listableItemId(itemId) or not priceDeliveryEnabled(self)
        or (variant ~= nil and not priceVariantId(variant)) then
        return nil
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

--- BBB:PriceVariantIds(itemId, into) -> n
--- The WoW Forever price variants (bonus list ids) the current realm's delivery or the
--- player's own scan prices (GetPriceRow's rule), for one item: ascending, into a caller-owned
--- array (cleared past n). 0 behind every read-time choke (the kill switch, the pool, the window:
--- currentBucket, openScanPrices), on any client but WoW Forever and for an item in
--- UNPRICEABLE_ITEM_IDS; the delivery lists none on a finite chunk, for an item with no base
--- row and for one whose string does not decode. A variant whose buyout and market value are
--- both empty or zero is not listed (variantReading's rule). Ids only: each figure is read
--- through the quote.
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

--- Lets go of one item's decoded variant rows, for a walk over every item for sale (Upgrades.lua), which
--- would keep the whole house decoded until the next delivery; the next read decodes them again.
function BBB:ReleaseVersionPrices(itemId)
    local ok, bucket = pcall(currentBucket, self)
    local memo = ok and type(bucket) == "table" and bucket.variantMemo
    if memo and listableItemId(itemId) then memo[itemId] = nil end
end

-- Whether a bucket's market value by day ends on a day its delivery could carry: a whole UTC
-- day number closed before the day of the chunk's own fetch, and no earlier than the first
-- UTC day of 2020 (day 18262). No WoW Forever market history predates it, and each of a
-- line's fourteen days then reads as a positive time on every client's date().
local function lineEndCarried(bucket)
    local endDay, fetched = bucket.marketByDayEnd, bucket.downloadTime
    return validSafeInteger(endDay) and validSafeInteger(fetched) and endDay >= 18262
        and endDay < math.floor(fetched / 86400)
end

--- BBB:PriceMarketByDay(itemId[, into]) -> series, endDay
--- One item's delivered market value per UTC day on WoW Forever, for the Market's
--- selected-item band: `series` holds days 1 to 14 oldest first, each whole copper or nil
--- for a day with none, and `endDay` is the UTC day number (days since 1970-01-01) of day
--- 14, the chunk's own, never the clock's. `into`, a caller-owned table, is emptied and
--- filled in place of a new one. nil behind every read-time choke (currentBucket), on a
--- finite chunk, off WoW Forever, for an item with no base row or in UNPRICEABLE_ITEM_IDS,
--- and for a line or end day out of form. Display only: no quote, total, mark, sort or
--- other decision reads it.
function BBB:PriceMarketByDay(itemId, into)
    if type(into) == "table" then emptied(into) end
    if not listableItemId(itemId) then return nil end
    local ok, bucket = pcall(currentBucket, self)
    if not ok or type(bucket) ~= "table" or bucket.rows[itemId] == nil
        or not continuousDelivery(self, bucket) then
        return nil
    end
    local lines, endDay = bucket.marketByDay, bucket.marketByDayEnd
    local text = type(lines) == "table" and rawget(lines, itemId) or nil
    -- The helper's form: fourteen cells of digits and commas, at most 237 characters, the
    -- last day one the delivery could carry (lineEndCarried).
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
            -- A leading zero (0 included) is no form the helper writes.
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

--- BBB:PriceMarketByDayHeld() -> boolean
--- Whether the current realm's delivery holds a line PriceMarketByDay could answer: behind
--- the same chokes (currentBucket, a continuous chunk on WoW Forever, an end day closed
--- before the chunk's own fetch) with at least one entry in its table. It names no item and
--- no figure: the Market's band holds room for a line by it.
function BBB:PriceMarketByDayHeld()
    local ok, bucket = pcall(currentBucket, self)
    if not ok or type(bucket) ~= "table" or not continuousDelivery(self, bucket) then
        return false
    end
    local lines = bucket.marketByDay
    return type(lines) == "table" and next(lines) ~= nil and lineEndCarried(bucket) or false
end

-- When the current realm's delivered prices were observed, or nil: the stamp a peer ask
-- names as "what I already hold" (PeerPrices.lua). A stamp, never a figure. Nil for
-- BootyBayBroker Data's bucket, whose newest row would refuse every whole-house scan a peer
-- holds.
function BBB:DeliveredObservedAt()
    local bucket = currentBucket(self)
    if not bucket or bucket.packaged then return nil end
    return deliveredStamp(self, bucket)
end

--- Whether BootyBayBroker Data prices this realm now (currentBucket answers its bucket), and
--- when its newest reading was observed, or nil. A stamp, never a figure, for the sentences
--- that name the source as a whole.
function BBB:PackagedPricesOpen()
    local ok, bucket = pcall(currentBucket, self)
    if not ok or type(bucket) ~= "table" or bucket.packaged ~= true then return false end
    return true, deliveredStamp(self, bucket)
end

--- Hold BootyBayBroker Data's hand-in for the load this file asked for (packagedPrices):
--- `{ v = 1, region = "<us|eu>", builtAt = <seconds>, worlds = { ["<region>/<folded world>"]
--- = { <Alliance house>, <Horde house> } }, houses = { "<chunk>", ... } }`. Only while that
--- load runs, and only its first call: one of another version, region or shape is held as
--- nothing. Answers nothing.
function BBB:HoldPriceSnapshot(snapshot)
    local region = packagedPrices.receiving
    if region == nil or packagedPrices.held ~= nil then return end
    packagedPrices.held = false
    if type(snapshot) == "table" and snapshot.v == 1 and snapshot.region == region
        and validSafeInteger(snapshot.builtAt) and type(snapshot.worlds) == "table"
        and type(snapshot.houses) == "table" then
        packagedPrices.held = snapshot
    end
end

-- A fight held the session's BootyBayBroker Data load: ask again, a frame on.
function BBB:OnPackagedPricesCombatEnded()
    if not packagedPrices.fight then return end
    packagedPrices.fight = false
    packagedPrices.settle(self, sessionDataKey or primeDataKey(self))
end

--- Whether the current realm's delivered prices carry the sold per day estimate at all: the
--- column, never any row's figure, for a list that lays its column once a visit. False behind
--- every read-time choke (currentBucket).
function BBB:SalesEstimatesHeld()
    local ok, bucket = pcall(currentBucket, self)
    if not ok or type(bucket) ~= "table" or type(bucket.fieldCol) ~= "table" then return false end
    return bucket.fieldCol.soldPerDay ~= nil
end

--- The same for the price change's columns, and for the versions of an item with a figure of
--- their own, a delivery's or the player's own scan's: what the tooltip switches of those rows
--- are offered by (Preferences.lua).
function BBB:PriceChangesHeld()
    local ok, bucket = pcall(currentBucket, self)
    local col = ok and type(bucket) == "table" and bucket.fieldCol
    return type(col) == "table" and (col.trend1d or col.trend3d or col.trend7d) ~= nil
end

function BBB:PriceVariantsHeld()
    local ok, bucket = pcall(currentBucket, self)
    local held = ok and type(bucket) == "table" and bucket.variants
    if type(held) == "table" and next(held) ~= nil then return true end
    if type(self.ScanVersionsHeld) ~= "function" or not priceDeliveryEnabled(self) then return false end
    local okOwn, own = pcall(self.ScanVersionsHeld, self)
    return okOwn and own == true
end

-- Value of a named column for an item on the current realm, or nil.
function BBB:GetField(itemId, fieldName)
    if not listableItemId(itemId) then return nil end
    local bucket = currentBucket(self)
    if not bucket then return nil end
    local row = bucket.rows[itemId]
    if not row then return nil end
    local col = bucket.fieldCol[fieldName]
    if not col then return nil end
    -- A file, a paste or a slot may hold anything in a cell: only a whole number from zero
    -- to MAX_COPPER is handed out.
    local cell = row[col]
    if type(cell) ~= "number" or cell ~= cell or cell < 0 or cell > MAX_COPPER
        or cell ~= math.floor(cell) then
        return nil
    end
    return cell
end

-- Convenience accessors (copper) for the current realm, or nil, kept as the published
-- price API. The min buyout is GetPriceRow's arbitrated figure; market value stays the
-- delivered column, because one sweep cannot produce an aggregate.
function BBB:GetMinBuyout(itemId)
    local _, _, _, _, _, buyout = self:GetPriceRow(itemId, nil, OWN_READ)
    return buyout
end

function BBB:GetMarketValue(itemId)
    return self:GetField(itemId, "marketValue")
end

-- When the current realm's delivered price window closes (epoch seconds), or nil
-- when there is no open window. Through currentBucket like every other accessor,
-- so it can never disagree with HasPrices about whether the lane is open.
function BBB:PriceWindowExpiresAt()
    local bucket = currentBucket(self)
    if not bucket then return nil end
    if continuousDelivery(self, bucket) then return nil end
    return bucket.expiresAt
end

-- How long until `endsAt`, in the one phrasing for a window's remainder, with the
-- client's own unit letters (BBB.DurationUnitText). From a day up it is days and hours,
-- the minutes dropped.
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

-- How long the current realm's window has left ("2 h 47 m", "6 d 20 h"), or nil when none
-- is open; for /bbb status. Under a day, whole minutes rounded UP and floored at one minute
-- ("0 m" would read as expired while tooltips still draw); from a day up, days and hours. The second return says whether the window holds rows,
-- from the same bucket, so the two cannot contradict each other.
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

-- The same phrasing over the scan-fresh source's window, or nil when none is open (on
-- Retail too, so the caller need not feature-detect).
function BBB:ScanPriceWindowText()
    local open, endsAt, continuous = scanSourceState(self)
    if not open then return nil end
    if continuous then return nil, true, true end
    if not endsAt then return nil end
    return remainingText(self, endsAt), false
end

-- The next instant the drawable set can change: the EARLIEST open source's deadline, or
-- nil when none is finite; the second return is true only for an explicit open-ended
-- source, the third whether any source is open at all. The bag line, the one persistent
-- price surface, arms one callback for it that recomputes: waking early costs a
-- recompute, waking late left a closed source's figure on screen for hours. Each half
-- resolves through its own choke. BootyBayBroker Data's ceiling is a deadline, and beside
-- it alone a fourth return, true: the data's ages keep counting before it.
function BBB:PriceSurfaceExpiresAt()
    local delivered = self:PriceWindowExpiresAt()
    local bucket, packaged
    if delivered == nil then
        bucket = currentBucket(self)
        if type(bucket) == "table" and bucket.packaged == true then
            delivered = packagedPrices.ceiling(packagedPrices.builtAt)
            packaged = delivered ~= nil
        end
    end
    local scanOpen, scanned, scanContinuous = scanSourceState(self)
    -- The peer source's window is always finite (live lanes § 3), so it is a third
    -- candidate for the earliest deadline on every edition, Forever included.
    local _, _, peerEnds, peerOpen = peerSource(self, nil)
    local earliest = delivered
    if scanned and (earliest == nil or scanned < earliest) then earliest = scanned end
    if peerEnds and (earliest == nil or peerEnds < earliest) then earliest = peerEnds end
    if earliest then
        if packaged then return earliest, false, true, true end
        return earliest, false, true
    end

    -- Why there is no deadline: nil can be a transiently unreadable finite source (the
    -- bag line keeps its fallback poll), true an open-ended source with nothing to poll.
    -- With no source open at all nothing is drawn, and a source opening is announced
    -- (NotifyPriceSourcesChanged, the scan snapshot's listeners).
    local openEnded = continuousDelivery(self, bucket) or (scanOpen and scanContinuous)
    return nil, openEnded and true or false, bucket ~= nil or scanOpen or peerOpen == true
end

-- ── The local-first surfaces' price read ────────────────────────────────────
-- The in-game menus may show prices only through the arbitration the tooltip and bag
-- line share. Each reader below is built on ONE GetPriceRow call, so a menu inherits
-- every window, the scan-fresh source, the Forever continuous path and the kill switch
-- and adds no rule of its own. Which items a menu may price is the CALLER's business
-- (tests/support/price_fence.lua's per-file allowlist): only items the surface is
-- already about, never an arbitrary lookup, save the one browse surface, which lists
-- every item an open source holds through PricedItemIds and still reads each row's
-- figures here.

-- The delivered columns a quote reads, by column NAME, the LAST occurrence winning (the
-- bucket's own rule, so two surfaces cannot read two cells), in one pass: the market
-- value, the auction count, the confidence, the value flags and the last-seen buyout; and,
-- into `trend` where one is handed, the seven sales and trend columns, by name.
local TREND_COLUMNS = { soldPerDay = true, soldPerDayLow = true, soldPerDayHigh = true,
    soldPerDayTier = true, trend1d = true, trend3d = true, trend7d = true }

local function quoteColumns(fields, trend)
    local market, auctions, confidence, flags, seen
    for index, name in ipairs(fields) do
        if name == "marketValue" then market = index
        elseif name == "numAuctions" then auctions = index
        elseif name == "confidence" then confidence = index
        elseif name == "valueFlags" then flags = index
        elseif name == "lastSeenBuyout" then seen = index
        elseif trend and TREND_COLUMNS[name] then trend[name] = index end
    end
    return market, auctions, confidence, flags, seen
end

-- The columns one quote found, refilled per quote (a quote reads none while another is read).
local trendAt = {}

-- A copper cell validated by drawableCopper and above ZERO, or nil: a zero is no more a
-- price than an absent cell.
local function marketCopper(cell)
    local copper = drawableCopper(cell)
    if copper and copper > 0 then return copper end
    return nil
end

-- A delivered row's own min buyout above zero, read by its column's name (the last
-- occurrence, as quoteColumns reads), or nil.
local function rowMinBuyout(fields, row)
    local column
    for index, name in ipairs(fields) do
        if name == "minBuyout" then column = index end
    end
    return column and marketCopper(row[column]) or nil
end

-- The least an item's vendor bound can be, in copper, in the delivery's two tiers: a
-- figure at or under it is never the listing a row calls above its bound.
local SOFT_BOUND_FLOOR, HARD_BOUND_FLOOR = 10000, 2000
-- The listings the delivery takes as a whole market on their count alone.
local WHOLE_MARKET_LISTINGS = 5

-- A WoW Forever row's own verdict on its figures, off its confidence, valueFlags and
-- auction count: `boundFloor`, where a listing is above the item's vendor bound (bit 4),
-- the least that bound can be, so a figure above it may be that listing: every listing
-- at confidence 0, where the row carries no figure, and the dearest at confidence 1; and
-- `disagrees`, where at confidence 1 no listing is corroborated and the row's price is
-- beyond the house's own recent level or the other houses' (bits 8, 16). A whole market
-- that disagrees with nothing is held to no bound: only its dearest listing is over it.
-- Any other row has neither.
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

-- May `buyout` value the item under that verdict? Not where it may be the listing above
-- the bound. Not, under a listed row that disagrees (`dispute` "listed"), above the market
-- value the row publishes in the listings' place, or, where it publishes none, at or above
-- `listing`, the row's own min buyout: a newer reading under it found another listing. And
-- not, as a newer reading beside a disagreeing row nothing lists now ("gone"), at or above
-- that row's market value, the figure in dispute, which is that listing again.
local function buyoutUnsupported(buyout, market, boundFloor, dispute, listing)
    if not buyout then return false end
    if boundFloor and buyout > boundFloor then return true end
    if dispute == "listed" then
        if market then return buyout > market end
        return not (listing and buyout < listing)
    end
    return dispute == "gone" and market ~= nil and buyout >= market
end

-- A delivered row's auction count: a whole number in [0, 2^31) (zero is a count), else nil.
local function auctionCount(cell)
    if type(cell) == "number" and cell >= 0 and cell < 2 ^ 31 and cell == math.floor(cell) then
        return cell
    end
    return nil
end

-- Does that verdict leave the row's market value unsupported: one that may be the
-- listing above the bound, or the last figure of a disagreeing row nothing lists now.
local function marketUnsupported(market, boundFloor, disagrees, notListed)
    return market ~= nil and ((disagrees and notListed)
        or (boundFloor ~= nil and market > boundFloor)) or false
end

-- The delivery's highest confidence: a whole market, or a level the house's own days settle.
local TOP_CONFIDENCE = 3

-- May this item's min buyout be judged against a level at all: only on WoW Forever, and
-- only an item ItemVersionKind reads as "item". A weapon or armor piece's cheapest
-- listing can be its honest price under asking prices that are not, and an item whose
-- class cannot be read is not judged.
local function levelJudged(self, itemId)
    local okVersion, version = pcall(self.GetGameVersion, self)
    if not okVersion or version ~= "forever" or type(self.ItemVersionKind) ~= "function" then
        return false
    end
    local okKind, kind = pcall(self.ItemVersionKind, self, itemId)
    return okKind and kind == "item"
end

-- Is `buyout`, the delivered row's own min buyout, far under that row's market value: a
-- listing to buy, not what the item is worth? Only on WoW Forever, in a row at the top
-- confidence with none of the bits 4, 8 and 16 (under 4 the house's older level stands in
-- for the market value; 8 and 16 are left out only to be safe, since a row of
-- WHOLE_MARKET_LISTINGS or more auctions is served with them clear), whose market value is
-- supported, over at least PRICE_LOW_OUTLIER_MIN_LISTINGS auctions, under
-- PRICE_LOW_OUTLIER_PERCENT of it; never a variant's own row, and only an item levelJudged
-- takes.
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

-- Is `buyout`, the player's sweep's min buyout, far under `level`, that sweep's own level
-- for the item (ScanPriceFor), by the same share: `farUnder, level`. The level comes back
-- only where the delivered row's own verdict would not refuse it as a min buyout, so a
-- figure the row's bound or dispute leaves unsupported never values the item.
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

-- A stamp a quote may carry: `validExpiry`'s shape (a positive safe integer of epoch
-- seconds), which is the class every price stamp in this file is held to.
local function quoteStamp(stamp)
    if validExpiry(stamp) then return stamp end
    return nil
end

-- A stamp that is readable AND not ahead of the clock, or nil: the test the
-- tooltip's `priceAge` applies to each of a finite delivery's two stamps on its own.
local function pastQuoteStamp(self, stamp)
    stamp = quoteStamp(stamp)
    if not stamp then return nil end
    local now = self:ServerNow()
    if type(now) ~= "number" or now ~= now or stamp > now then return nil end
    return stamp
end

-- When this realm's finite delivery arrived, only where no observation instant dates it:
-- the stamp ItemPriceQuote hands PriceAgeText as `fetchedAt`, by the same rule. Nil for
-- a continuous delivery, a dated one, or no open delivery.
function BBB:DeliveredFetchedAt()
    local bucket = currentBucket(self)
    if not bucket or continuousDelivery(self, bucket) then return nil end
    if pastQuoteStamp(self, bucket.observedAt) then return nil end
    return pastQuoteStamp(self, bucket.downloadTime)
end

--- When the newest price held for this realm was read, whichever open source holds it: the
--- delivery's newest reading (its arrival where nothing dates it), BootyBayBroker Data's, the
--- player's own scan or a guildmate's; nil where none holds a price. A stamp, never a figure:
--- the automatic scan waits for the player's rest by it (ScanRest.lua).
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

-- When the delivered half of a quote was observed: a continuous delivery's per-item
-- instant, else a finite one's observedAt. Never downloadTime, which is when the chunk
-- was fetched: the server omits observedAt exactly when no clock dates the rows.
local function deliveredQuoteStamp(self, continuous, itemObservedAt, observedAt)
    if continuous then return quoteStamp(itemObservedAt) end
    return pastQuoteStamp(self, observedAt)
end

--- One item's price, as the in-game menus read it: nil, or
---   { buyout, market, fromScan, asOf, source, marketAsOf, marketSource,
---     deliveredOpen, scanOpen, peerOpen, fromPeer, peerFrom }
--- * `buyout` — the ARBITRATED min buyout in copper, above zero or nil;
--- * `market` — the DELIVERED market value in copper, above zero or nil;
--- * `fromScan`, `asOf`, `source` — provenance of the LEADING figure (the buyout, else
---   the market value): `source` "scan", "delivered", "continuous" (a WoW Forever
---   source with no window) or "peer"; nil when the item has no figure;
--- * `marketAsOf` / `marketSource` — the market value's own provenance;
--- * `fetchedAt` — when a finite delivery with no observation instant was fetched: it
---   dates no figure, and PriceAgeText words it as the delivery's arrival;
--- * `deliveredOpen` / `scanOpen` / `peerOpen` — the sources open for this read, so a
---   total can refuse when one closes mid-walk (Bags.lua's rule);
--- * `fromPeer`, `peerFrom` — the buyout is a guildmate's or groupmate's scan, and
---   whose;
--- * `ownBuyout`, `ownFromScan`, `ownSource`, `ownAsOf` — the same four answers with
---   the peer source left out: the min buyout the delivery and the player's own sweep
---   arbitrate, and the provenance of the figure that leads without a peer's. Another
---   player's figure is shown and named, never acted on, so a caller that moves money
---   reads these wherever `fromPeer` is true, or the quote they lead (OwnItemPriceQuote);
--- * `rowSource` / `rowAsOf` — the delivered row's own provenance ("continuous" or
---   "delivered", and its stamp) whenever the bucket holds the row, whichever figure
---   leads: what `auctions` and `lastSeen` are dated by; `rowFromScan` true where they are
---   the player's own scan's instead (a variant its scan priced);
--- * `auctions` — the delivered row's auction count, a whole number in [0, 2^31) (zero
---   is a count), else nil; for a variant the player's own scan priced, that scan's;
--- * `notListed` — a WoW Forever row carries the not-listed verdict (valueFlags bit 32);
--- * `buyoutUnsupported` / `ownBuyoutUnsupported`, `marketUnsupported` — the delivered
---   row's own verdict (rowVerdict) says nothing supports `buyout` (`ownBuyout`), or
---   `market`, as what the item is worth. A buyout: one that may be the listing above
---   the item's vendor bound, or, under a listed row that disagrees with the house's
---   level, one above the market value published in the listings' place (where none is,
---   any but a newer reading under the row's own min buyout, another listing), or a newer
---   reading at or above the market value of a disagreeing row nothing lists now (that
---   listing again). A market value: one that may be that listing, or the last figure of a
---   disagreeing row nothing lists now, which is the figure in dispute. Both figures
---   stay on the quote as what the house showed, which a tooltip draws and a post
---   undercuts; ItemUnitValue is what reads these, and a copy that leads with
---   `ownBuyout` values by `ownBuyoutUnsupported`;
--- * `buyoutFarUnder` / `ownBuyoutFarUnder` — on WoW Forever, `buyout` (`ownBuyout`) is far
---   under its own reading's level: the delivered row's min buyout under that row's
---   supported market value (farUnder), or the player's sweep's under the sweep's own
---   level for the item (sweepFarUnder). A listing to buy, which still undercuts and values
---   the item only through `buyoutLevel`. A peer's figure is never judged against a level:
---   on a peer-led quote `ownBuyout` is, and a peer's `buyout` at or under a far-under
---   `ownBuyout` takes that verdict but no level, while one over it is left as it is;
--- * `buyoutLevel` / `ownBuyoutLevel` — that sweep's level, where its min buyout is far
---   under it and the delivered row's own verdict would not refuse the level as a min
---   buyout: what the item is worth in the min buyout's place, dated as the sweep is. Never
---   `buyoutLevel` on a peer-led quote, whose leading figure is dated as the peer's;
--- * `soldPerDay`, `soldPerDayLow`, `soldPerDayHigh`, `soldPerDayTier`, `trend1d`, `trend3d`,
---   `trend7d` — the delivered row's sales and trend cells where they are numbers, dated as
---   `auctions` is; display only, worded by SalesTrendRows and, for a list row,
---   SoldPerDayCell (which hold what draws), and no price, total, mark, sort or decision
---   reads them;
--- * `lastSeen` — that row's last-seen buyout in copper, only where the tooltip draws its
---   last-seen line: the verdict, a figure of at least one copper, a confidence above
---   zero, no buyout leading, a market value, and the row's own stamp at or before now;
--- * `variantExact` — the figures are the price variant's `variant` names (GetPriceRow's
---   rule), its delivered row's, dated by that row's own instant and judged by no row
---   verdict, or the player's own scan's (`fromScan`); false where the quote is the base
---   item's;
--- * `packaged` — true where the delivered half is BootyBayBroker Data's, else absent:
---   `market`, the row's cells, and `buyout` and `ownBuyout` wherever neither the player's
---   sweep nor a peer's scan leads them. Shown and named as a delivery's, never the player's
---   own where a rule says so (MarketDeals.lua, PriceAlerts.lua). A sweep of the player's
---   newer than its row is judged by that row's confidence-0 bound alone.
--- NIL EXACTLY WHEN NO SOURCE IS OPEN; an open source that prices neither figure
--- answers a quote with both nil ("no price for this item" differs from "no prices
--- here now").
--- `into`, optional: a caller-owned table refilled and answered instead of a new one,
--- for a walk that reads each quote before asking for the next (Bags.lua's tally).
--- `variant`, optional: a WoW Forever price variant (Containers.PriceVariantOf).
function BBB:ItemPriceQuote(itemId, into, variant)
    -- The kill switch first: a switched-off client makes no price call at all.
    if not priceDeliveryEnabled(self) then return nil end
    if type(self.GetPriceRow) ~= "function" then return nil end
    local row, fields, _, downloadTime, observedAt, buyout, fromScan, scanAt, _,
        deliveredOpen, scanOpen, itemObservedAt, deliveredContinuous, scanContinuous,
        fromPeer, peerAt, _, peerOpen, peerFrom, ownBuyout, ownFromScan, variantExact,
        scanLevel, packaged, scanAuctions = self:GetPriceRow(itemId, variant, OWN_READ)
    if not (deliveredOpen or scanOpen or peerOpen) then return nil end
    local quote = into
    if type(quote) == "table" then
        quote.deliveredOpen = deliveredOpen and true or false
        quote.scanOpen = scanOpen and true or false
        quote.peerOpen = peerOpen and true or false
        quote.fromScan, quote.fromPeer = false, false
        quote.buyout, quote.market, quote.marketSource, quote.marketAsOf = nil, nil, nil, nil
        quote.fetchedAt, quote.source, quote.asOf, quote.peerFrom = nil, nil, nil, nil
        quote.auctions, quote.rowSource, quote.rowAsOf, quote.lastSeen = nil, nil, nil, nil
        quote.rowFromScan = nil
        quote.notListed = false
        quote.soldPerDay, quote.soldPerDayLow, quote.soldPerDayHigh = nil, nil, nil
        quote.soldPerDayTier = nil
        quote.trend1d, quote.trend3d, quote.trend7d = nil, nil, nil
        quote.variantExact = variantExact == true
        quote.packaged = packaged == true or nil
        quote.ownBuyout, quote.ownFromScan, quote.ownSource, quote.ownAsOf = nil, false, nil, nil
        quote.buyoutUnsupported, quote.ownBuyoutUnsupported = false, false
        quote.marketUnsupported = false
        quote.buyoutFarUnder, quote.ownBuyoutFarUnder = false, false
        quote.buyoutLevel, quote.ownBuyoutLevel = nil, nil
    else
        quote = {
            deliveredOpen = deliveredOpen and true or false,
            scanOpen = scanOpen and true or false,
            peerOpen = peerOpen and true or false,
            fromScan = false,
            fromPeer = false,
            notListed = false,
            variantExact = variantExact == true,
            packaged = packaged == true or nil,
            ownFromScan = false,
            buyoutUnsupported = false,
            ownBuyoutUnsupported = false,
            marketUnsupported = false,
            buyoutFarUnder = false,
            ownBuyoutFarUnder = false,
        }
    end
    if type(buyout) == "number" and buyout > 0 then quote.buyout = buyout end
    local seenCol, confidence, flags
    local boundFloor, disagrees = nil, false
    if type(row) == "table" and type(fields) == "table" then
        local marketCol, auctionsCol, confidenceCol, flagsCol
        for name in pairs(TREND_COLUMNS) do trendAt[name] = nil end
        marketCol, auctionsCol, confidenceCol, flagsCol, seenCol = quoteColumns(fields, trendAt)
        confidence, flags = confidenceCol and row[confidenceCol], flagsCol and row[flagsCol]
        for name, column in pairs(trendAt) do
            local cell = row[column]
            if type(cell) == "number" then quote[name] = cell end
        end
        quote.market = marketCol and marketCopper(row[marketCol]) or nil
        quote.rowSource = deliveredContinuous and "continuous" or "delivered"
        quote.rowAsOf = deliveredQuoteStamp(self, deliveredContinuous, itemObservedAt,
            observedAt)
        quote.auctions = auctionCount(auctionsCol and row[auctionsCol])
        quote.notListed = deliveredContinuous and notListedFlags(flags) or false
        if deliveredContinuous then
            boundFloor, disagrees = rowVerdict(confidence, flags, quote.auctions)
        end
    end
    if quote.market then
        quote.marketSource = deliveredContinuous and "continuous" or "delivered"
        quote.marketAsOf = deliveredQuoteStamp(self, deliveredContinuous, itemObservedAt,
            observedAt)
    end
    if deliveredOpen and not deliveredContinuous and not pastQuoteStamp(self, observedAt) then
        quote.fetchedAt = pastQuoteStamp(self, downloadTime)
    end
    if quote.buyout and fromPeer then
        quote.fromPeer = true
        quote.source = "peer"
        quote.asOf = quoteStamp(peerAt)
        quote.peerFrom = peerFrom
        if type(ownBuyout) == "number" and ownBuyout > 0 then quote.ownBuyout = ownBuyout end
        if quote.ownBuyout and ownFromScan then
            quote.ownFromScan = true
            quote.ownSource = scanContinuous and "continuous" or "scan"
            quote.ownAsOf = quoteStamp(scanAt)
        elseif quote.ownBuyout or quote.market then
            quote.ownSource = deliveredContinuous and "continuous" or "delivered"
            quote.ownAsOf = deliveredQuoteStamp(self, deliveredContinuous, itemObservedAt,
                observedAt)
        end
    else
        if quote.buyout and fromScan then
            quote.fromScan = true
            quote.source = scanContinuous and "continuous" or "scan"
            quote.asOf = quoteStamp(scanAt)
        elseif quote.buyout or quote.market then
            quote.source = deliveredContinuous and "continuous" or "delivered"
            quote.asOf = deliveredQuoteStamp(self, deliveredContinuous, itemObservedAt,
                observedAt)
        end
        quote.ownBuyout, quote.ownFromScan = quote.buyout, quote.fromScan
        quote.ownSource, quote.ownAsOf = quote.source, quote.asOf
    end
    -- A variant the player's own scan answered: its auctions are that scan's.
    if quote.fromScan and variantExact then
        quote.auctions = auctionCount(scanAuctions)
        quote.rowSource, quote.rowAsOf, quote.rowFromScan = quote.source, quote.asOf, true
    end
    -- How a disagreeing row holds a buyout beside it (buyoutUnsupported): its own listed
    -- verdict, and for a newer reading (the player's sweep, a peer's) beside a row nothing
    -- lists now, that row's last figure.
    local rowDispute, newerDispute, listing = nil, nil, nil
    if disagrees then
        rowDispute = not quote.notListed and "listed" or nil
        newerDispute = quote.notListed and "gone" or "listed"
        listing = rowMinBuyout(fields, row)
    end
    -- The player's own sweep newer than a BootyBayBroker Data row supersedes the listings that
    -- row judged: only the item's confidence-0 bound holds it.
    local scanFloor, scanDispute = boundFloor, newerDispute
    if packaged and (itemObservedAt == nil
        or (quoteStamp(scanAt) ~= nil and scanAt > itemObservedAt)) then
        scanFloor, scanDispute = confidence == 0 and boundFloor or nil, nil
    end
    if boundFloor or disagrees then
        local market = quote.market
        quote.marketUnsupported = marketUnsupported(market, boundFloor, disagrees,
            quote.notListed)
        local floor, dispute = boundFloor, rowDispute
        if quote.fromScan then
            floor, dispute = scanFloor, scanDispute
        elseif quote.fromPeer then
            dispute = newerDispute
        end
        quote.buyoutUnsupported = buyoutUnsupported(quote.buyout, market, floor, dispute, listing)
        floor, dispute = boundFloor, rowDispute
        if quote.ownFromScan then floor, dispute = scanFloor, scanDispute end
        quote.ownBuyoutUnsupported = buyoutUnsupported(quote.ownBuyout, market, floor, dispute,
            listing)
    end
    -- Each reading's figure is judged against that reading's own level, never another's:
    -- the delivered row's against its market value, the sweep's against its own listings.
    -- A peer's figure is never judged against a level.
    if quote.fromPeer then
        if quote.ownFromScan then
            quote.ownBuyoutFarUnder, quote.ownBuyoutLevel = sweepFarUnder(self, itemId, quote,
                quote.ownBuyout, scanLevel, scanFloor, scanDispute, listing)
        elseif deliveredContinuous then
            quote.ownBuyoutFarUnder = farUnder(self, itemId, quote, quote.ownBuyout, confidence,
                flags)
        end
        -- A peer's figure at or under a far-under own one is that listing or a cheaper one,
        -- read later: it values nothing. The own level stays on the own figures, since a
        -- min-buyout value is named by the leading figure's source and age, the peer's.
        if quote.ownBuyoutFarUnder and quote.buyout <= quote.ownBuyout then
            quote.buyoutFarUnder = true
        end
    elseif quote.fromScan then
        quote.buyoutFarUnder, quote.buyoutLevel = sweepFarUnder(self, itemId, quote,
            quote.buyout, scanLevel, scanFloor, scanDispute, listing)
        quote.ownBuyoutFarUnder, quote.ownBuyoutLevel = quote.buyoutFarUnder, quote.buyoutLevel
    elseif deliveredContinuous then
        quote.buyoutFarUnder = farUnder(self, itemId, quote, quote.buyout, confidence, flags)
        quote.ownBuyoutFarUnder = quote.buyoutFarUnder
    end
    -- Tooltip.lua's addLastSeenLine rule, arm for arm (a seeded case holds the two
    -- equal): only under a promoted market value, since a buyout that leads is itself
    -- the listing the figure would deny. itemObservedAt is the row's own stamp,
    -- validated at or before now, and present only on a continuous delivery.
    if quote.notListed and quote.buyout == nil and quote.market and itemObservedAt ~= nil then
        local seen = seenCol and drawableCopper(row[seenCol])
        if type(confidence) == "number" and confidence > 0 and seen and seen >= 1 then
            quote.lastSeen = seen
        end
    end
    return quote
end

--- The same quote with other players' figures left out, for a caller whose figure moves money
--- (a post price, a buy cap, a sale's verdict, the Sell slot's price): ItemPriceQuote's answer
--- where no guildmate's or groupmate's scan leads it, else a copy whose min buyout, source,
--- age and verdicts (`buyoutUnsupported`, `buyoutFarUnder`, `buyoutLevel`) are the `own*`
--- half's, marked `peerLed`. Nil exactly where ItemPriceQuote is. `variant` is
--- ItemPriceQuote's; `held`, optional: the quote ItemPriceQuote or ItemUnitValue already
--- answered for the same item and variant, answered from instead of a second read.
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

--- Whether a quote the caller already holds is one seller's price: a price variant's the
--- player's own scan read off fewer than two auctions, which nothing else has weighed. A
--- caller that writes or posts a price leaves such a one for the player to take.
function BBB:QuoteOfOneSeller(quote)
    return type(quote) == "table" and quote.rowFromScan == true
        and (tonumber(quote.auctions) or 1) < 2
end

--- When the figure `basis` names in a quote from ItemPriceQuote was read, for ordering
--- figures by age: the market value's own stamp for "market", the delivered row's for
--- "row" (its auction count), else the leading figure's. A finite delivery with no
--- observation instant falls back to when it was fetched, an upper bound on when its
--- rows were read: a figure dated before the fetch still names itself oldest. nil when
--- unstateable.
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

--- Whether a quote the caller already holds shows a listing cheaper than `unitCopper` by
--- more than `marginCopper` (zero when nil): `figure, stamp` (the min buyout and when it
--- was read), else nil. Only the peer-free min buyout counts, only where the row's own
--- verdict supports it, read within HELD_VERDICT_MAX_AGE_SECONDS, on Retail or WoW
--- Forever, and never at a WoW Forever goblin house, which the faction market's figures
--- do not describe. The figure includes the player's own listings. Whether the quote
--- describes the caller's exact version of the item is the caller's to settle.
function BBB:PriceQuoteShowsCheaper(quote, unitCopper, marginCopper)
    local verdict, figure, at = self:PriceQuoteHeldVerdict(quote, unitCopper, marginCopper)
    if verdict ~= "undercut" then return nil end
    return figure, at
end

--- The same reading as one word for a listing at `unitCopper`: `verdict, figure, stamp`.
--- `undercut` (cheaper by more than the margin), `near` (cheaper by no more than it),
--- `lowest` (no cheaper figure), `stale` (a figure read more than
--- HELD_VERDICT_MAX_AGE_SECONDS ago), `none` (no figure held at all), or nil where this
--- client or house is not judged, no supported min buyout is held beside another figure,
--- the figure is undated or the arguments do not read.
function BBB:PriceQuoteHeldVerdict(quote, unitCopper, marginCopper)
    if type(quote) ~= "table" or type(unitCopper) ~= "number" then return nil end
    local unit = drawableCopper(unitCopper)
    if not unit or unit <= 0 then return nil end
    local margin = 0
    if marginCopper ~= nil then
        margin = type(marginCopper) == "number" and drawableCopper(marginCopper) or nil
        if not margin then return nil end
    end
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
        -- A figure held with nothing to judge an undercut by is unjudged, never unpriced.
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
    if figure + margin < unit then return "undercut", figure, at end
    if figure < unit then return "near", figure, at end
    return "lowest", figure, at
end

--- What one of this item is WORTH in copper, and which figure said so: the arbitrated
--- min buyout above zero, else the delivered market value above zero, each unless the
--- delivered row's own verdict says nothing supports it (`buyoutUnsupported`,
--- `marketUnsupported`); a min buyout far under its own reading's level
--- (`buyoutFarUnder`) gives way to that sweep's level (`buyoutLevel`), else to the market
--- value; else nil. Returns
--- `copper, basis, quote` (basis "buyout" or "market"; a level is "buyout", the sweep's
--- own figure, sourced and dated as the quote's leading one); `nil, nil, quote` when an
--- open source prices neither. The one value rule: the bag total and every menu value
--- read it, by the copper it returns, never the quote's `buyout`. `into` and `variant`
--- are ItemPriceQuote's. `basis` "market" asks the same figures in the other order: the
--- market value where the row's verdict supports it, else the min buyout arm as above;
--- any other `basis` is the rule above unchanged. Either way the basis returned names
--- the figure that priced the item.
function BBB:ItemUnitValue(itemId, into, variant, basis)
    local quote = self:ItemPriceQuote(itemId, into, variant)
    if not quote then return nil end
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

-- The CONTINUOUS source's age sentence, shared by the tooltip and every surface.
-- Continuous rows never expire, so an observation can be days old; the age is written
-- in the client's own unit letters, and an unreadable stamp or clock reads "unknown"
-- rather than vanishing (on a surface with no expiry, the age is the only freshness
-- claim). TICKING_AGE refreshes every second; STILL_AGE (two units, never seconds) is
-- for a line painted once.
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
    -- Under a minute "just now" (it keeps ticking); past that the shared ticking span.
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

-- A FINITE source's age through Core.lua's ScanAgeText, or nil: a NaN, zero or future
-- stamp is refused rather than rendered as "unknown".
local function finiteAge(self, stamp)
    if type(self.ScanAgeText) ~= "function" then return nil end
    if type(stamp) ~= "number" or stamp ~= stamp or stamp <= 0 then return nil end
    local now = self:ServerNow()
    if type(now) ~= "number" or now ~= now or stamp > now then return nil end
    return self:ScanAgeText(stamp)
end

--- The source-and-age sentence for a quote from ItemPriceQuote, or nil. Returns `text,
--- ticking` (true for the continuous form while its stamp reads: its seconds count up,
--- so the surface refreshes it each second). `figure` nil/"buyout" describes the
--- leading figure, "market" the market value's own provenance, "row" the delivered
--- row's (what dates its auction count).
---   continuous  "updated 3 m 12 s ago" / "your scan · …"
---   scan        "your scan · updated 3 h ago"
---   peer        "Mizeguy's scan · updated 12 m ago"
---   delivered   "updated 3 h ago", or "delivered 3 h ago" from `fetchedAt` alone
--- `still` (true) is for a sentence painted once: the continuous form counts minutes
--- at most and answers `ticking` false. A deadline is PriceSurfaceExpiresAt's.
--- `bare` (true) is the still sentence without its verb, for a cell under a column
--- that already says "Updated": "2 m ago", "just now", "your scan · 2 m ago",
--- "Mizeguy's scan · 12 m ago". It implies `still`. A delivery dated only by its fetch
--- keeps "delivered": that age is when it arrived, never when the market was read.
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
        -- Whose scan it was is part of the provenance: another player's reading, named.
        local from = type(quote.peerFrom) == "string" and BBB.SafeEcho(quote.peerFrom, 48) or ""
        if from == "" then return nil end
        if bare then
            return BBB.FormatLabel("CRAFT_AGE_PEER", "%s's scan · %s", from, age), false
        end
        return BBB.FormatLabel("TOOLTIP_PEER_AGED", "%s's scan · updated %s", from, age), false
    end
    if source == "scan" then
        if bare then
            -- The span on ScanAgeText's own rung, in the scan row's words, possessive kept.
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

-- The client's own localized coin mark (GOLD/SILVER/COPPER_AMOUNT_SYMBOL: "G/S/K" on
-- deDE, "з/с/м" on ruRU), or nil for anything but a non-empty string, so FormatMoney
-- falls through to its locale key (whose enUS value is the same letter). Read at call
-- time: this file loads before Locales\enUS.lua.
local function clientMoneySymbol(globalName)
    local symbol = rawget(_G, globalName)
    if type(symbol) == "string" and symbol ~= "" then return symbol end
    return nil
end

-- Copper -> "12g 34s 56c" in the client's own unit marks, or nil for anything that is
-- not a finite, non-negative amount within MAX_COPPER. TOTAL: every value comes off
-- disk, so a string, table, NaN or 1e999 answers nil rather than throwing out of a
-- tooltip hook or a slash handler, and "no value" never becomes "0g 0s 0c".
-- Returns `text, copper, gold, silver, copperRemainder`: the validated floored amount
-- and the one split into denominations every renderer takes instead of recomputing.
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

-- One denomination as digits plus the client's coin texture (`|T…|t` markup, expanded
-- by every FontString, so nothing to feature-detect). Gold is digit-grouped here, the
-- display form only: FormatMoney's text is parsed back by ParseMoneyText, which reads a
-- comma but not a German ".".
local function coin(value, denomination)
    local digits = ("%d"):format(value)
    if denomination == "Gold" and value >= 1000 and type(BBB.GroupDigits) == "function" then
        local ok, grouped = pcall(BBB.GroupDigits, digits)
        if ok and type(grouped) == "string" then digits = grouped end
    end
    return ("%s|TInterface\\MoneyFrame\\UI-%sIcon:0:0:2:0|t"):format(digits, denomination)
end

-- Money as coin textures, from FormatMoney's validated split (FormatMoney runs FIRST and
-- is the validator: a refused value returns nil before any arithmetic). Not the
-- client's GetCoinTextureString, which drops every zero denomination ("1g 18s" for
-- 1g 18s 0c). The rule: leading zero denominations are dropped (5099 is "50s 99c");
-- copper is ALWAYS shown, even at zero (a missing third denomination leaves the reader
-- guessing, and on an auction house that decides an undercut); an interior zero is
-- never skipped (10000 is "1g 0s 0c"). Shared by Tooltip.lua and Bags.lua. The one
-- exception is the confirmation bar's labelled total, which drops a zero copper coin only
-- where its word would not fit otherwise (Confirm.lua wholeSilverMoney).
function BBB:FormatMoneyIcons(copper)
    -- The string is discarded here (chat's form) but still says "accepted".
    local text, _, gold, silver, coppers = self:FormatMoney(copper)
    if not text then return nil end
    -- BBB.FormatMoney is a field another addon can replace; a one-return replacement
    -- keeps the plain string and loses only the icons.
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

-- Money in a chat sentence: FormatMoneyIcons' rule in FormatMoney's coin letters ("2s 60c",
-- never "0g 2s 60c"), the gold grouped as the coin form's is. nil for whatever FormatMoney
-- refuses. FormatMoney's three-part form stays for what reads it back (ParseMoneyText).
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

-- ── Money typed by the player: the formatter's inverse ─────────────────────
-- The menus take money from the keyboard. Accepted: bare copper ("124005");
-- denominations in any order, each once, spaces optional ("12g 40s 5c", "12g5c"); the
-- client's own unit marks, the locale table's and the English letters (ASCII
-- case-insensitive); the coin textures FormatMoneyIcons renders; digit grouping in the
-- gold count ("1,234g"). Refused rather than guessed: a decimal point (a comma is a
-- decimal mark in half the shipped locales), a negative, a unit twice, a bare number
-- beside a unit, and anything past MAX_COPPER.

-- The unit marks for one parse (client, locale, English; lower-cased where ASCII),
-- resolved at call time.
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
    -- Longest first, so a two-byte Cyrillic mark is never read as a prefix of a
    -- longer one and "k" never shadows a mark that begins with it.
    table.sort(marks, function(a, b) return #a.text > #b.text end)
    return marks
end

local COIN_SCALE = { gold = 10000, silver = 100, copper = 1 }

--- Copper for a string the player typed (or a number), or nil when it is not money
--- this parser can read with certainty. Never raises.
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
            -- A comma groups thousands; anything else about it is refused: one to
            -- three digits, then groups of exactly three.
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
                -- A bare number is copper only when it is the whole input.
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

-- Record the current character's region/realm/faction/version into SavedVariables so
-- the desktop helper knows which price keys to pull. Called on PLAYER_LOGIN, from
-- OnEnable, on the faction pick and on the identity settle (Core.lua); idempotent.
-- Nothing is written until the client has named its build: the version is the
-- desktop's only authority for a Classic install's keys, and the build also shapes the
-- KEY, so a row written during the silence would stay beside the healed one.
function BBB:RecordRealm()
    -- The character file's own record of its realm (Identity.lua, Retail and WoW Forever):
    -- never uploaded, so ahead of every consent and registry gate.
    if type(self.RecordIdentityWitness) == "function" then
        pcall(self.RecordIdentityWitness, self)
    end
    if not (self.db and self.db.global) then return end
    -- The ruleset re-check first, before the prime overwrites the session's record of
    -- the ruleset it was keyed under: a contradiction resets and re-runs this function
    -- against the live reading, so this call writes nothing.
    if not self:ConfirmRulesetKey() then return end
    -- Refresh the session's data key memo before the consent returns below: the price
    -- path is a separate axis from the registry.
    primeDataKey(self)
    -- Nothing written until the build is read (see the header).
    self:GetGameVersion()
    if BBB.INTERFACE == nil then return end
    -- Market-lane data (which markets this account plays): consent is re-asked at write
    -- time, and a market revocation clears it (Core:ApplyCollectionPolicy).
    if not self:MarketCollectionConsented() then return end
    -- The fail-closed upload region: a registry row drives a network request in the
    -- helper, so it never takes GetRegionKey's display fallback.
    local region = self:GetUploadRegionKey()
    if not region then return end
    -- And the key about to be written, like every other persisted key.
    if not self:ConfirmRulesetKey(region) then return end
    -- Not gated on a price pool (Constants:HasPricePool): the desktop reads the whole
    -- registry (savedvars `read_realms`, behind sync.rs `carry_lane_for_install` and the
    -- price plan) and decides per row what an unserved entry means.

    -- Realm identity fails closed: a display placeholder would enter this append-only
    -- registry and be polled forever.
    local realm = self:GetUploadRealmName()
    if not realm then return end
    local faction = self:GetFactionKey()
    local realmKey = realm

    local realms = self:GlobalTable("realms")
    if not realms then return end
    if self.IS_CLASSIC then
        -- Classic houses are faction-split: a Neutral character (a Pandaren before the
        -- pick, or an unreadable faction) has no pool, and a <Realm>-Neutral row would
        -- be polled forever. Retail keys carry no faction.
        if faction ~= "Alliance" and faction ~= "Horde" then return end
        realmKey = realm .. "-" .. faction
        -- Self-heal a registry poisoned before the faction pick.
        realms[region .. "/" .. realm .. "-Neutral"] = nil
    end
    local key = region .. "/" .. realmKey
    -- What this key held before THIS session first wrote it, for RetractRulesetRealms.
    if sessionRealmPrior[key] == nil then sessionRealmPrior[key] = realms[key] or false end

    realms[key] = {
        region = region,
        realm = realm,
        faction = faction,
        gameVersion = self:GetGameVersion(),
        dataKey = key,
        -- The account/consent epoch, so a registry written under a previous account
        -- does not steer the next one's price plan (an account switch alone clears
        -- nothing). The desktop filters on it in savedvars::read_realms; a row with no
        -- stamp (an older addon) is admitted, a present but invalid one dropped.
        collectionGeneration = self:CollectionGeneration(),
        -- Omitted rather than 0 when the client publishes no clock, matching the
        -- rule the scan envelope's scannedAt already follows.
        lastSeen = self:ServerNow(),
    }
    self:PruneRealms(key)
end

-- Distinct realm keys retained in db.global.realms; past it the least-recently-seen
-- entry goes. Generous for real accounts, and cheap against the SavedVariables budget
-- Collectors.lua documents; change it against that sum.
BBB.REALMS_MAX = BBB.REALMS_MAX or 50

-- Bound db.global.realms to BBB.REALMS_MAX keys, evicting the least-recently-seen entry
-- and NEVER `keepKey` (the key just written). A missing or non-finite lastSeen sorts
-- oldest: NaN compares false both ways and `1/0` newest forever, so either would make a
-- poisoned row immortal and evict a real realm (one the price plan then drops).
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
