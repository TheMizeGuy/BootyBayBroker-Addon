-- ScanStore.lua — the scan export store every scan lane writes through: the row
-- containers and their readers, the packed writer and its digest, StoreExport and its
-- retention (PruneExports, the Hardcore retraction), the record-writer seam (`records`,
-- ReplicateScan.lua's only route to disk) and the verdict of the sweep that just ended.
-- Loaded ahead of ScanPrices.lua, Scanner.lua and ReplicateScan.lua.
-- Invariant: the export is a plain Lua table the desktop parses without a VM
-- (savedvars.rs). A Retail sweep never reaches it: StoreExport keeps every write a
-- client reading `retail` makes in the local store (localStoreOnly).
-- Invariant: nothing that writes an export or hears one written is a field of BBB, the
-- table AceAddon answers to any addon by name. The writers reach the scan files through
-- `shared` alone.

local _, BBB = ...

-- What the scan files share, filled in by each in load order: the writers, the listener
-- registry and ScanPrices.lua's bookkeeping. On BBB only while those files load:
-- ScanSeal.lua, listed after every one of them wherever this file loads, takes it off. Not
-- an API: no other file names it.
local shared = {}
BBB._scanShared = shared

local floor = math.floor

-- Client row budget, from what the SavedVariables file can hold: WoW loads the account
-- file as one PUC 5.1 chunk whose constant table holds at most 262,143 distinct literals,
-- and past it the file fails to compile and AceDB resets every export. A flat row spends
-- a slot per distinct number, a packed chunk one slot, so StoreExport writes packed
-- whenever the helper reads it (docs/addon-design.md decision 19). Per-sweep caps: 40,000
-- rows on the loading clients, and on Forever what the desktop app reads (foreverFigure),
-- read at call time; the aggregate is four packed sweeps on the loading clients and two
-- 200,000-row sweeps of weight on Forever, whatever the cap: the sweep just written is
-- kept whole past it (PruneExports), so the file holds two such sweeps or one larger one
-- (decision 19).
-- defaultScanMaxRows() answers the per-sweep cap, defaultScanMaxRows(true) the aggregate.
local defaultScanMaxRows
do
    local SCAN_LOADING_MAX_ROWS = 40000
    -- What every desktop app reads whole, and the unit of Forever's aggregate.
    local SCAN_FOREVER_MAX_ROWS = 200000
    -- Whole packed sweeps the aggregate holds by default.
    local SCAN_LOADING_AGGREGATE_SWEEPS = 4
    local SCAN_FOREVER_AGGREGATE_SWEEPS = 2
    -- A Forever export's cap is what the desktop app reads. One that reads the stamp a sweep
    -- past SCAN_FOREVER_MAX_ROWS carries (BBB.SCAN_SV_SCHEMA_LARGE, desktop app 1.47.1 on)
    -- takes BBB:HelperMaxScanRows: the figure it names, else 200,000, since it learns the
    -- website's figure from an uploaded scan's answer. Any other app reads 200,000: it cuts a
    -- larger file at 200,000 rows in file order and skips a stamped one whole, so more rows
    -- would turn its partial upload into none (an install no desktop app writes reads as
    -- one). A visit that writes no export takes no cap (ReplicateScan.lua beginVisit).
    local function foreverFigure()
        local ok, figure = pcall(function()
            local large = BBB.SCAN_SV_SCHEMA_LARGE
            if type(large) ~= "number" or type(BBB.HelperMaxSvSchema) ~= "function"
                or type(BBB.HelperMaxScanRows) ~= "function"
                or BBB:HelperMaxSvSchema() < large
            then
                return nil
            end
            return BBB:HelperMaxScanRows()
        end)
        if ok and type(figure) == "number" then return figure end
        return SCAN_FOREVER_MAX_ROWS
    end
    defaultScanMaxRows = function(aggregate)
        local forever = BBB:GetGameVersion() == "forever"
        if aggregate then
            return forever and SCAN_FOREVER_MAX_ROWS * SCAN_FOREVER_AGGREGATE_SWEEPS
                or SCAN_LOADING_MAX_ROWS * SCAN_LOADING_AGGREGATE_SWEEPS
        end
        return forever and foreverFigure() or SCAN_LOADING_MAX_ROWS
    end
end
-- What one flat (or nested) row costs the aggregate, in packed rows (the byte ratio):
-- four loading-client sweeps weigh one flat sweep.
local EXPORT_FLAT_ROW_WEIGHT = 4
-- An unresolved interface is not an Era answer: publish the defaults only for a known
-- client; readers resolve them after identity settles. The aggregate is a weight in
-- packed rows, so an override of 40,000 holds 10,000 flat rows. Retail writes no export,
-- so it publishes neither, and Forever's per-sweep cap follows APP_INFO, which loads after
-- this file, so it stays unset there and every reader takes the call-time default.
if BBB.INTERFACE and BBB:GetGameVersion() ~= "retail" then
    if BBB:GetGameVersion() ~= "forever" then
        BBB.SCAN_MAX_ROWS = BBB.SCAN_MAX_ROWS or defaultScanMaxRows()
    end
    BBB.SCAN_EXPORT_MAX_TOTAL_ROWS = BBB.SCAN_EXPORT_MAX_TOTAL_ROWS or defaultScanMaxRows(true)
end

-- How long a strictly larger prior export for the same key is protected from a smaller
-- give-up fragment; age-bounded so a shrinking market still gets through.
BBB.SCAN_KEEP_BETTER_SECONDS = BBB.SCAN_KEEP_BETTER_SECONDS or 6 * 60 * 60
-- The same protection when only a taken frame withheld the walk: on a mass-posted realm
-- it fires every sweep, so the full window would pin the export for hours.
BBB.SCAN_TAKEN_FRAME_KEEP_BETTER_SECONDS = BBB.SCAN_TAKEN_FRAME_KEEP_BETTER_SECONDS
    or 30 * 60
-- The ingest service's partial-grant floor, mirrored: the keep-better guard does not hold
-- back a fragment of at least this many listings on a consented Classic install, so the
-- server receives it (see StoreExport). Zero or less: every fragment is held to the guard.
BBB.SCAN_PARTIAL_GRANT_MIN_ROWS = BBB.SCAN_PARTIAL_GRANT_MIN_ROWS or 500
-- How much of SCAN_PRICE_WINDOW_SECONDS a whole-market export must have left before a
-- window-earning fragment may replace it (see StoreExport). Overridable for tests.
BBB.SCAN_WINDOW_RENEWAL_MARGIN_SECONDS = BBB.SCAN_WINDOW_RENEWAL_MARGIN_SECONDS or 60 * 60

-- The verdict of the sweep that just ended, or nil; session-scoped and never persisted.
-- Shape: see GetLastScanOutcome.
local lastOutcome = nil
-- The crawl writes and reads its verdicts through these; the record stays this file's.
function shared.setLastOutcome(record) lastOutcome = record end
function shared.getLastOutcome() return lastOutcome end

-- Clamp timeLeft into the protocol's 1..4 band; anything unexpected maps to 1 rather than
-- a 0 the ingest service rejects.
local function clampTimeLeft(v)
    v = tonumber(v) or 1
    if v < 1 then return 1 elseif v > 4 then return 4 else return v end
end

-- Every SCAN_* tunable is read through BBB.StoredBound (unreadable falls back to the
-- shipped default) or BBB.StoredBudget (a consumable count: unreadable is 0), since
-- AppData.lua runs last and any addon can assign into BBB. Prefixed `scan`: the crawl's
-- processScanWork holds a local `maxRows` (the per-turn row budget).
local function scanMaxRows()
    local default = defaultScanMaxRows()
    local cap = BBB.StoredBound(BBB.SCAN_MAX_ROWS, default)
    -- On Forever the default is what the desktop app reads, so nothing assigned into BBB
    -- lifts a sweep past it.
    if cap > default and BBB:GetGameVersion() == "forever" then return default end
    return cap
end

--- The per-sweep row cap in force on this client, as every scan lane reads it.
function BBB:ScanRowCap()
    return scanMaxRows()
end

-- The per-sweep cap and the aggregate in force, as every reader here resolves them.
if type(BBB._seams) == "table" then
    BBB._seams.ScanRowCaps = function()
        return scanMaxRows(),
            BBB.StoredBound(BBB.SCAN_EXPORT_MAX_TOTAL_ROWS, defaultScanMaxRows(true))
    end
end

-- The widest window this source honours, whatever the tunable says: it follows
-- BBB.PriceWindowMaxSeconds() down and never exceeds seven days (the delivered horizon's
-- clock-skew allowance does not apply to a local sweep). Scoped in a block.
local scanPriceWindowMax
do
    local SCAN_PRICE_WINDOW_MAX = 7 * 24 * 60 * 60

    scanPriceWindowMax = function()
        local v = BBB.PriceWindowMaxSeconds and BBB.PriceWindowMaxSeconds()
        if type(v) ~= "number" or v ~= v then return SCAN_PRICE_WINDOW_MAX end
        if v > SCAN_PRICE_WINDOW_MAX then return SCAN_PRICE_WINDOW_MAX end
        return v
    end
end

-- ── Export-stored listeners ──
--
-- (key, envelope) after each upload-store write, (nil) on withdrawal: the snapshot seam
-- installs only when a sweep priced something. A listener is handed the stored envelope
-- itself, so only the addon's own files register, through `shared` while they load.
local exportStoredListeners = {}
local function registerExportStoredListener(fn)
    if type(fn) ~= "function" then return false end
    exportStoredListeners[#exportStoredListeners + 1] = fn
    return true
end
shared.registerExportStoredListener = registerExportStoredListener

-- ── The standalone store: the player's own prices, never an upload ─────────
--
-- `db.global.localScanPrices`: what StoreExport writes instead of the upload export on an
-- install without the desktop app, on a market with no scan lane (LocalSweepOnlyMarket),
-- and on Retail, whatever the install; and another addon's whole-market answer
-- ReplicateScan.lua read, marked `origin = "foreign"`. The helper's reader (savedvars.rs
-- parse_global_cursor) skips this key. A summary, never rows; at most LOCAL_SCAN_KEEP
-- markets; kept by a revocation (Core.lua ApplyCollectionPolicy) and never offered to a
-- guildmate without market consent (ScanPrices.lua ScanSnapshotForPeers); kept when a helper
-- connects until a newer sweep supersedes it.
local LOCAL_SCAN_STORE = "localScanPrices"

-- Whether a sweep of `region` (nil: this client's) goes to that store, decided at each
-- write and adoption: the line between an uploadable reading and one the helper never
-- sees. Retail by its version slug alone, positive reading or not, so no predicate's
-- answer can carry a Retail sweep into the upload store.
local function localStoreOnly(region)
    if type(BBB.IsStandalone) == "function" and BBB:IsStandalone() then return true end
    local okVersion, version = pcall(BBB.GetGameVersion, BBB)
    if not okVersion or version == "retail" then return true end
    return type(BBB.LocalSweepOnlyMarket) == "function" and BBB:LocalSweepOnlyMarket(region)
end

-- One store of db.global by name, the exports when none is named. Raw so the caller's
-- pcall contains a `db.global` that raises (see currentEnvelope).
local function readExports(store)
    return BBB.db.global[store or "exports"]
end

-- ── The scan-export row store: three shapes on read, two on write ───────────
--
-- Listings in banked order as [itemId, quantity, unitBuyout, minBid, timeLeft], in one
-- of three containers (savedvars.rs reads the same three):
--   * PACKED (svSchema 3): `auctionsPacked`, chunk strings of EXPORT_PACK_ROWS rows (five
--     decimal integers joined by `,`, rows by `;`) beside `rowCount`, `packRows` and
--     `rowsDigest`. Written only when the helper advertises its reader: an older helper
--     skips a packed envelope whole. svSchema 4 is the same shape whose rows may carry a
--     sixth cell, the listing's variant id (1..99999, WoW Forever).
--   * FLAT (svSchema 2): `auctionsFlat`, N*5 integers, cell k of listing i at 5*(i-1)+k.
--   * NESTED: `auctions`, the 5-tuples an older addon wrote; read only.
local EXPORT_ROW_STRIDE = 5

-- The compact price summary (itemId -> lowest unit buyout) the login rebuild reads instead
-- of the rows: `priceSummary` beside flat rows, `priceSummaryPacked` beside packed. The
-- read choke applies the bounds. A sweep's own map is the summary when handed, copied
-- (a resume keeps writing it); a replicate cut by the row cap also prices past the cap.
local function buildPriceSummary(rows, map)
    local best = {}
    if type(map) == "table" then
        for id, unit in pairs(map) do
            if type(id) == "number" and type(unit) == "number" and id > 0 and unit > 0 then
                best[id] = unit
            end
        end
        return best
    end
    if type(rows) ~= "table" then return best end
    for i = 1, #rows do
        local row = rows[i]
        if type(row) == "table" then
            local id, unit = row[1], row[3]
            if type(id) == "number" and type(unit) == "number"
                and id > 0 and unit > 0
            then
                local cur = best[id]
                if cur == nil or unit < cur then best[id] = unit end
            end
        end
    end
    return best
end

-- Flatten the nested rows into the stored flat array. A missing or non-numeric cell is
-- written 0: a hole would desync the stride.
local function flattenExportRows(rows)
    local flat = {}
    if type(rows) ~= "table" then return flat end
    local n = 0
    for i = 1, #rows do
        local row = rows[i]
        if type(row) == "table" then
            for k = 1, EXPORT_ROW_STRIDE do
                local cell = row[k]
                flat[n + k] = (type(cell) == "number" and cell) or 0
            end
        else
            for k = 1, EXPORT_ROW_STRIDE do flat[n + k] = 0 end
        end
        n = n + EXPORT_ROW_STRIDE
    end
    return flat
end

-- ── The packed writer ───────────────────────────────────────────────────────
--
-- Block-local sizes, never on BBB (AppData.lua could raise them): EXPORT_PACK_ROWS rows a
-- chunk (it caps what one corrupt chunk costs) and EXPORT_PACK_PAIRS pairs a summary
-- chunk. Cells are exact decimal integers: `%d` only when all five fit 32 bits (PUC 5.1's
-- `%d` casts through a 32-bit long on Windows), else `%.0f`; never tostring (%.14g). A
-- non-number, NaN or negative cell is 0 and a fraction is floored. A packer opened with
-- variants writes a sixth cell on a row handed a whole variant id in 1..99999, and five
-- on every other row, exactly as one opened without.
-- `rowsDigest` (rule d1, docs/superpowers/specs/2026-09-25-scan-tamper-detection.md) is a
-- dual-modulus fold of the chunks and identity header the helper recomputes: a tamper
-- tripwire, not a signature. Both halves stay below 2^31, exact on PUC 5.1.
local exportPackingOpen, variantsOpen, newExportPacker, packExportEnvelope, packSummaryPairs
local newSummaryPacker
do
    local EXPORT_PACK_ROWS = 1000
    local EXPORT_PACK_PAIRS = 2000
    local VARIANT_MAX = 99999
    local format, concat, byte = string.format, table.concat, string.byte
    local valueType = type
    local ROW_FORMAT = "%.0f,%.0f,%.0f,%.0f,%.0f"
    local INTEGER_ROW_FORMAT = "%d,%d,%d,%d,%d"
    local VARIANT_ROW_FORMAT = "%.0f,%.0f,%.0f,%.0f,%.0f,%.0f"
    local INTEGER_VARIANT_ROW_FORMAT = "%d,%d,%d,%d,%d,%d"
    local PAIR_FORMAT = "%.0f:%.0f"

    local function cell(v)
        if valueType(v) ~= "number" or v ~= v or v <= 0 then return 0 end
        return floor(v)
    end

    -- Fold every byte of `text` into rule d1's state, eight bytes a string.byte call.
    local function foldBytes(h1, h2, text)
        local length = #text
        local i = 1
        while i + 7 <= length do
            local a, b, c, d, e, f, g, h = byte(text, i, i + 7)
            h1 = (h1 * 31 + a) % 2147483647; h2 = (h2 * 131 + a) % 2147483629
            h1 = (h1 * 31 + b) % 2147483647; h2 = (h2 * 131 + b) % 2147483629
            h1 = (h1 * 31 + c) % 2147483647; h2 = (h2 * 131 + c) % 2147483629
            h1 = (h1 * 31 + d) % 2147483647; h2 = (h2 * 131 + d) % 2147483629
            h1 = (h1 * 31 + e) % 2147483647; h2 = (h2 * 131 + e) % 2147483629
            h1 = (h1 * 31 + f) % 2147483647; h2 = (h2 * 131 + f) % 2147483629
            h1 = (h1 * 31 + g) % 2147483647; h2 = (h2 * 131 + g) % 2147483629
            h1 = (h1 * 31 + h) % 2147483647; h2 = (h2 * 131 + h) % 2147483629
            i = i + 8
        end
        while i <= length do
            local value = byte(text, i)
            h1 = (h1 * 31 + value) % 2147483647
            h2 = (h2 * 131 + value) % 2147483629
            i = i + 1
        end
        return h1, h2
    end

    -- The header rule d1 folds after the chunks: strings as themselves or "", numbers
    -- `%.0f`, `complete` as "1" or "0".
    local function headerText(envelope)
        local function text(v) return type(v) == "string" and v or "" end
        local function number(v) return type(v) == "number" and format("%.0f", v) or "" end
        return "|" .. text(envelope.region) .. "|" .. text(envelope.realm)
            .. "|" .. text(envelope.faction) .. "|" .. text(envelope.gameVersion)
            .. "|" .. text(envelope.scanType) .. "|" .. number(envelope.scannedAt)
            .. "|" .. (envelope.complete and "1" or "0") .. "|" .. number(envelope.rowCount)
    end

    -- The gate: does this install's helper read the packed shape? Constant within a
    -- session (AppData.lua is sourced at load); a build missing either half writes flat.
    exportPackingOpen = function()
        local packedSchema = BBB.SCAN_SV_SCHEMA_PACKED
        if type(packedSchema) ~= "number" or type(BBB.HelperMaxSvSchema) ~= "function" then
            return false
        end
        return BBB:HelperMaxSvSchema() >= packedSchema
    end

    -- Does it also read the packed rows' variant cell? Asked when a visit opens, for
    -- its packer, and again at the store, since a live slot can change APP_INFO.
    variantsOpen = function()
        local variantSchema = BBB.SCAN_SV_SCHEMA_VARIANTS
        return exportPackingOpen() and type(variantSchema) == "number"
            and BBB:HelperMaxSvSchema() >= variantSchema
    end

    -- A packer formats each row as banked and closes a chunk every EXPORT_PACK_ROWS rows,
    -- folding it into rule d1 as it closes (`;` between chunks). `finish` closes the
    -- partial chunk into a copy, so a crawl stored at a close keeps banking into the same
    -- packer when it resumes; it answers the same table until another row is added.
    newExportPacker = function(withVariants)
        local chunks, pending, n, count, variants = {}, {}, 0, 0, 0
        local h1, h2 = 0, 0
        -- Rule d1's state over the chunks the last `finish` answered, and those chunks.
        local d1, d2, finished, finishedCount = 0, 0, nil, nil
        local packer = {}
        local function close()
            local chunk = concat(pending, ";", 1, n)
            if #chunks > 0 then
                h1 = (h1 * 31 + 59) % 2147483647
                h2 = (h2 * 131 + 59) % 2147483629
            end
            h1, h2 = foldBytes(h1, h2, chunk)
            chunks[#chunks + 1] = chunk
            n = 0
        end
        function packer:add(itemId, quantity, unitBuyout, minBid, timeLeft, variant)
            itemId, quantity, unitBuyout, minBid, timeLeft = cell(itemId), cell(quantity),
                cell(unitBuyout), cell(minBid), cell(timeLeft)
            local narrow = itemId <= 2147483647 and quantity <= 2147483647
                and unitBuyout <= 2147483647 and minBid <= 2147483647 and timeLeft <= 2147483647
            n = n + 1
            if withVariants and valueType(variant) == "number" and variant >= 1
                and variant <= VARIANT_MAX and variant == floor(variant)
            then
                pending[n] = format(narrow and INTEGER_VARIANT_ROW_FORMAT or VARIANT_ROW_FORMAT,
                    itemId, quantity, unitBuyout, minBid, timeLeft, variant)
                variants = variants + 1
            else
                pending[n] = format(narrow and INTEGER_ROW_FORMAT or ROW_FORMAT,
                    itemId, quantity, unitBuyout, minBid, timeLeft)
            end
            count = count + 1
            if n == EXPORT_PACK_ROWS then close() end
        end
        function packer:count()
            return count
        end
        -- How many rows went with a sixth cell.
        function packer:variantCount()
            return variants
        end
        function packer:finish()
            if finished and finishedCount == count then return finished, count end
            local out = {}
            for i = 1, #chunks do out[i] = chunks[i] end
            d1, d2 = h1, h2
            if n > 0 then
                local tail = concat(pending, ";", 1, n)
                if #chunks > 0 then
                    d1 = (d1 * 31 + 59) % 2147483647
                    d2 = (d2 * 131 + 59) % 2147483629
                end
                d1, d2 = foldBytes(d1, d2, tail)
                out[#out + 1] = tail
            end
            finished, finishedCount = out, count
            return out, count
        end
        -- Rule d1's state over the finished chunks; read it after `finish`.
        function packer:digestState()
            return d1, d2
        end
        -- The rowsDigest of an envelope holding the finished chunks; the state does not move.
        function packer:digest(envelope)
            local e1, e2 = foldBytes(d1, d2, headerText(envelope))
            return format("d1:%.0f:%.0f", e1, e2)
        end
        return packer
    end

    -- The rows packed in one pass (the legacy lanes, or a packer that does not mirror
    -- its rows); a non-table row is five zeros. Answers the finished packer.
    local function packRows(rows, withVariants)
        local packer = newExportPacker(withVariants)
        if type(rows) == "table" then
            for i = 1, #rows do
                local row = rows[i]
                if type(row) == "table" then
                    packer:add(row[1], row[2], row[3], row[4], row[5], row[6])
                else
                    packer:add(0, 0, 0, 0, 0)
                end
            end
        end
        packer:finish()
        return packer
    end

    -- The summary map as chunk strings of `id:unit` pairs, in any order; only integers
    -- the grammar can spell are written.
    local function packSummary(map)
        local chunks, pending, n = {}, {}, 0
        for id, unit in pairs(map) do
            id, unit = floor(id), floor(unit)
            if id >= 1 and unit >= 1 and id < 2 ^ 53 and unit < 2 ^ 53 then
                n = n + 1
                pending[n] = format(PAIR_FORMAT, id, unit)
                if n == EXPORT_PACK_PAIRS then
                    chunks[#chunks + 1] = concat(pending, ",", 1, n)
                    n = 0
                end
            end
        end
        if n > 0 then chunks[#chunks + 1] = concat(pending, ",", 1, n) end
        return chunks
    end
    -- Published to the standalone write, so its summary uses the grammar
    -- rebuildScanPrices decodes.
    packSummaryPairs = packSummary

    -- packSummary in bounded turns, for a map too large to pack in one frame: `step`
    -- packs at most `budget` pairs, stopping early once `overdue()` (asked every 16
    -- pairs) says the turn is spent, and answers whether every pair is packed; `chunks`
    -- is then the summary. The map must take no new key between steps (`next` resumes
    -- from the last key packed).
    newSummaryPacker = function(map)
        local chunks, pending, n, key, done = {}, {}, 0, nil, false
        local packer = {}
        function packer:step(budget, overdue)
            if done then return true end
            local processed = 0
            while processed < budget do
                local id, unit = next(map, key)
                if id == nil then
                    if n > 0 then chunks[#chunks + 1] = concat(pending, ",", 1, n) end
                    n, done = 0, true
                    return true
                end
                key = id
                processed = processed + 1
                if valueType(id) == "number" and valueType(unit) == "number" then
                    id, unit = floor(id), floor(unit)
                    if id >= 1 and unit >= 1 and id < 2 ^ 53 and unit < 2 ^ 53 then
                        n = n + 1
                        pending[n] = format(PAIR_FORMAT, id, unit)
                        if n == EXPORT_PACK_PAIRS then
                            chunks[#chunks + 1] = concat(pending, ",", 1, n)
                            n = 0
                        end
                    end
                end
                if overdue and processed % 16 == 0 and overdue() then return false end
            end
            return false
        end
        function packer:chunks() return chunks end
        return packer
    end

    local function variantRows(packer)
        if type(packer.variantCount) ~= "function" then return 0 end
        return packer:variantCount()
    end

    -- Give `envelope` the packed shape: a lane's packer only when its count matches the
    -- rows (the source of truth) and it wrote no variant cell this helper cannot read,
    -- else packed here. Stamped svSchema 4 only where a row carries a cell, so every
    -- other envelope is the svSchema 3 one byte for byte. The digest is taken last, from
    -- the packer whose chunks are stored.
    packExportEnvelope = function(envelope, rows, stats)
        local packer = stats and stats.packer
        local withVariants = variantsOpen()
        local chunks, count
        if type(packer) == "table" and type(packer.finish) == "function"
            and type(packer.digest) == "function"
        then
            chunks, count = packer:finish()
            if not withVariants and variantRows(packer) > 0 then chunks = nil end
        end
        if type(chunks) ~= "table" or count ~= #rows then
            packer = packRows(rows, withVariants)
            chunks, count = packer:finish()
        end
        envelope.svSchema = (withVariants and variantRows(packer) > 0)
            and BBB.SCAN_SV_SCHEMA_VARIANTS or BBB.SCAN_SV_SCHEMA_PACKED
        envelope.rowCount = count
        envelope.packRows = EXPORT_PACK_ROWS
        envelope.auctionsPacked = chunks
        envelope.priceSummaryPacked =
            packSummary(buildPriceSummary(rows, stats and stats.priceSummary))
        envelope.rowsDigest = packer:digest(envelope)
    end
end

-- ── The readers ─────────────────────────────────────────────────────────────
--
-- Count, listing i, and every listing in order, over all three shapes; total on every
-- disk shape, since callers sit on paint, prune and login paths.
local exportRowCount, exportRowTuple, exportRows
do
    local ceil, find, byte = math.ceil, string.find, string.byte
    local SEMICOLON, COMMA = byte(";"), byte(",")
    -- The widest chunk a reader accepts. The writer cuts EXPORT_PACK_ROWS; this bounds
    -- what a hand-edited `packRows` can make a positional read walk.
    local PACK_ROWS_READ_MAX = 100000
    -- Five decimal cells from `pos`, anchored, and the position after them; then the
    -- optional sixth, a variant id the helper also reads only in 1..99999.
    local ROW_PATTERN = "^(%d+),(%d+),(%d+),(%d+),(%d+)()"
    local VARIANT_PATTERN = "^,(%d+)()"
    local VARIANT_MAX = 99999

    -- The packed geometry, or nil when it cannot be trusted (packRows an integer in
    -- 1..PACK_ROWS_READ_MAX, rowCount an integer the chunks can hold).
    local function packedGeometry(envelope)
        local chunks, count, per = envelope.auctionsPacked, envelope.rowCount, envelope.packRows
        if type(per) ~= "number" or per ~= floor(per) or per < 1 or per > PACK_ROWS_READ_MAX then
            return nil
        end
        if type(count) ~= "number" or count ~= floor(count) or count < 0
            or count > #chunks * per
        then
            return nil
        end
        return chunks, count, per
    end

    -- The packed row at `pos`: the position after it, then its five cells and its
    -- variant or nil. A corrupt row (a seventh cell among them) costs itself and the
    -- walk resumes at the next `;`.
    local function packedRowAt(chunk, pos)
        local _, _, a, b, c, d, e, after = find(chunk, ROW_PATTERN, pos)
        local variant
        if a and byte(chunk, after) == COMMA then
            local _, _, f, past = find(chunk, VARIANT_PATTERN, after)
            variant = tonumber(f)
            if variant and variant >= 1 and variant <= VARIANT_MAX then
                after = past
            else
                a = nil
            end
        end
        if a and (after > #chunk or byte(chunk, after) == SEMICOLON) then
            return after + 1, tonumber(a), tonumber(b), tonumber(c), tonumber(d), tonumber(e),
                variant
        end
        local stop = find(chunk, ";", pos, true)
        return stop and stop + 1 or #chunk + 1
    end

    local function noRows() return nil end

    -- Whole listings an envelope holds, or nil with no readable row array; O(1) on every
    -- shape. An empty array answers 0, not nil.
    exportRowCount = function(envelope)
        if type(envelope) ~= "table" then return nil end
        if type(envelope.auctionsPacked) == "table" then
            local _, count = packedGeometry(envelope)
            return count
        end
        local flat = envelope.auctionsFlat
        if type(flat) == "table" then
            return floor(#flat / EXPORT_ROW_STRIDE)
        end
        local nested = envelope.auctions
        if type(nested) == "table" then
            return #nested
        end
        return nil
    end

    -- Listing i as five cells and, on a packed row that carries one, its variant; nil
    -- when out of range or unreadable. A packed envelope scans its chunk (O(packRows)).
    -- No shipped reader takes packed rows by position.
    exportRowTuple = function(envelope, i)
        if type(envelope) ~= "table" then return nil end
        if type(envelope.auctionsPacked) == "table" then
            local chunks, count, per = packedGeometry(envelope)
            if not chunks or type(i) ~= "number" or i < 1 or i > count or i ~= floor(i) then
                return nil
            end
            local chunkIndex = ceil(i / per)
            local chunk = chunks[chunkIndex]
            if type(chunk) ~= "string" then return nil end
            local pos = 1
            for _ = 2, i - (chunkIndex - 1) * per do
                if pos > #chunk then return nil end
                pos = packedRowAt(chunk, pos)
            end
            if pos > #chunk then return nil end
            local _, a, b, c, d, e, f = packedRowAt(chunk, pos)
            return a, b, c, d, e, f
        end
        local flat = envelope.auctionsFlat
        if type(flat) == "table" then
            local base = (i - 1) * EXPORT_ROW_STRIDE
            if i < 1 or base + EXPORT_ROW_STRIDE > #flat then return nil end
            return flat[base + 1], flat[base + 2], flat[base + 3], flat[base + 4], flat[base + 5]
        end
        local nested = envelope.auctions
        if type(nested) == "table" then
            local row = nested[i]
            if type(row) ~= "table" then return nil end
            return row[1], row[2], row[3], row[4], row[5]
        end
        return nil
    end

    -- An iterator over every readable listing in order (exportRowTuple's returns),
    -- walking at most `limit` positions; an unreadable row spends its position. No table
    -- is allocated per row.
    exportRows = function(envelope, limit)
        local count = exportRowCount(envelope)
        if not count then return noRows end
        if type(limit) == "number" and limit < count then count = limit end
        if type(envelope.auctionsPacked) == "table" then
            local chunks, _, per = packedGeometry(envelope)
            local chunkIndex, chunk, pos, walked = 0, "", 1, 0
            return function()
                while walked < count do
                    if pos > #chunk then
                        chunkIndex = chunkIndex + 1
                        if chunkIndex > #chunks then return nil end
                        -- Chunk k begins at position (k-1) * packRows + 1 whatever the
                        -- earlier chunks yielded, so the limit cannot reach past it.
                        local starts = (chunkIndex - 1) * per
                        if walked < starts then walked = starts end
                        chunk = chunks[chunkIndex]
                        if type(chunk) ~= "string" then chunk = "" end
                        pos = 1
                    else
                        walked = walked + 1
                        local nextPos, a, b, c, d, e, f = packedRowAt(chunk, pos)
                        pos = nextPos
                        if a then return a, b, c, d, e, f end
                    end
                end
                return nil
            end
        end
        local i = 0
        return function()
            while i < count do
                i = i + 1
                local a, b, c, d, e = exportRowTuple(envelope, i)
                if a ~= nil then return a, b, c, d, e end
            end
            return nil
        end
    end
end

-- The envelope on disk for `key` in `store` (default the exports), or nil. Total: reading
-- db.global can raise on a corrupt section, and tooltip paths reach this.
local function currentEnvelope(key, store)
    if type(key) ~= "string" or not BBB.db then return nil end
    local ok, exports = pcall(readExports, store)
    if not ok or type(exports) ~= "table" then return nil end
    local envelope = exports[key]
    if type(envelope) ~= "table" then return nil end
    return envelope
end

-- The one outward signal: the scan state moved, so surfaces that did not start the sweep
-- still hear it. One-directional and pcall'd: a listener's raise must never abort a
-- sweep. Feature-detected at the call.
local function notifyScanState()
    if BBB.OnScanStateChanged then pcall(BBB.OnScanStateChanged, BBB) end
end

-- The verdict of the sweep that ended, never the live one's. Cleared where a new sweep or
-- visit begins, never in abandonScan, which runs right after the close's finisher wrote
-- it. A fresh table per call.
function BBB:GetLastScanOutcome()
    if not lastOutcome then return nil end
    return {
        complete  = lastOutcome.complete,   -- the wire label the finisher wrote
        resumable = lastOutcome.resumable,  -- the ending asks for a cursor (a request)
        parked    = lastOutcome.parked,     -- saveResumePoint actually WROTE a cursor
        stored    = lastOutcome.stored,     -- StoreExport's first return
        -- WHY this sweep ended badly: StoreExport's refusal enum verbatim
        -- ("kept-better", "no-clock", "identity", "ruleset", "no-consent"), "sweep-failed" from a
        -- swallowed error, or "no-whole-item" (settleEmpty). A reader that matches must
        -- let an unknown value fall through.
        reason    = lastOutcome.reason,
        rows      = lastOutcome.rows,
        -- Rows read in this visit; `rows` is the export carried, which a resume begins
        -- already holding.
        banked    = lastOutcome.banked,
        -- Raw listings walked in this visit, against `rows` (what the export filter
        -- kept): tells "never read" apart from "read, none usable".
        seen      = lastOutcome.seen,
        pages     = lastOutcome.pages,
        manual    = lastOutcome.manual,
        -- "Neutral" where the rows went to a neutral goblin house's own market.
        house     = lastOutcome.house,
        -- "foreign" where the store took another addon's answer, "kept" a sweep read while
        -- the market lane was withheld (ReplicateScan.lua).
        origin    = lastOutcome.origin,
        -- The sweep's longest single piece of work and the time its store took, in ms
        -- off debugprofilestop; nil where the client has no profiler (/bbb perf).
        worstTurnMs = lastOutcome.worstTurnMs,
        packMs    = lastOutcome.packMs,
        -- The replicate lane's facts (records.store): the listings it read; "whole" where
        -- the store took a read of every listing, "none" where the read priced nothing;
        -- the items a whole read withheld; the rows the export carries (nil for a write
        -- to this computer's store). Never set by the legacy lanes.
        read      = lastOutcome.read,
        priced    = lastOutcome.priced,
        withheld  = lastOutcome.withheld,
        sharedRows = lastOutcome.sharedRows,
    }
end

-- The player's Settings switch for the automatic scan's chat line (Core.lua's `chat`
-- profile cell). Off only on a stored `false`: an unreadable section is not "off".
local function scanChatSwitchedOff()
    local ok, chat = pcall(BBB.ProfileTable, BBB, "chat")
    return ok and type(chat) == "table" and chat.scan == false
end

-- The ruleset refusal, with the listings read where there were any; ReplicateScan.lua's
-- endings say the same.
function shared.rulesetRefusalText(read)
    if read then
        return BBB.FormatLabel("SCANMSG_RULESET",
            "Not saved: could not tell if the realm is hardcore (%s read).", read)
    end
    return BBB.LocaleLabel("SCANMSG_RULESET_BARE",
        "Not saved: could not tell if the realm is hardcore.")
end

-- Both finishers report through here, so "captured but not stored" is never announced as
-- complete. A stored result is announced on both triggers (automatic only with rows, and
-- only while the player's switch lets it); every refusal stays manual-only. The
-- formatters are feature-detected: a raise in a timer closure would cost the capture
-- rather than the sentence.
local function reportStoreOutcome(complete, stored, reason, count, uniqueCount, manual,
                                  seen, listingsTotal, house, origin, facts)
    if stored then
        if not (manual or (count and count > 0)) then return end
        if not manual and scanChatSwitchedOff() then return end
        -- `seen` and `listingsTotal` (raw listings walked, the house's advertised total)
        -- let a stopped sweep say how much of the house it read; `facts` (the replicate
        -- lane's) what it read and priced.
        local captured = BBB.ScanCaptureText and BBB:ScanCaptureText({
            complete = complete and true or false,
            stored = true,
            rows = count,
            seen = seen,
            total = listingsTotal,
            -- Another addon's answer is kept on this computer alone, so no strip carries it.
            origin = origin,
            read = facts and facts.read,
            priced = facts and facts.priced,
            withheld = facts and facts.withheld,
            -- Whether an export carries it, and whether nothing priced the realm before it.
            uploads = facts and facts.uploads,
            first = facts and facts.first,
        })
        -- Only a capture is announced; an unmeasurable count answers nil.
        if captured then BBB:Print(captured) end
        return
    end
    if not manual then return end
    -- The listings read where the lane counted them, else the rows. A count nothing will
    -- measure with says nothing (as ScanOutcomeText).
    local read = facts and tonumber(facts.read) or count
    local captured = BBB.ListingPhrase and BBB:ListingPhrase(read)
    if not captured then return end
    if reason == "kept-better" then
        BBB:Print(BBB.FormatLabel("SCANMSG_KEPT_BETTER",
            "Scan read %s; your larger recent scan is kept.", captured))
    elseif reason == "ruleset" then
        BBB:Print(shared.rulesetRefusalText((tonumber(read) or 0) >= 1 and captured or nil))
    elseif reason == "no-clock" then
        BBB:Print(BBB.FormatLabel("SCANMSG_NO_CLOCK",
            "Not saved: the game gave no server time (%s read).", captured))
    elseif reason == "no-consent" then
        BBB:Print(BBB.LocaleLabel("SCANMSG_SCAN_FAILED", "Scan failed, so nothing was saved."))
    else
        BBB:Print(BBB.FormatLabel("SCANMSG_UNRESOLVED_IDENTITY",
            "Not saved: realm or faction could not be read (%s read).", captured))
    end
end

-- The scan-fresh price source (ScanPrices.lua) loads after this file and registers its
-- half of the shared seam; these reach it at call time.
local function adoptScanPrices(holder, stored, key, envelope)
    return shared.adoptScanPrices(holder, stored, key, envelope)
end
local function notifyScanSnapshotChanged(key, envelope)
    return shared.notifyScanSnapshotChanged(key, envelope)
end
local function closeScanPricesFor(key)
    return shared.closeScanPricesFor(key)
end

-- Every envelope StoreExport wrote this session, by identity and by store: none has
-- reached disk yet. One map a store, since one session can write both at one key (the
-- player's own export, and another addon's answer kept locally). Weak-valued, so they keep
-- nothing alive.
local sessionWrites = {
    exports = setmetatable({}, { __mode = "v" }),
    [LOCAL_SCAN_STORE] = setmetatable({}, { __mode = "v" }),
}

-- Withdraw this session's exports under a normal WoW Forever key once the client reports
-- Hardcore (ForeverRulesetHardcore): they banked Hardcore listings under the normal
-- market's canonical feed. Removed, not restored (none reached disk); Hardcore keys stay.
-- The standalone store too, so normal tooltips are not priced from Hardcore listings.
local function retractSessionExports(self)
    local g = self.db and self.db.global
    local exports = type(g) == "table" and g.exports or nil
    if type(exports) ~= "table" then exports = nil end
    local held = type(g) == "table" and g[LOCAL_SCAN_STORE] or nil
    if type(held) ~= "table" then held = nil end
    if not exports and not held then return end
    -- A saved visit record naming a withdrawn key ends as a "ruleset" visit.
    local scanner = type(g.scanner) == "table" and g.scanner or nil
    local lastVisit = scanner and type(scanner.lastVisit) == "table" and scanner.lastVisit
        or nil
    local withdrawn = false
    for name, store in pairs({ exports = exports, [LOCAL_SCAN_STORE] = held }) do
        local writes = sessionWrites[name]
        for key, envelope in pairs(writes) do
            if type(key) == "string" and not key:find("^HC%-")
                and rawequal(store[key], envelope) then
                store[key] = nil
                writes[key] = nil
                closeScanPricesFor(key)
                -- It no longer says what it priced, either.
                if lastVisit and lastVisit.key == key then
                    lastVisit.stopReason, lastVisit.priced = "ruleset", nil
                end
                withdrawn = true
            end
        end
    end
    if withdrawn then
        notifyScanSnapshotChanged(nil)
        for i = 1, #exportStoredListeners do pcall(exportStoredListeners[i], nil) end
    end
    if withdrawn and lastOutcome and lastOutcome.stored then
        lastOutcome.stored = false
        lastOutcome.reason = "ruleset"
        notifyScanState()
    end
end

-- The key each reading the move below carried now stands under, for a pass still running over
-- it (setAsideLowListings). Weak-keyed: it keeps no reading alive.
local movedTo = setmetatable({}, { __mode = "k" })

-- The key the local store holds `envelope` under now: `key`, where it was written, or the one
-- the move below carried it to; nil where it holds it no more.
function shared.localKeyOf(envelope, key)
    if rawequal(currentEnvelope(key, LOCAL_SCAN_STORE), envelope) then return key end
    local at = movedTo[envelope]
    return rawequal(currentEnvelope(at, LOCAL_SCAN_STORE), envelope) and at or nil
end

-- Move what the local store holds under `from` (an id key) to `to`, the realm's own key,
-- its `realm` set: of two readings the one scanned later stays, the one at `to` on a tie,
-- since each is a whole market's summary and nothing merges. A last-visit record under
-- `from` takes `to`. Answers how many entries moved, dropped or were re-keyed.
function shared.rekeyLocal(from, to, realm)
    local g = BBB.db and BBB.db.global
    if type(g) ~= "table" or type(from) ~= "string" or type(to) ~= "string" or from == to then
        return 0
    end
    local count = 0
    local store, writes = g[LOCAL_SCAN_STORE], sessionWrites[LOCAL_SCAN_STORE]
    local moving = nil
    if type(store) == "table" then moving = store[from] end
    if moving ~= nil then
        local held = store[to]
        if type(moving) == "table" and (type(held) ~= "table"
            or BBB.NormalizeStamp(moving, "scannedAt") > BBB.NormalizeStamp(held, "scannedAt")) then
            moving.realm = realm
            store[to] = moving
            writes[to] = rawequal(writes[from], moving) and moving or nil
            movedTo[moving] = to
        end
        store[from], writes[from] = nil, nil
        count = count + 1
    end
    local scanner = g.scanner
    local visit = type(scanner) == "table" and scanner.lastVisit or nil
    if type(visit) == "table" and visit.key == from then
        visit.key = to
        count = count + 1
    end
    return count
end

function BBB:RetractRulesetExports()
    if type(self.ForeverRulesetHardcore) ~= "function" or not self:ForeverRulesetHardcore() then
        return
    end
    retractSessionExports(self)
end

-- A generation as the wire carries it: a positive whole number under 2^53 (Bridge.lua's rule).
local function wireGeneration(n)
    return type(n) == "number" and n >= 1 and n < 2 ^ 53 and n == floor(n)
end

-- Where the addon drops the scan the last visit stored (under its key, scanned at or after the
-- visit began), the record stops naming that market, as IdentityRepair.lua clears a key it
-- cannot keep, so LastScanSavedAt never dates it as one the desktop app took away.
-- SavedVarsBudget.lua does the same for its own drops.
local function forgetDroppedVisitKey(global, key, scannedAt)
    local scanner = type(global) == "table" and global.scanner or nil
    local visit = type(scanner) == "table" and scanner.lastVisit or nil
    if type(visit) ~= "table" or visit.key ~= key then return end
    local started = tonumber(visit.visitStartedAt)
    if started and scannedAt < started then return end
    visit.key = nil
end

-- Evict whole scan envelopes until the retained weight fits the budget, never the
-- just-written key. A packed row weighs 1, a flat row EXPORT_FLAT_ROW_WEIGHT. Order: the
-- shape this session's helper reads least, then flushed before unflushed, then oldest.
-- The last eviction is recorded (GetLastScanEviction). Stamps go through NormalizeStamp:
-- a NaN in a table.sort comparator is no ordering and can raise. First, unrecorded, every
-- envelope stamped with a generation other than the one in force where both are known:
-- no reader takes it (ScanPrices.lua envelopeWindow, the desktop app's upload).
function BBB:PruneExports(keepKey)
    local exports = self.db and self.db.global and self.db.global.exports
    if type(exports) ~= "table" then return end

    local current = self:CollectionGeneration()
    if wireGeneration(current) then
        for key, envelope in pairs(exports) do
            local stamped = type(envelope) == "table" and envelope.collectionGeneration or nil
            if key ~= keepKey and wireGeneration(stamped) and stamped ~= current then
                exports[key] = nil
                forgetDroppedVisitKey(self.db.global, key, BBB.NormalizeStamp(envelope, "scannedAt"))
            end
        end
    end

    local candidates = {}
    local total = 0
    local keepWeight = 0
    for key, envelope in pairs(exports) do
        -- Any shape through the shared accessor; nil folds to 0.
        local rows = exportRowCount(envelope) or 0
        local flat = not (type(envelope) == "table" and type(envelope.auctionsPacked) == "table")
        local weight = flat and rows * EXPORT_FLAT_ROW_WEIGHT or rows
        total = total + weight
        if key == keepKey then
            keepWeight = weight
        else
            candidates[#candidates + 1] = {
                key = key,
                rows = rows,
                weight = weight,
                flat = flat,
                scannedAt = BBB.NormalizeStamp(envelope, "scannedAt"),
                unflushed = rawequal(sessionWrites.exports[key], envelope),
            }
        end
    end

    -- The shipped budget when the tunable is unreadable, never 0, which would evict every
    -- realm; never below the kept sweep's own weight.
    local budget = math.max(BBB.StoredBound(BBB.SCAN_EXPORT_MAX_TOTAL_ROWS,
        defaultScanMaxRows(true)), keepWeight)
    if total <= budget then return end

    local readsPacked = exportPackingOpen()
    table.sort(candidates, function(a, b)
        if a.flat ~= b.flat then return a.flat == readsPacked end
        if a.unflushed ~= b.unflushed then return not a.unflushed end
        if a.scannedAt == b.scannedAt then
            return tostring(a.key) < tostring(b.key)
        end
        return a.scannedAt < b.scannedAt
    end)
    local last, count, evictedRows = nil, 0, 0
    for _, candidate in ipairs(candidates) do
        if total <= budget then break end
        exports[candidate.key] = nil
        forgetDroppedVisitKey(self.db.global, candidate.key, candidate.scannedAt)
        total = total - candidate.weight
        last, count, evictedRows = candidate, count + 1, evictedRows + candidate.rows
    end
    local scanner = last and BBB.GlobalTable and BBB:GlobalTable("scanner")
    if type(scanner) == "table" then
        scanner.lastEviction = {
            key = last.key,
            rows = last.rows,
            scannedAt = last.scannedAt,
            evictedAt = BBB:ServerNow(),
            count = count,
            totalRows = evictedRows,
        }
    end
end

-- The last eviction PruneExports recorded, as a fresh copy (a surface must not rewrite the
-- only trace a lost sweep leaves), or nil.
function BBB:GetLastScanEviction()
    local global = self.db and self.db.global
    if type(global) ~= "table" then return nil end
    local scanner = global.scanner
    local record = type(scanner) == "table" and scanner.lastEviction or nil
    if type(record) ~= "table" then return nil end
    return {
        key = record.key,
        rows = record.rows,
        scannedAt = record.scannedAt,
        evictedAt = record.evictedAt,
        count = record.count,
        totalRows = record.totalRows,
    }
end

-- The realm the own scan is keyed by and which reading named it: the upload realm, read as
-- every upload reads it, else where the realm ladder loads its other scan keys
-- (Identity.lua OwnScanRealm), which name a realm for the local store alone.
local function scanRealm(region)
    local upload = BBB:GetUploadRealmName()
    if upload then return upload, "upload" end
    if type(BBB.OwnScanRealm) ~= "function" then return nil end
    local realm, kind = BBB:OwnScanRealm(region)
    if kind == "upload" then return nil end
    return realm, kind
end

--- The key StoreExport writes the player's own sweep under and the scan-fresh source reads
--- it from, `<REGION>/<scan key>-<Faction>`, with the scan key and its kind (OwnScanRealm),
--- or nil without a region, a scan key or an Alliance or Horde faction. The upload realm's
--- key is GetRealmKey's, as the upload export's.
function BBB:OwnScanKey(region)
    region = region or BBB:GetUploadRegionKey()
    if type(region) ~= "string" then return nil end
    local realm, kind = scanRealm(region)
    if type(realm) ~= "string" then return nil end
    local faction = BBB:GetFactionKey()
    if faction ~= "Alliance" and faction ~= "Horde" then return nil end
    if kind == "upload" then return region .. "/" .. BBB:GetRealmKey(), realm, kind end
    return region .. "/" .. realm .. "-" .. faction, realm, kind
end

-- The key this realm's scans are stored under, StoreExport's identity, or nil.
local function lastScanKey()
    local region = BBB:GetUploadRegionKey()
    if not region then return nil end
    if BBB:GetUploadRealmName() then return region .. "/" .. BBB:GetRealmKey() end
    -- With no upload realm named, the own scan's key where one answers.
    if type(BBB.OwnScanRealm) == "function" then return BBB:OwnScanKey(region) end
    return nil
end

-- The stored reading of this realm key (or of `key`, one StoreExport writes) and whether it
-- is the standalone summary: the newer of the two stores by rebuildScanPrices' rule, so the
-- status line names what prices the tooltips. A table beats a scalar.
local function lastScanEnvelope(self, key)
    local g = self.db and self.db.global
    if type(g) ~= "table" then return nil end
    if type(key) ~= "string" then key = lastScanKey() end
    if not key then return nil end
    local exports, held = g.exports, g[LOCAL_SCAN_STORE]
    local e = type(exports) == "table" and exports[key] or nil
    local h = type(held) == "table" and held[key] or nil
    if type(h) == "table" and (type(e) ~= "table"
        or BBB.NormalizeStamp(h, "scannedAt") > BBB.NormalizeStamp(e, "scannedAt")) then
        return h, true
    end
    if e ~= nil then return e, false end
    return h, h ~= nil
end

-- Whose request the newest stored scan of this realm answered: "foreign" for another addon's,
-- "kept" or nil for the player's own (records.store's `origin`).
function shared.lastScanOrigin()
    local envelope = lastScanEnvelope(BBB)
    return type(envelope) == "table" and envelope.origin or nil
end

-- Server epoch of the last stored scan for this realm key (or for `key`), or nil.
function BBB:GetLastScanAt(key)
    local e = lastScanEnvelope(self, key)
    if e == nil then return nil end
    -- A scalar off disk would raise in the unwrapped /bbb status handler: answer false,
    -- which renders "unknown", never "never".
    if type(e) ~= "table" then return false end
    return e.scannedAt
end

-- Whether a record without `priced` was written by a release before the field (0.88.0): every
-- later one writes "whole" once the store took a whole read, so its record without it stored none.
local function recordBeforePriced(visit)
    local version = visit.addonVersion
    if version == nil then return true end
    local major, minor = tostring(version):match("^(%d+)%.(%d+)")
    major, minor = tonumber(major), tonumber(minor)
    return major == 0 and minor ~= nil and minor < 88
end

-- Whether the last visit's record says it stored a whole read of this realm: `priced` is
-- written "whole" only once the store took the read; a record from before that field counts
-- where its read ended complete with rows banked.
local function visitStoredWhole(visit)
    if type(visit) ~= "table" or visit.lane ~= "replicate" then return false end
    local key = lastScanKey()
    if key == nil or visit.key ~= key then return false end
    if visit.priced == "whole" then return true end
    local banked = tonumber(visit.rowsBanked)
    return visit.priced == nil and recordBeforePriced(visit)
        and visit.stopReason == "replicate-complete" and banked ~= nil and banked > 0
end

-- When this realm's last scan was saved, for the surfaces that date the player's scan (/bbb
-- status, the Dashboard): GetLastScanAt's, else, once the desktop app has taken the stored
-- scan away, the start of the last visit that stored a whole read here; never on an install
-- no desktop app writes. Never a price window's input: GetLastScanAt alone is. The second
-- answer is true where the visit dates it.
function BBB:LastScanSavedAt()
    local at = self:GetLastScanAt()
    if at ~= nil then return at, false end
    if type(self.IsStandalone) == "function" and self:IsStandalone() then return nil end
    local g = self.db and self.db.global
    local scanner = type(g) == "table" and g.scanner or nil
    local visit = type(scanner) == "table" and scanner.lastVisit or nil
    if not visitStoredWhole(visit) then return nil end
    local started = tonumber(visit.visitStartedAt)
    if not started or started ~= started or started <= 0 or started >= 2 ^ 53 then return nil end
    return math.floor(started), true
end

-- How many listings the stored export for this realm key holds, or nil: GetLastScanAt's
-- twin, off the same envelope. A count, never the array, O(1) on every shape and
-- read-only (a paint pass reaches it).
function BBB:GetLastScanRows()
    local e, standalone = lastScanEnvelope(self)
    if type(e) ~= "table" then return nil end
    -- A standalone envelope holds only its banked count, read as every count off disk.
    if standalone then
        local count = e.rowCount
        if type(count) == "number" and count >= 0 and count < 2 ^ 53
            and count == math.floor(count) then
            return count
        end
        return nil
    end
    -- A missing or scalar row array answers nil, an empty one 0.
    return exportRowCount(e)
end

-- How many listings the last stored scan for this realm key READ, or nil: the scan's own
-- count, which GetLastScanRows' rows may fall short of. Where the last visit is the
-- replicate visit that stored this envelope from a read of every listing, the listings it
-- read (on MoP Classic its export holds only the rows the cap admits). Otherwise a
-- standalone envelope's count; a WoW Forever whole-market export's advertised total, since
-- one is only ever stored from a read that reached its last listing (ReplicateScan.lua
-- keepWholeItems); and any other export's rows. Read-only, as its twin.
function BBB:GetLastScanListings()
    local e, standalone = lastScanEnvelope(self)
    if type(e) ~= "table" then return nil end
    local g = self.db.global
    local visit = type(g.scanner) == "table" and g.scanner.lastVisit or nil
    if type(visit) == "table" and visit.lane == "replicate" and visit.priced == "whole"
        and type(visit.key) == "string" then
        local store = g[standalone and LOCAL_SCAN_STORE or "exports"]
        local read = visit.listingsRead
        if type(store) == "table" and rawequal(store[visit.key], e)
            and type(read) == "number" and read >= 0 and read < 2 ^ 53
            and read == math.floor(read) then
            return read
        end
    end
    if not standalone and e.gameVersion == "forever" and e.scanType == "getAll" then
        local total = e.listingsTotal
        if type(total) == "number" and total >= 0 and total < 2 ^ 53
            and total == math.floor(total) then
            return total
        end
    end
    return self:GetLastScanRows()
end

-- Whether a sweep ending now could be banked as far as this character's identity goes:
-- StoreExport's key, and a scan key other than the upload realm only where the write is
-- local. ReplicateScan.lua asks it on Retail and WoW Forever before a whole-market request,
-- which a store refusing the rows would spend for nothing. A read that raises is no identity.
function shared.identityBankable()
    local okRealm, realm, kind = pcall(scanRealm)
    if not okRealm or not realm then return false end
    local okFaction, faction = pcall(BBB.GetFactionKey, BBB)
    if not (okFaction and (faction == "Alliance" or faction == "Horde")) then return false end
    if kind == "upload" then return true end
    local okLocal, kept = pcall(localStoreOnly)
    if okLocal and kept == true then return true end
    -- A sweep kept on this computer while the market lane is withheld writes there too.
    local okKept, keptHere = pcall(BBB.SweepKeptHere, BBB)
    return okKept and keptHere == true
end

-- Write a protocol-shaped export keyed by data key; a re-scan replaces the prior export
-- unless a fragment would replace a larger, still-fresh one. Returns false and the
-- refusal ("identity", "ruleset", "no-clock", "kept-better", "no-consent"), or true, nil,
-- the key written and the envelope, and for a local write the reading it replaced.
-- `stats.house` "Neutral" names a neutral goblin house's own market.
-- `stats.complete` is the wire label, `stats.walked` retention-only (never written); a
-- proven hole clears both. `stats.takenFrameOnly` selects the shorter keep-better window.
-- `stats.scanType` and `stats.startedAt` are the producer's own: the mechanism and the
-- capture-window start. A local write alone takes `stats.rowCount` (the listings a sweep
-- that keeps no rows read) in place of #rows, and `stats.priceSummaryPacked` (chunks a
-- producer packed in its own turns) in place of packing the summary here.
-- `stats.localOnly` sends the write to the local store whatever the install, and
-- `stats.origin` marks that envelope: "foreign" another addon's answer, "kept" a sweep
-- read while the market lane was withheld.
local function StoreExport(rows, region, stats)
    local self = BBB
    region = region or BBB:GetUploadRegionKey()
    if not region then return false, "identity" end
    -- Re-read the Forever ruleset at the write: a visit that opened under one ruleset and
    -- settles under another must not bank under the first key (ConfirmRulesetKey).
    if type(BBB.ConfirmRulesetKey) == "function" and not BBB:ConfirmRulesetKey(region) then
        return false, "ruleset"
    end
    -- Fail closed on identity: the realm is part of the export key and an uploaded field.
    local realm, kind = scanRealm(region)
    if not realm then return false, "identity" end
    -- GetFactionKey's Neutral is an unreadable faction, never a market: the desktop drops
    -- it off WoW Forever and would misfile it on Forever. A neutral house's own market
    -- comes only through `stats.house` below.
    local faction = BBB:GetFactionKey()
    if faction ~= "Alliance" and faction ~= "Horde" then return false, "identity" end
    local localOnly = (stats and stats.localOnly == true) or localStoreOnly(region)
    -- While the market lane is withheld nothing reaches the upload store, whoever writes.
    if not localOnly and type(BBB.SweepKeptHere) == "function" and BBB:SweepKeptHere(region) then
        return false, "no-consent"
    end
    -- A scan key the upload realm is not keys the local store alone.
    if kind ~= "upload" and not localOnly then return false, "identity" end
    local exports = self:GlobalTable(localOnly and LOCAL_SCAN_STORE or "exports")
    if not exports then return false, "identity" end
    local key
    if kind == "upload" then
        key = region .. "/" .. BBB:GetRealmKey()
    else
        key = region .. "/" .. realm .. "-" .. faction
    end
    -- A neutral goblin house's own market, named only by the caller's tag (the visit's
    -- positive reading): WoW Forever, the player's own faction readable, and never the
    -- local store, which prices this client's faction market alone. The faction gate
    -- above still refuses an unreadable player faction.
    local house = stats and stats.house
    if house ~= nil then
        if house ~= "Neutral" or localOnly or BBB:GetGameVersion() ~= "forever" then
            return false, "identity"
        end
        local upload = BBB:GetUploadFaction()
        if upload ~= "Alliance" and upload ~= "Horde" then return false, "identity" end
        faction = "Neutral"
        key = region .. "/" .. realm .. "-Neutral"
    end
    local now = BBB:ServerNow()
    -- Fail closed on the clock: the desktop rejects an envelope without scannedAt, and the
    -- write would still evict the prior export and skip the keep-better guard.
    if not now then return false, "no-clock" end
    local rowTotal = #rows
    local stated = stats and stats.rowCount
    if localOnly and type(stated) == "number" and stated >= 0 and stated < 2 ^ 53
        and stated == math.floor(stated) then
        rowTotal = stated
    end
    local prior = exports[key]
    local packed = exportPackingOpen()
    -- The incumbent may be packed, flat or legacy nested; exportRowCount counts all three.
    local priorRows = exportRowCount(prior) or 0
    -- A packed incumbent protects nothing under a helper that cannot read it (nor one
    -- whose rows carry variants under a helper that skips that shape), so the fragment
    -- that helper can upload replaces it.
    if type(prior) == "table" and type(prior.auctionsPacked) == "table" and (not packed
        or (prior.svSchema == BBB.SCAN_SV_SCHEMA_VARIANTS and not variantsOpen()))
    then
        priorRows = 0
    end
    -- Nor one stamped for a larger sweep than this session's helper reads.
    if type(prior) == "table" and prior.svSchema == BBB.SCAN_SV_SCHEMA_LARGE
        and BBB:HelperMaxSvSchema() < BBB.SCAN_SV_SCHEMA_LARGE
    then
        priorRows = 0
    end
    -- A local incumbent carries only its stamped rowCount, read as a whole,
    -- non-negative, finite number or 0.
    if localOnly then
        local count = type(prior) == "table" and prior.rowCount or nil
        priorRows = (type(count) == "number" and count >= 0 and count < 2 ^ 53
            and count == math.floor(count)) and count or 0
    end
    -- Only fragments are held back: a sweep that walked the listing always replaces. A
    -- caller that declares neither signal is treated as cut short.
    local complete = stats and stats.complete or false
    -- `complete` implies the walk (the legacy getAll lane declares no `walked`). The
    -- replicate lane declares it for a WoW Forever export of whole items chosen from
    -- every listing, whose size moves with the items that fit, never a Classic prefix.
    local walked = complete or (stats and stats.walked or false)
    -- A taken frame (inferred, and standing on a mass-posted realm) gets a shorter window;
    -- an unreadable tunable must not switch the guard off.
    local keepBetter = BBB.StoredBound(BBB.SCAN_KEEP_BETTER_SECONDS, 6 * 60 * 60)
    if stats and stats.takenFrameOnly then
        keepBetter = BBB.StoredBound(BBB.SCAN_TAKEN_FRAME_KEEP_BETTER_SECONDS, keepBetter)
    end
    -- The incumbent's stamp goes through NormalizeStamp, so a corrupt stamp sorts oldest.
    -- A fragment of at least SCAN_PARTIAL_GRANT_MIN_ROWS rows earns the Classic price
    -- window and is not held back, only where a window can be earned: never on Forever,
    -- and only where the market lane is armed (re-asked here so the exemption cannot widen).
    local grantFloor = BBB.StoredBound(BBB.SCAN_PARTIAL_GRANT_MIN_ROWS, 500)
    local earnsWindow = grantFloor > 0 and rowTotal >= grantFloor
        and BBB:GetGameVersion() ~= "forever"
        and BBB:ScanCollectionAllowed(region)
    -- Nor over a whole-market incumbent until it nears the scan-fresh window's end
    -- (SCAN_WINDOW_RENEWAL_MARGIN_SECONDS); whole means the label or seen >= listingsTotal.
    if earnsWindow and type(prior) == "table" then
        local priorSeen, priorTotal = tonumber(prior.seen), tonumber(prior.listingsTotal)
        local priorWhole = prior.complete == true
            or (priorTotal ~= nil and priorTotal > 0 and priorSeen ~= nil
                and priorSeen >= priorTotal)
        if priorWhole then
            local window = BBB.StoredBound(BBB.SCAN_PRICE_WINDOW_SECONDS, 3 * 60 * 60)
            local ceiling = scanPriceWindowMax()
            if window > ceiling then window = ceiling end
            local margin = math.max(0,
                BBB.StoredBound(BBB.SCAN_WINDOW_RENEWAL_MARGIN_SECONDS, 60 * 60))
            earnsWindow = BBB.NormalizeStamp(prior, "scannedAt") <= now - (window - margin)
        end
    end
    if not walked and not earnsWindow and priorRows > rowTotal and now
        and BBB.NormalizeStamp(prior, "scannedAt") > now - keepBetter
    then
        -- Past the window even a fragment beats a stale export.
        return false, "kept-better"
    end
    -- The local write: only what the scan-fresh source and status surfaces read,
    -- bounded to LOCAL_SCAN_KEEP markets, oldest out first, never the key just written.
    if localOnly then
        local envelope = {
            region = region,
            -- An id key names no realm, so no field calls it one.
            realm = kind ~= "id" and realm or nil,
            faction = faction,
            gameVersion = BBB:GetGameVersion(),
            addonVersion = BBB.version,
            scannedAt = now,
            complete = complete,
            rowCount = rowTotal,
            origin = stats and stats.origin or nil,
            priceSummaryPacked = (stats and type(stats.priceSummaryPacked) == "table"
                and stats.priceSummaryPacked)
                or packSummaryPairs(buildPriceSummary(rows, stats and stats.priceSummary)),
        }
        exports[key] = envelope
        sessionWrites[LOCAL_SCAN_STORE][key] = envelope
        local LOCAL_SCAN_KEEP = 4
        local held = {}
        for heldKey, heldEnvelope in pairs(exports) do
            if heldKey ~= key then
                held[#held + 1] = {
                    key = heldKey, scannedAt = BBB.NormalizeStamp(heldEnvelope, "scannedAt"),
                }
            end
        end
        if #held >= LOCAL_SCAN_KEEP then
            table.sort(held, function(a, b)
                if a.scannedAt == b.scannedAt then return tostring(a.key) < tostring(b.key) end
                return a.scannedAt < b.scannedAt
            end)
            for i = 1, #held - (LOCAL_SCAN_KEEP - 1) do exports[held[i].key] = nil end
        end
        return true, nil, key, envelope, type(prior) == "table" and prior or nil
    end
    -- Packed when this install's helper advertised the parser, flat otherwise. The flat
    -- envelope keeps the exact field set every helper since svSchema 2 reads.
    local envelope = {
        region = region,
        realm = realm,
        faction = faction,
        gameVersion = BBB:GetGameVersion(),
        addonVersion = BBB.version,
        collectionGeneration = BBB:CollectionGeneration(),
        -- On-disk shape version: the desktop's row parsers are exact-length. A packed
        -- envelope is restamped by packExportEnvelope.
        svSchema = BBB.SV_SCHEMA,
        -- The wire enum; a caller that names none writes a whole-market download.
        scanType = stats and stats.scanType or "getAll",
        -- Server epoch, always positive (the clock guard above).
        scannedAt = now,
        -- Optional capture-window start for the desktop's consent bound.
        scanStartedAt = stats and stats.startedAt or nil,
        -- Local-only: pages actually read and the client's advertised listing total.
        pagesSeen = stats and stats.pagesSeen or nil,
        listingsTotal = stats and stats.listingsTotal or nil,
        complete = complete,
        -- Local-only diagnostics: `stopReason` (finishPagedSweep's vocabulary), `resumable`
        -- (a request, not proof of a cursor), `seen` (raw listings, cumulative).
        stopReason = stats and stats.stopReason or nil,
        resumable = stats and stats.resumable or false,
        seen = stats and stats.seen or nil,
        -- Flat (svSchema 2) when the gate is closed, in [itemId, quantity, unitBuyout,
        -- minBid, timeLeft] order. Absent when packed.
        auctionsFlat = not packed and flattenExportRows(rows) or nil,
        -- The sweep's own map where it handed one, so the rows are walked once.
        priceSummary = not packed and buildPriceSummary(rows, stats and stats.priceSummary)
            or nil,
    }
    -- The client build that read these rows: a tamper tripwire the helper checks. Each
    -- field is written only in the shape a real client answers, else omitted.
    local buildRead, clientVersion, clientBuild, _, clientInterface =
        BBB.ClientCallAll(_G.GetBuildInfo)
    if not buildRead then clientVersion, clientBuild, clientInterface = nil, nil, nil end
    if type(clientVersion) ~= "string" or #clientVersion > 16
        or not clientVersion:find("^%d+%.%d+%.%d+$")
    then
        clientVersion = nil
    end
    clientBuild, clientInterface = tonumber(clientBuild), tonumber(clientInterface)
    if not (clientBuild and clientBuild >= 1 and clientBuild <= 2147483647
        and clientBuild == math.floor(clientBuild))
    then
        clientBuild = nil
    end
    if not (clientInterface and clientInterface >= 1 and clientInterface <= 2147483647
        and clientInterface == math.floor(clientInterface))
    then
        clientInterface = nil
    end
    envelope.clientVersion = clientVersion
    envelope.clientBuild = clientBuild
    envelope.clientInterface = clientInterface
    -- Packed from the lane's own packer when it mirrors these rows, else packed here.
    if packed then packExportEnvelope(envelope, rows, stats) end
    -- Past the rows every desktop app reads whole, the stamp only one that reads such a
    -- sweep accepts: any other skips it whole rather than uploading its first 200,000 rows.
    if (envelope.rowCount or #rows) > BBB.SCAN_WHOLE_READ_ROWS then
        envelope.svSchema = BBB.SCAN_SV_SCHEMA_LARGE
    end
    exports[key] = envelope
    -- Not on disk until the next flush, which is what the prune's order reads.
    sessionWrites.exports[key] = envelope
    -- The export supersedes any standalone summary of the same market.
    local held = self.db.global[LOCAL_SCAN_STORE]
    if type(held) == "table" then held[key] = nil end
    self:PruneExports(key)
    for i = 1, #exportStoredListeners do pcall(exportStoredListeners[i], key, envelope) end
    return true, nil, key, envelope
end

-- ── A WoW Forever sweep's own levels ────────────────────────────────────────
--
-- A sweep's min buyout far under the rest of its own listings is a listing to buy, not
-- what the item is worth. After a WoW Forever sweep is stored, each item with at least
-- PRICE_LOW_OUTLIER_MIN_LISTINGS priced listings whose min unit buyout is under
-- PRICE_LOW_OUTLIER_PERCENT of the sweep's own lowest-slice level keeps that level, in the
-- envelope's `lowLevelsPacked` (the summary's `id:unit` grammar), which ScanPrices.lua
-- reads beside the summary. Only the sweep's own listings judge it, only an item
-- ItemVersionKind reads as "item" is judged, and a goblin house's sweep never is.

-- The website's lowest-slice market value of one item's listings, in copper or nil:
-- export rows, read at cell 2 (the quantity) and cell 3 (the unit price) and never
-- reordered. Sorted by unit price, then quantity, and read unit by unit: the cheapest 15
-- percent of the units always taken, the slice extended to at most 30 percent while each
-- listing's unit price is at most 1.2 times the last; the slice's units over 1.5 times its
-- mean dropped; the mean of the rest, rounded half up, at least 1. Only a finite unit price
-- above 0 and a whole quantity in [1, 2^53) count; nil where none does or the value passes
-- 2^53. Published on the seam as `lowestSliceMarketValue`.
local lowestSlice
do
    local SAFE = 2 ^ 53 - 1
    local BASE_PERCENT, MAX_PERCENT, STEP, DROP = 15, 30, 1.2, 1.5
    local sort = table.sort

    -- The quantity-weighted mean of the slice's entries priced at or under `cut` (all
    -- where nil), or the plain mean of their prices where a sum would pass 2^53.
    local function sliceMean(prices, takes, n, cut)
        local total, quantity, unitSum, count = 0, 0, 0, 0
        for k = 1, n do
            local price = prices[k]
            if cut == nil or price <= cut then
                total = total + price * takes[k]
                quantity = quantity + takes[k]
                unitSum = unitSum + price
                count = count + 1
            end
        end
        if count == 0 or quantity <= 0 then return nil end
        if total <= SAFE and quantity <= SAFE then return total / quantity end
        return unitSum / count
    end

    lowestSlice = function(listings)
        -- Grouped by price, so a deep book sorts its distinct prices and each price's
        -- quantities with the native comparison, in the website's order exactly.
        local groups, distinct, d = {}, {}, 0
        for i = 1, #listings do
            local row = listings[i]
            if type(row) == "table" then
                local quantity, price = row[2], row[3]
                if type(price) == "number" and price == price and price > 0
                    and price < math.huge and type(quantity) == "number" and quantity >= 1
                    and quantity <= SAFE and quantity == floor(quantity) then
                    local held = groups[price]
                    if held == nil then
                        d = d + 1
                        distinct[d] = price
                        groups[price] = quantity
                    elseif type(held) == "number" then
                        groups[price] = { held, quantity }
                    else
                        held[#held + 1] = quantity
                    end
                end
            end
        end
        if d == 0 then return nil end
        sort(distinct)
        local units = 0
        for k = 1, d do
            local held = groups[distinct[k]]
            if type(held) == "number" then
                units = units + held
            else
                sort(held)
                for j = 1, #held do units = units + held[j] end
            end
        end
        local base = floor(units * BASE_PERCENT / 100)
        local limit = math.max(1, floor(units * MAX_PERCENT / 100))
        local prices, takes, m, taken, previous = {}, {}, 0, 0, nil
        for k = 1, d do
            local price = distinct[k]
            if taken >= limit then break end
            if previous ~= nil and taken >= base and price > previous * STEP then break end
            local held = groups[price]
            local single = type(held) == "number"
            for j = 1, single and 1 or #held do
                if taken >= limit then break end
                local take = math.min(single and held or held[j], limit - taken)
                m = m + 1
                prices[m], takes[m] = price, take
                taken = taken + take
            end
            previous = price
        end
        local mean = sliceMean(prices, takes, m, nil)
        if mean == nil then return nil end
        local value = sliceMean(prices, takes, m, mean * DROP)
        if value == nil then return nil end
        -- Half up, as the website rounds; floor(value + 0.5) is off by one just under a half.
        local rounded = floor(value)
        if value - rounded >= 0.5 then rounded = rounded + 1 end
        if rounded > SAFE then return nil end
        return math.max(1, rounded)
    end
end

-- The level pass over one stored sweep, in steps: `step(budget, overdue)` reads at most
-- `budget` rows (a judged item counts its listings), stopping early once `overdue()`
-- (asked every 64 rows and after each judged item) says the turn is spent, and answers
-- whether the pass is done; `levels()` is then every item set aside, uncapped. `prices`
-- is the sweep's published map: an item is judged only where its rows' min is that
-- figure, so they hold its every listing, and only where `judged(id)` answers true.
-- Neither table may change between steps.
local newLevelPass
do
    -- The slice's widest share of an item's units (lowestSlice).
    local SLICE_PERCENT = 30

    newLevelPass = function(rows, prices, percent, minListings, judged)
        local count, units, cheap, low = {}, {}, {}, {}
        local verdicts, listings, order = {}, {}, {}
        local levels = {}
        local phase, index, total = 1, 0, #rows
        local pass = {}

        -- Whether `id` may be set aside, decided at its first row in the second walk. An
        -- item whose units priced at most 100 / percent times its min fill the widest
        -- slice is valued at most that, so its min cannot be under the bound.
        local function candidate(id)
            local n, min = count[id], prices[id]
            if n == nil or n < minListings or low[id] ~= min then return false end
            if (cheap[id] or 0) >= math.max(1, floor(units[id] * SLICE_PERCENT / 100)) then
                return false
            end
            return judged(id) == true
        end

        function pass:step(budget, overdue)
            local processed = 0
            while phase < 3 do
                if index >= total then
                    phase, index = phase + 1, 0
                else
                    index = index + 1
                    processed = processed + 1
                    local row = rows[index]
                    local id = type(row) == "table" and row[1] or nil
                    local min = id ~= nil and prices[id] or nil
                    local quantity, price = min and row[2], min and row[3]
                    if type(price) == "number" and price > 0 and price < math.huge
                        and type(quantity) == "number" and quantity >= 1
                        and quantity < 2 ^ 53 and quantity == floor(quantity) then
                        if phase == 1 then
                            count[id] = (count[id] or 0) + 1
                            units[id] = (units[id] or 0) + quantity
                            if price * percent <= min * 100 then
                                cheap[id] = (cheap[id] or 0) + quantity
                            end
                            if low[id] == nil or price < low[id] then low[id] = price end
                        else
                            local verdict = verdicts[id]
                            if verdict == nil then
                                verdict = candidate(id)
                                verdicts[id] = verdict
                                if verdict then
                                    listings[id] = {}
                                    order[#order + 1] = id
                                end
                            end
                            if verdict then
                                local held = listings[id]
                                held[#held + 1] = row
                            end
                        end
                    end
                    if processed >= budget then return false end
                    if overdue and processed % 64 == 0 and overdue() then return false end
                end
            end
            while index < #order do
                index = index + 1
                local id = order[index]
                local held = listings[id]
                listings[id] = nil
                processed = processed + #held
                local level = lowestSlice(held)
                local bound = level and floor(level * percent / 100) or 0
                if bound > 0 and prices[id] < bound then levels[id] = level end
                if processed >= budget or (overdue and overdue()) then
                    return index >= #order
                end
            end
            return true
        end

        function pass:levels() return levels end
        return pass
    end
end

-- At most this many items keep a level, the largest level-to-min ratios first.
local LOW_LEVELS_MAX = 64

-- `levels` cut to LOW_LEVELS_MAX by that order, ties to the lower item id.
local function capLevels(levels, prices)
    local ids = {}
    for id in pairs(levels) do ids[#ids + 1] = id end
    if #ids <= LOW_LEVELS_MAX then return levels end
    table.sort(ids, function(a, b)
        local ra, rb = levels[a] / prices[a], levels[b] / prices[b]
        if ra ~= rb then return ra > rb end
        return a < b
    end)
    local kept = {}
    for i = 1, LOW_LEVELS_MAX do kept[ids[i]] = levels[ids[i]] end
    return kept
end

-- The pass in flight's finish, nil once it settled: a newer store supersedes it, and a
-- /reload or logout runs it (OnScanLevelPassLogout) before SavedVariables are written.
local levelPassFinish = nil

-- After the scan lanes' own logout finish (priority 0), whose store can start a pass, and
-- before SavedVarsBudget.lua's net (90), which measures the field the pass writes.
local LEVEL_PASS_LOGOUT_PRIORITY = 50

-- Set aside what `rows` hold under `envelope`, just stored at `key`, in bounded turns after
-- the store's own frame (the replicate lane's, SCAN_WORK_BUDGET_MS each), or at once
-- where the client takes no timer. Writes only into the envelope the store still holds,
-- and only one that carries the packed summary.
local function setAsideLowListings(rows, prices, key, envelope)
    levelPassFinish = nil
    if type(rows) ~= "table" or type(prices) ~= "table" or next(prices) == nil
        or type(envelope) ~= "table" or type(envelope.priceSummaryPacked) ~= "table"
        or type(BBB.ItemVersionKind) ~= "function" then
        return
    end
    local percent = BBB.StoredBound(BBB.PRICE_LOW_OUTLIER_PERCENT, 20)
    if percent <= 0 or percent > 100 then return end
    local function readsAsItem(id)
        local ok, kind = pcall(BBB.ItemVersionKind, BBB, id)
        return ok and kind == "item"
    end
    local pass = newLevelPass(rows, prices, percent,
        BBB.StoredBound(BBB.PRICE_LOW_OUTLIER_MIN_LISTINGS, 10), readsAsItem)
    local finishNow
    local function settle()
        if levelPassFinish == finishNow then levelPassFinish = nil end
        local levels = capLevels(pass:levels(), prices)
        if next(levels) == nil then return end
        local at = key
        if not (rawequal(currentEnvelope(key), envelope)
            or rawequal(currentEnvelope(key, LOCAL_SCAN_STORE), envelope)) then
            -- The repair can move a local reading to its realm's key while the pass runs.
            at = movedTo[envelope]
            if not rawequal(currentEnvelope(at, LOCAL_SCAN_STORE), envelope) then return end
        end
        envelope.lowLevelsPacked = packSummaryPairs(levels)
        shared.adoptScanLevels(at, envelope)
    end
    finishNow = function()
        pass:step(math.huge)
        settle()
    end
    local turn
    turn = function()
        if levelPassFinish ~= finishNow then return end
        local clock = rawget(_G, "debugprofilestop")
        if type(clock) ~= "function" then clock = nil end
        local startedAt = clock and BBB.PlainValue(clock())
        if type(startedAt) ~= "number" then clock = nil end
        local budgetMs = BBB.StoredBound(BBB.SCAN_WORK_BUDGET_MS, 2)
        -- A reading the client hands back as a secret ends the slice.
        local overdue = clock and function()
            local now = BBB.PlainValue(clock())
            return type(now) ~= "number" or now - startedAt >= budgetMs
        end
        local rowBudget = 4 * math.max(1, BBB.StoredBound(BBB.SCAN_ROWS_PER_TICK, 500))
        if pass:step(rowBudget, overdue) then return settle() end
        if not BBB.ClientAfter(0, turn) then finishNow() end
    end
    levelPassFinish = finishNow
    if type(BBB.AddEventListener) == "function" then
        pcall(BBB.AddEventListener, BBB, "PLAYER_LOGOUT", "OnScanLevelPassLogout",
            LEVEL_PASS_LOGOUT_PRIORITY)
    end
    if not BBB.ClientAfter(0, turn) then finishNow() end
end

-- The PLAYER_LOGOUT listener, which /reload fires too: the pass in flight finishes now,
-- so the envelope is written with its levels.
function BBB:OnScanLevelPassLogout()
    local finish = levelPassFinish
    levelPassFinish = nil
    if finish then finish() end
end

-- ── THE RECORD-WRITER SEAM (ReplicateScan.lua's only route to disk) ─────────
--
-- A second entry to StoreExport, not a second writer: it hands the store the producer's
-- facts, then adopts prices and reports, as every legacy finisher does. Handed to the
-- scan lanes as `shared.records`.
local records = {}

-- The protocol's 1..4 time-left band: both producers must clamp identically, or a 0
-- fails the whole upload.
records.timeLeftBand = clampTimeLeft

-- The per-edition export ceiling, through the function the legacy lanes read.
records.maxRows = scanMaxRows

-- Whether this session writes the export packed (StoreExport's gate).
records.packing = exportPackingOpen

-- Whether the packed rows may carry each listing's variant (the helper reads svSchema 4).
records.variantsOpen = variantsOpen

-- Whether this edition's companion sweep is its price feed: WoW Forever, where the site
-- publishes a large incomplete sweep item by item. Elsewhere a sweep is a quarantined
-- observation. An unreadable version is not Forever.
function records.sweepIsFeed()
    local ok, version = pcall(BBB.GetGameVersion, BBB)
    return ok and version == "forever"
end

-- A packer for one visit's rows, or nil when the gate is closed; `store` takes its chunks
-- and digest instead of packing the market again. It writes a row's sixth cell only
-- while variantsOpen answers.
function records.newPacker()
    if not exportPackingOpen() then return nil end
    return newExportPacker(variantsOpen())
end

-- A summary packer a sweep that keeps no rows drives in its own bounded turns; its chunks
-- reach `store` as opts.summaryPacked.
records.newSummaryPacker = newSummaryPacker

-- Whether the level pass a store started still reads its rows (setAsideLowListings).
function records.levelPassPending()
    return levelPassFinish ~= nil
end

-- ── The Retail own scan's truth rule ────────────────────────────────────────
-- One figure per item id describes an item only where its listings do not differ by item
-- level, bonus or species, so a Retail own scan prices no weapon (class 2), armor (4),
-- battle pet (17) or profession equipment (19), no Pet Cage (82800, every caged species),
-- and no item whose class cannot be read. Commodities, reagents (each quality tier its own
-- id), consumables, recipes, gems, mounts, toys and pets in item form keep their figure.
-- Read once per item at the producer, inside its turn budget, and again by the login
-- rebuild of a Retail summary (ScanPrices.lua), the two ways into the price snapshot.
local OWN_SCAN_VARIANT_CLASSES = { [2] = true, [4] = true, [17] = true, [19] = true }
local OWN_SCAN_VARIANT_ITEM_IDS = { [82800] = true }

-- The client's instant item-class reader, or nil: C_Item's member, else the bare global
-- older clients alias. Resolved once per turn by the caller.
function records.itemClassReader()
    local ns = rawget(_G, "C_Item")
    if type(ns) == "table" then
        local read, f = pcall(function() return ns.GetItemInfoInstant end)
        if read and type(f) == "function" then return f end
    end
    local bare = rawget(_G, "GetItemInfoInstant")
    return type(bare) == "function" and bare or nil
end

-- Whether a Retail own scan may price `itemId`, through `reader` (itemClassReader's).
function records.ownScanPriceable(itemId, reader)
    if OWN_SCAN_VARIANT_ITEM_IDS[itemId] or type(reader) ~= "function" then return false end
    local ok, _, _, _, _, _, classID = pcall(reader, itemId)
    if not ok or type(classID) ~= "number" then return false end
    return not OWN_SCAN_VARIANT_CLASSES[classID]
end

-- Store `rows` as this market's export (not `commit`: the action contract treats a
-- shipped `commit` as a player-confirmed act). opts: region, house ("Neutral" for a
-- neutral goblin house's own market, else nil), scanType ("getAll" | "partial"),
-- startedAt, manual (whether a refusal reaches chat), priceMap, uniqueCount, packer (used
-- only where its count matches `rows`), levelRows (every row the sweep held, where it
-- holds more than `rows`: what the level pass reads), versions (what a sweep kept here read of
-- each version, ScanVersions.lua's `keepVersions`), stats, and the read's facts: read
-- (listings read), priced ("whole" for a read of every listing, "none" for one that priced
-- nothing) and withheld (items a whole read left unpriced). A sweep that keeps no rows hands
-- an empty `rows` with rowCount (the listings it read), summaryPacked (its own summary chunks)
-- and ownedPrices (its map is adopted as the snapshot, not copied: it is done with it).
-- localOnly keeps the write in the local store whatever the install, and origin marks
-- the envelope: "foreign" another addon's answer, which unless a player's press adopted it
-- says nothing and, where it stored nothing, leaves the last verdict as it was; "kept" a
-- sweep read while the market lane was withheld, which reports as any own sweep.
-- Returns (stored, refusal, the rows the export carries where the write was an export).
function records.store(rows, opts)
    opts = opts or {}
    if type(rows) ~= "table" then return false, "identity" end
    local manual = opts.manual and true or false
    local stats = opts.stats or {}
    stats.scanType = opts.scanType == "partial" and "partial" or "getAll"
    stats.startedAt = tonumber(opts.startedAt) or nil
    stats.house = opts.house
    -- The visit's own map and packer stand in, so the rows are walked once.
    if stats.priceSummary == nil then stats.priceSummary = opts.priceMap end
    if stats.packer == nil then stats.packer = opts.packer end
    local count = #rows
    local stated = opts.rowCount
    if type(stated) == "number" and stated >= 0 and stated < 2 ^ 53
        and stated == math.floor(stated) then
        count = stated
        stats.rowCount = stated
    end
    if type(opts.summaryPacked) == "table" then stats.priceSummaryPacked = opts.summaryPacked end
    local origin = (opts.origin == "foreign" or opts.origin == "kept") and opts.origin or nil
    stats.localOnly = opts.localOnly == true or nil
    stats.origin = origin
    -- Read before this sweep's own prices are adopted.
    local okPriced, pricedBefore = pcall(BBB.HasPrices, BBB)
    local stored, reason, key, envelope, replaced = StoreExport(rows, opts.region, stats)
    local sharedRows = nil
    if stored and type(envelope) == "table"
        and (envelope.auctionsPacked ~= nil or envelope.auctionsFlat ~= nil) then
        sharedRows = exportRowCount(envelope)
    end
    local priced = opts.priced == "none" and "none"
        or (stored and opts.priced == "whole" and "whole") or nil
    local facts = { read = tonumber(opts.read), priced = priced,
        withheld = priced == "whole" and tonumber(opts.withheld) or nil,
        uploads = sharedRows ~= nil, first = okPriced and pricedBefore ~= true }
    -- A sweep kept on this computer files its versions' prices, and what the reading it replaced
    -- held that nothing prices now (ScanVersions.lua), into the envelope in turns of its own:
    -- before the snapshot is adopted, whose listeners read the versions too.
    if stored and type(opts.versions) == "table" and type(shared.keepVersions) == "function" then
        shared.keepVersions(key, envelope, replaced, opts.versions, opts.priceMap)
    end
    -- Adopt prices only where the write landed, and only under the key it landed at: a
    -- refusal leaves the snapshot describing the incumbent.
    adoptScanPrices({ priceMap = opts.priceMap, owned = opts.ownedPrices and true or nil },
        stored, key, envelope)
    -- A goblin house's sweep prices no surface of this client, so nothing in it is judged.
    if stored and opts.house == nil and records.sweepIsFeed() then
        setAsideLowListings(type(opts.levelRows) == "table" and opts.levelRows or rows,
            opts.priceMap, key, envelope)
    end
    if origin == "foreign" and not manual then
        if not stored then return stored, reason end
    else
        reportStoreOutcome(stats.complete and true or false, stored, reason, count,
            opts.uniqueCount, manual, nil, nil, opts.house, origin, facts)
    end
    -- The verdict GetLastScanOutcome serves, in the shape the legacy finishers write.
    lastOutcome = {
        complete = stats.complete and true or false,
        resumable = stats.resumable and true or false,
        parked = false,
        stored = stored and true or false,
        reason = reason,
        rows = count,
        banked = count,
        seen = tonumber(stats.seen) or count,
        pages = tonumber(stats.pagesSeen) or 0,
        manual = manual,
        -- The market the rows went to: "Neutral" never prices this client's tooltips.
        house = opts.house,
        origin = origin,
        read = facts.read,
        priced = facts.priced,
        withheld = facts.withheld,
        sharedRows = sharedRows,
    }
    notifyScanState()
    return stored, reason, sharedRows
end

-- The verdict for a visit that ended with no rows (recordEmptyOutcome's replicate twin).
-- `reason` is a refusal before the store ("ruleset") or "no-whole-item" (rows were read
-- and no item could be kept whole); `seen` the listings the visit read, which tells a
-- read that kept nothing apart from one that read nothing.
function records.settleEmpty(manual, reason, seen)
    lastOutcome = {
        complete = false, resumable = false, parked = false,
        stored = false, reason = reason, rows = 0, banked = 0, seen = tonumber(seen) or 0,
        pages = 0, manual = manual and true or false,
    }
    notifyScanState()
end

-- The replicate lane's work figures for the verdict its store just wrote.
function records.noteTiming(worstTurnMs, packMs)
    if not lastOutcome or type(worstTurnMs) ~= "number" or type(packMs) ~= "number" then
        return
    end
    lastOutcome.worstTurnMs, lastOutcome.packMs = worstTurnMs, packMs
end

-- This file's half of the shared seam.
shared.LOCAL_SCAN_STORE = LOCAL_SCAN_STORE
shared.localStoreOnly = localStoreOnly
shared.scanMaxRows = scanMaxRows
shared.scanPriceWindowMax = scanPriceWindowMax
shared.clampTimeLeft = clampTimeLeft
shared.currentEnvelope = currentEnvelope
shared.exportRows = exportRows
shared.exportStoredListeners = exportStoredListeners
shared.notifyScanState = notifyScanState
shared.reportStoreOutcome = reportStoreOutcome
shared.scanChatSwitchedOff = scanChatSwitchedOff
shared.itemClassReader = records.itemClassReader
shared.ownScanPriceable = records.ownScanPriceable
shared.StoreExport = StoreExport
shared.records = records
shared.lowestSliceMarketValue = lowestSlice
shared.newLevelPass = newLevelPass
shared.LOW_LEVELS_MAX = LOW_LEVELS_MAX
