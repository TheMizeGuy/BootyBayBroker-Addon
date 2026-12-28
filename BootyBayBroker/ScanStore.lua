-- The scan export store every scan writes through: row formats, the packed writer and its digest,
-- what is kept or dropped, and the verdict of the last scan. Nothing that writes an export, or
-- hears one written, may be a field of `BBB`: any addon can get that table from AceAddon. The scan
-- files share the writers through `shared` alone.

local _, BBB = ...

-- What the scan files share, filled in as each loads. `ScanSeal.lua` loads after them and takes it
-- off `BBB`.
local shared = {}
BBB._scanShared = shared

local floor = math.floor

-- The game loads the saved file as one Lua 5.1 chunk with at most 262,143 different constants; past
-- that it does not compile and every export is lost. A flat row costs one constant per different
-- number, a packed chunk of rows costs one in all, so these caps count packed rows. With
-- `aggregate` the answer is the cap over all kept exports, else the cap of one scan.
local defaultScanMaxRows
do
    local SCAN_LOADING_MAX_ROWS = 40000
    -- The most rows every desktop app version reads whole.
    local SCAN_FOREVER_MAX_ROWS = 200000
    local SCAN_LOADING_AGGREGATE_SWEEPS = 4
    local SCAN_FOREVER_AGGREGATE_SWEEPS = 2
    -- An app that does not know `SCAN_SV_SCHEMA_LARGE` skips a larger export whole, so only one
    -- that does may raise the cap past 200,000 rows.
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
-- What one flat or nested row weighs in packed rows, by its size in the file.
local EXPORT_FLAT_ROW_WEIGHT = 4
-- Set only for a known client. WoW Forever's cap per scan stays unset because it follows
-- `APP_INFO`, which loads after this file; Retail writes no export.
if BBB.INTERFACE and BBB:GetGameVersion() ~= "retail" then
    if BBB:GetGameVersion() ~= "forever" then
        BBB.SCAN_MAX_ROWS = BBB.SCAN_MAX_ROWS or defaultScanMaxRows()
    end
    BBB.SCAN_EXPORT_MAX_TOTAL_ROWS = BBB.SCAN_EXPORT_MAX_TOTAL_ROWS or defaultScanMaxRows(true)
end

-- How long a larger earlier export is protected from a smaller unfinished scan. It expires so that
-- a shrinking market still gets through.
BBB.SCAN_KEEP_BETTER_SECONDS = BBB.SCAN_KEEP_BETTER_SECONDS or 6 * 60 * 60
-- The shorter protection when only a page that looked already read kept the scan from being
-- complete: on a realm full of identical listings that happens on every scan.
BBB.SCAN_TAKEN_FRAME_KEEP_BETTER_SECONDS = BBB.SCAN_TAKEN_FRAME_KEEP_BETTER_SECONDS
    or 30 * 60
-- Must match the website's own minimum. A Classic scan of at least this many listings may replace a
-- larger one even if it stopped early, so that the website receives it. Zero or less turns that
-- off.
BBB.SCAN_PARTIAL_GRANT_MIN_ROWS = BBB.SCAN_PARTIAL_GRANT_MIN_ROWS or 500
-- Such a scan may replace a whole-market export only once less than this is left of that export's
-- price window.
BBB.SCAN_WINDOW_RENEWAL_MARGIN_SECONDS = BBB.SCAN_WINDOW_RENEWAL_MARGIN_SECONDS or 60 * 60

-- The verdict of the last scan, or nil; kept for this session only.
local lastOutcome = nil
function shared.setLastOutcome(record) lastOutcome = record end
function shared.getLastOutcome() return lastOutcome end

-- The website refuses a time-left band outside 1 to 4.
local function clampTimeLeft(v)
    v = tonumber(v) or 1
    if v < 1 then return 1 elseif v > 4 then return 4 else return v end
end

-- Any addon can assign to `BBB`, so every `SCAN_*` setting is read through `BBB.StoredBound`
-- (unreadable means the shipped default) or `BBB.StoredBudget` (unreadable means 0).
local function scanMaxRows()
    local default = defaultScanMaxRows()
    local cap = BBB.StoredBound(BBB.SCAN_MAX_ROWS, default)
    -- On WoW Forever the default is what the desktop app can read, so no setting may go past it.
    if cap > default and BBB:GetGameVersion() == "forever" then return default end
    return cap
end

function BBB:ScanRowCap()
    return scanMaxRows()
end

if type(BBB._seams) == "table" then
    BBB._seams.ScanRowCaps = function()
        return scanMaxRows(),
            BBB.StoredBound(BBB.SCAN_EXPORT_MAX_TOTAL_ROWS, defaultScanMaxRows(true))
    end
end

-- The longest a scan's own prices may count as fresh, whatever the setting says.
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
-- Called with `(key, envelope)` after each export is written and with nil when one is withdrawn. A
-- listener gets the stored table itself, so only our own files may register.
local exportStoredListeners = {}
local function registerExportStoredListener(fn)
    if type(fn) ~= "function" then return false end
    exportStoredListeners[#exportStoredListeners + 1] = fn
    return true
end
shared.registerExportStoredListener = registerExportStoredListener

-- ── The local store: the player's own prices, never uploaded ──────────────
--
-- The desktop app's reader skips `db.global.localScanPrices`. It holds one lowest price per item
-- and no listings, survives a withdrawal of consent, and stays when the desktop app is installed
-- until a newer scan replaces it.
local LOCAL_SCAN_STORE = "localScanPrices"

-- Whether a scan stays on this computer. Retail is decided by edition alone, so no other rule can
-- send a Retail scan to the export.
local function localStoreOnly(region)
    if type(BBB.IsStandalone) == "function" and BBB:IsStandalone() then return true end
    local okVersion, version = pcall(BBB.GetGameVersion, BBB)
    if not okVersion or version == "retail" then return true end
    return type(BBB.LocalSweepOnlyMarket) == "function" and BBB:LocalSweepOnlyMarket(region)
end

-- Reading `db.global` can raise on a corrupt section, so callers wrap this in a pcall.
local function readExports(store)
    return BBB.db.global[store or "exports"]
end

-- ── The export's row formats, read in the desktop app by `savedvars/account/scans.rs` ──
-- - packed (`svSchema` 3): `auctionsPacked`, strings of `packRows` rows, cells joined by `,` and
--   rows by `;`; in `svSchema` 4 a row may have a sixth cell, the variant id (1 to 99999)
-- - flat (`svSchema` 2): `auctionsFlat`, five numbers a listing in one array
-- - nested: `auctions`, one table a listing, from older addons; only read
local EXPORT_ROW_STRIDE = 5

-- Lowest unit buyout by item id, which the login rebuild reads instead of the rows. A scan's own
-- `map` is preferred because it also prices listings past the row cap; it is copied because a
-- resumed scan keeps writing to it.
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

-- A cell that is not a number is written as 0, because a hole would shift every cell after it.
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
-- The desktop app recomputes `rowsDigest` over the chunks and `headerText`, so a change to either,
-- or to the folding, needs a new `svSchema`. It shows an edited file; it is not a signature. Cells
-- use `%d` only when they fit 32 bits, because Lua 5.1 on Windows casts `%d` to a 32-bit long;
-- `tostring` would round large numbers. The sizes are locals so that no addon can raise them.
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

    -- Both halves stay below 2^31, so the products are exact in Lua's doubles.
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

    -- The desktop app builds the same string; keep the order and the formats.
    local function headerText(envelope)
        local function text(v) return type(v) == "string" and v or "" end
        local function number(v) return type(v) == "number" and format("%.0f", v) or "" end
        return "|" .. text(envelope.region) .. "|" .. text(envelope.realm)
            .. "|" .. text(envelope.faction) .. "|" .. text(envelope.gameVersion)
            .. "|" .. text(envelope.scanType) .. "|" .. number(envelope.scannedAt)
            .. "|" .. (envelope.complete and "1" or "0") .. "|" .. number(envelope.rowCount)
    end

    -- Whether this install's desktop app reads the packed format. Constant within a session, except
    -- that a live slot can change `APP_INFO`.
    exportPackingOpen = function()
        local packedSchema = BBB.SCAN_SV_SCHEMA_PACKED
        if type(packedSchema) ~= "number" or type(BBB.HelperMaxSvSchema) ~= "function" then
            return false
        end
        return BBB:HelperMaxSvSchema() >= packedSchema
    end

    -- Asked when a scan opens its packer and again when it stores, since a live slot can change
    -- `APP_INFO` in between.
    variantsOpen = function()
        local variantSchema = BBB.SCAN_SV_SCHEMA_VARIANTS
        return exportPackingOpen() and type(variantSchema) == "number"
            and BBB:HelperMaxSvSchema() >= variantSchema
    end

    -- Formats rows as they come and folds each full chunk into the digest. `finish` works on a
    -- copy, so a scan that was stored when the house closed can go on adding rows when it resumes.
    newExportPacker = function(withVariants)
        local chunks, pending, n, count, variants = {}, {}, 0, 0, 0
        local h1, h2 = 0, 0
        -- The digest state and chunks of the last `finish`.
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
        -- Valid only after `finish`.
        function packer:digestState()
            return d1, d2
        end
        function packer:digest(envelope)
            local e1, e2 = foldBytes(d1, d2, headerText(envelope))
            return format("d1:%.0f:%.0f", e1, e2)
        end
        return packer
    end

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
    packSummaryPairs = packSummary

    -- `packSummary` in bounded turns, for a map too large for one frame. `step` answers true once
    -- every pair is packed. The map must take no new key between steps, because `next` resumes from
    -- the last one.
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

    -- Use the scan's own packer only if it holds exactly these rows and no variant cell this
    -- desktop app cannot read; otherwise pack the rows again. The digest comes last, because it
    -- covers `rowCount`.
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
-- They must not raise on any saved data, because drawing, pruning and login code calls them.
local exportRowCount, exportRows
do
    local find, byte = string.find, string.byte
    local SEMICOLON, COMMA = byte(";"), byte(",")
    -- Limits how far a hand-edited `packRows` can make one read walk.
    local PACK_ROWS_READ_MAX = 100000
    -- Five cells and the position after them, then the optional variant id.
    local ROW_PATTERN = "^(%d+),(%d+),(%d+),(%d+),(%d+)()"
    local VARIANT_PATTERN = "^,(%d+)()"
    local VARIANT_MAX = 99999

    -- Nil when the stored sizes cannot be true.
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

    -- Answers the position after the row, then its cells. A corrupt row loses only itself: the walk
    -- goes on at the next `;`.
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

    -- Nil when there is no readable row array; an empty one answers 0.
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

    -- One row of a flat or nested envelope.
    local function exportRowTuple(envelope, i)
        local flat = envelope.auctionsFlat
        if type(flat) == "table" then
            local base = (i - 1) * EXPORT_ROW_STRIDE
            if base + EXPORT_ROW_STRIDE > #flat then return nil end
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

    -- Iterates over the readable listings among the first `limit` positions. It allocates no table
    -- per row.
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
                        -- A corrupt chunk may yield fewer rows than it holds, so the position is
                        -- set from the chunk's number.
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

-- The stored envelope or nil. It must never raise: tooltips reach it, and `db.global` can raise on
-- a corrupt section.
local function currentEnvelope(key, store)
    if type(key) ~= "string" or not BBB.db then return nil end
    local ok, exports = pcall(readExports, store)
    if not ok or type(exports) ~= "table" then return nil end
    local envelope = exports[key]
    if type(envelope) ~= "table" then return nil end
    return envelope
end

-- When a stored scan was made, to weigh it against another: 0, the oldest, where nothing says or the
-- time is ahead of the clock. Such a scan prices nothing, so it may keep none out that does.
function shared.madeAt(envelope)
    local at = BBB.NormalizeStamp(envelope, "scannedAt")
    return BBB:HasPassed(at) and at or 0
end

-- In a pcall, because an error in a listener must never end a scan.
local function notifyScanState()
    if BBB.OnScanStateChanged then pcall(BBB.OnScanStateChanged, BBB) end
end

-- The verdict of the last finished scan, never of one still running. Do not clear it in
-- `abandonScan`, which runs right after the house closing wrote it.
function BBB:GetLastScanOutcome()
    if not lastOutcome then return nil end
    return {
        complete  = lastOutcome.complete,   -- the wire label the finisher wrote
        resumable = lastOutcome.resumable,  -- the ending asks for a cursor (a request)
        parked    = lastOutcome.parked,     -- saveResumePoint actually WROTE a cursor
        stored    = lastOutcome.stored,     -- StoreExport's first return
        -- `StoreExport`'s refusal, "sweep-failed" after an error, or "no-whole-item"
        -- (`settleEmpty`). Readers must accept a value they do not know.
        reason    = lastOutcome.reason,
        rows      = lastOutcome.rows,
        -- Rows read during this visit; `rows` also counts those a resumed scan began with.
        banked    = lastOutcome.banked,
        -- Listings looked at during this visit, kept or not: tells "read nothing" from "read, none
        -- usable".
        seen      = lastOutcome.seen,
        pages     = lastOutcome.pages,
        manual    = lastOutcome.manual,
        -- "Neutral" when the rows went to a goblin house's own market.
        house     = lastOutcome.house,
        -- "foreign": another addon's request brought the answer. "kept": the scan stayed on this
        -- computer because sharing is not agreed.
        origin    = lastOutcome.origin,
        -- Milliseconds of the longest single turn and of storing; nil when the client has no
        -- profiler.
        worstTurnMs = lastOutcome.worstTurnMs,
        packMs    = lastOutcome.packMs,
        -- Only the whole-market scan sets these: listings read; "whole" or "none" priced; items a
        -- whole read left unpriced; rows in the export (nil when kept on this computer).
        read      = lastOutcome.read,
        priced    = lastOutcome.priced,
        withheld  = lastOutcome.withheld,
        sharedRows = lastOutcome.sharedRows,
    }
end

-- Off only on a stored `false`; an unreadable setting counts as on.
local function scanChatSwitchedOff()
    local ok, chat = pcall(BBB.ProfileTable, BBB, "chat")
    return ok and type(chat) == "table" and chat.scan == false
end

function shared.rulesetRefusalText(read)
    if read then
        return BBB.FormatLabel("SCANMSG_RULESET",
            "Not saved: could not tell if the realm is hardcore (%s read).", read)
    end
    return BBB.LocaleLabel("SCANMSG_RULESET_BARE",
        "Not saved: could not tell if the realm is hardcore.")
end

-- Tells the player how the scan ended. An automatic scan speaks only when it stored rows and the
-- player's switch allows it; refusals are said only after a manual one. The formatters are checked
-- first, because an error here would cost the scan and not just the sentence.
local function reportStoreOutcome(complete, stored, reason, count, manual, seen, listingsTotal,
                                  origin, facts)
    if stored then
        if not (manual or (count and count > 0)) then return end
        if not manual and scanChatSwitchedOff() then return end
        local captured = BBB.ScanCaptureText and BBB:ScanCaptureText({
            complete = complete and true or false,
            stored = true,
            rows = count,
            seen = seen,
            total = listingsTotal,
            origin = origin,
            read = facts and facts.read,
            priced = facts and facts.priced,
            withheld = facts and facts.withheld,
            -- Whether an export carries it, and whether this realm had no prices before.
            uploads = facts and facts.uploads,
            first = facts and facts.first,
        })
        -- Nil when the count is unusable; then say nothing.
        if captured then BBB:Print(captured) end
        return
    end
    if not manual then return end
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

-- `ScanPrices.lua` loads after this file, so these look its functions up when called.
local function adoptScanPrices(holder, stored, key, envelope)
    return shared.adoptScanPrices(holder, stored, key, envelope)
end
local function notifyScanSnapshotChanged(key)
    return shared.notifyScanSnapshotChanged(key)
end
local function closeScanPricesFor(key)
    return shared.closeScanPricesFor(key)
end

-- What was stored this session and is not on disk yet. One map per store, because a session can
-- write both under the same key.
local sessionWrites = {
    exports = setmetatable({}, { __mode = "v" }),
    [LOCAL_SCAN_STORE] = setmetatable({}, { __mode = "v" }),
}

-- WoW Forever's client can report Hardcore late. What this session filed under the normal realm is
-- then Hardcore listings and is removed from both stores, so it is neither uploaded nor used in
-- tooltips.
local function retractSessionExports(self)
    local g = self.db and self.db.global
    local exports = type(g) == "table" and g.exports or nil
    if type(exports) ~= "table" then exports = nil end
    local held = type(g) == "table" and g[LOCAL_SCAN_STORE] or nil
    if type(held) ~= "table" then held = nil end
    if not exports and not held then return end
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

-- Where `rekeyLocal` moved an envelope, for a level pass still running over it.
local movedTo = setmetatable({}, { __mode = "k" })

-- The key the local store holds `envelope` under now, or nil.
function shared.localKeyOf(envelope, key)
    if rawequal(currentEnvelope(key, LOCAL_SCAN_STORE), envelope) then return key end
    local at = movedTo[envelope]
    return rawequal(currentEnvelope(at, LOCAL_SCAN_STORE), envelope) and at or nil
end

-- Move a scan filed under a realm id to the realm's own key once its name is known. Two readings
-- are never merged: the later one stays, and on a tie the one already at `to`.
function shared.rekeyLocal(from, to, realm, region)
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
            or shared.madeAt(moving) > shared.madeAt(held)) then
            moving.realm, moving.region = realm, region
            store[to] = moving
            writes[to] = rawequal(writes[from], moving) and moving or nil
            movedTo[moving] = to
        end
        store[from], writes[from] = nil, nil
        count = count + 1
    end
    -- What its goods stood at (ScanPrices.lua) is read under the scan's own key.
    local levels = g.scanLevels
    if type(levels) == "table" and levels.key == from then levels.key = to end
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

-- Must match `Bridge.lua`: a positive whole number under 2^53.
local function wireGeneration(n)
    return type(n) == "number" and n >= 1 and n < 2 ^ 53 and n == floor(n)
end

-- When the addon itself drops the scan the last visit stored, the visit forgets its key. Otherwise
-- `LastScanSavedAt` would take the scan for one the desktop app took away.
local function forgetDroppedVisitKey(global, key, scannedAt)
    local scanner = type(global) == "table" and global.scanner or nil
    local visit = type(scanner) == "table" and scanner.lastVisit or nil
    if type(visit) ~= "table" or visit.key ~= key then return end
    local started = tonumber(visit.visitStartedAt)
    if started and scannedAt < started then return end
    visit.key = nil
end

-- Drops exports of another collection generation, which nothing reads, then whole exports until the
-- rest fits the budget, never the one just written. First go those in the format this desktop app
-- reads least well, then those already on disk, then the oldest. Read stamps through
-- `NormalizeStamp`: a NaN in a `table.sort` comparison can raise.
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

    -- An unreadable setting means the shipped budget, never 0, which would drop every realm.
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

-- A copy, so that no caller can change the only trace of a dropped scan.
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

-- The realm to file a scan under, and which reading named it. Any kind but "upload" is good for the
-- local store alone.
local function scanRealm(region)
    local upload = BBB:GetUploadRealmName()
    if upload then return upload, "upload" end
    if type(BBB.OwnScanRealm) ~= "function" then return nil end
    local realm, kind = BBB:OwnScanRealm(region)
    if kind == "upload" then return nil end
    return realm, kind
end

--- The key of the player's own scan, `<REGION>/<scan key>-<Faction>`, with the scan key and its
--- kind; nil without a region, a realm or an Alliance or Horde faction.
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

local function lastScanKey()
    local region = BBB:GetUploadRegionKey()
    if not region then return nil end
    if BBB:GetUploadRealmName() then return region .. "/" .. BBB:GetRealmKey() end
    if type(BBB.OwnScanRealm) == "function" then return BBB:OwnScanKey(region) end
    return nil
end

-- The newer of the two stores' readings, and whether it is the local one. `rebuildScanPrices`
-- chooses the same way, so the status names the scan that prices the tooltips.
local function lastScanEnvelope(self, key)
    local g = self.db and self.db.global
    if type(g) ~= "table" then return nil end
    if type(key) ~= "string" then key = lastScanKey() end
    if not key then return nil end
    local exports, held = g.exports, g[LOCAL_SCAN_STORE]
    local e = type(exports) == "table" and exports[key] or nil
    local h = type(held) == "table" and held[key] or nil
    if type(h) == "table" and (type(e) ~= "table"
        or shared.madeAt(h) > shared.madeAt(e)) then
        return h, true
    end
    if e ~= nil then return e, false end
    return h, h ~= nil
end

-- "foreign" when another addon's request brought the newest scan, "kept" or nil for the player's
-- own.
function shared.lastScanOrigin()
    local envelope = lastScanEnvelope(BBB)
    return type(envelope) == "table" and envelope.origin or nil
end

-- Server time of the last stored scan, nil when there is none, false when the entry is unreadable.
function BBB:GetLastScanAt(key)
    local e = lastScanEnvelope(self, key)
    if e == nil then return nil end
    if type(e) ~= "table" then return false end
    return e.scannedAt
end

-- Addons before 0.88 did not write `priced`. A later record without it stored no whole read.
local function recordBeforePriced(visit)
    local version = visit.addonVersion
    if version == nil then return true end
    local major, minor = tostring(version):match("^(%d+)%.(%d+)")
    major, minor = tonumber(major), tonumber(minor)
    return major == 0 and minor ~= nil and minor < 88
end

local function visitStoredWhole(visit)
    if type(visit) ~= "table" or visit.lane ~= "replicate" then return false end
    local key = lastScanKey()
    if key == nil or visit.key ~= key then return false end
    if visit.priced == "whole" then return true end
    local banked = tonumber(visit.rowsBanked)
    return visit.priced == nil and recordBeforePriced(visit)
        and visit.stopReason == "replicate-complete" and banked ~= nil and banked > 0
end

-- When the last saved scan was read, for display. Once the desktop app has taken the stored scan
-- away, the last visit's start stands in and the second answer is true. Never use it for how long
-- prices count as fresh: that is `GetLastScanAt` alone.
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

function BBB:GetLastScanRows()
    local e, standalone = lastScanEnvelope(self)
    if type(e) ~= "table" then return nil end
    if standalone then
        local count = e.rowCount
        if type(count) == "number" and count >= 0 and count < 2 ^ 53
            and count == math.floor(count) then
            return count
        end
        return nil
    end
    return exportRowCount(e)
end

-- How many listings the last stored scan read, which can be more than the rows it kept. A WoW
-- Forever whole-market export is stored only after every listing was read, so its `listingsTotal`
-- is the number read.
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

-- What the game says of the realm that a WoW Forever scan is from: the realm id in the player's GUID
-- and the ruleset, each nil where it did not say. The website refuses a Korean scan by the id of a
-- Taiwanese realm. Its column takes no larger id, and it can have the addon read none.
local function realmFacts()
    local id = BBB.ClientCall(BBB.RegionRealmId, BBB)
    if type(id) ~= "number" or id > 2147483647
        or BBB.ClientCall(BBB.HelperRealmRowsOff, BBB) == true then
        id = nil
    end
    return id, BBB.ClientCall(BBB.ForeverRuleset, BBB)
end

-- Whether a scan ending now could be filed under this character. `ReplicateScan.lua` asks before a
-- whole-market request, because the server answers the account only once every 15 minutes and an
-- answer that cannot be stored wastes it.
function shared.identityBankable()
    local okRealm, realm, kind = pcall(scanRealm)
    if not okRealm or not realm then return false end
    local okFaction, faction = pcall(BBB.GetFactionKey, BBB)
    if not (okFaction and (faction == "Alliance" or faction == "Horde")) then return false end
    if kind == "upload" then return true end
    local okLocal, kept = pcall(localStoreOnly)
    if okLocal and kept == true then return true end
    -- A scan kept on this computer because sharing is not agreed may use such a key too.
    local okKept, keptHere = pcall(BBB.SweepKeptHere, BBB)
    return okKept and keptHere == true
end

-- Writes one market's scan, replacing the earlier one unless that would lose a larger recent scan
-- to an unfinished one. Returns false and the refusal, or true, nil, the key, the envelope and, for
-- a local write, the reading it replaced. `stats.walked` means that every listing was looked at; it
-- is not stored. `stats.localOnly` keeps the write on this computer: another addon's answer must
-- set it, because nothing here can recognise one. `stats.readAt` is when the house answered.
local function StoreExport(rows, region, stats)
    local self = BBB
    region = region or BBB:GetUploadRegionKey()
    if not region then return false, "identity" end
    -- The client can report WoW Forever's ruleset late, so it is read again at the write.
    if type(BBB.ConfirmRulesetKey) == "function" and not BBB:ConfirmRulesetKey(region) then
        return false, "ruleset"
    end
    local realm, kind = scanRealm(region)
    if not realm then return false, "identity" end
    -- "Neutral" here means the faction could not be read; a goblin house comes only through
    -- `stats.house`.
    local faction = BBB:GetFactionKey()
    if faction ~= "Alliance" and faction ~= "Horde" then return false, "identity" end
    local localOnly = (stats and stats.localOnly == true) or localStoreOnly(region)
    -- Without consent nothing reaches the export, whoever calls.
    if not localOnly and type(BBB.SweepKeptHere) == "function" and BBB:SweepKeptHere(region) then
        return false, "no-consent"
    end
    if kind ~= "upload" and not localOnly then return false, "identity" end
    local exports = self:GlobalTable(localOnly and LOCAL_SCAN_STORE or "exports")
    if not exports then return false, "identity" end
    local key
    if kind == "upload" then
        key = region .. "/" .. BBB:GetRealmKey()
    else
        key = region .. "/" .. realm .. "-" .. faction
    end
    -- A goblin house's own market, on WoW Forever only. Never in the local store, which prices the
    -- player's faction market.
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
    -- The desktop app refuses an envelope without `scannedAt`, and the write would still replace a
    -- good export.
    if not now then return false, "no-clock" end
    -- A whole-market read can take minutes, and what the player did or looked up meanwhile is newer.
    local scannedAt = stats and stats.readAt
    if not scannedAt or scannedAt > now then scannedAt = now end
    local rowTotal = #rows
    local stated = stats and stats.rowCount
    if localOnly and type(stated) == "number" and stated >= 0 and stated < 2 ^ 53
        and stated == math.floor(stated) then
        rowTotal = stated
    end
    local prior = exports[key]
    local packed = exportPackingOpen()
    local priorRows = exportRowCount(prior) or 0
    -- An earlier export that this desktop app cannot read protects nothing.
    if type(prior) == "table" and type(prior.auctionsPacked) == "table" and (not packed
        or (prior.svSchema == BBB.SCAN_SV_SCHEMA_VARIANTS and not variantsOpen()))
    then
        priorRows = 0
    end
    if type(prior) == "table" and prior.svSchema == BBB.SCAN_SV_SCHEMA_LARGE
        and BBB:HelperMaxSvSchema() < BBB.SCAN_SV_SCHEMA_LARGE
    then
        priorRows = 0
    end
    if localOnly then
        local count = type(prior) == "table" and prior.rowCount or nil
        priorRows = (type(count) == "number" and count >= 0 and count < 2 ^ 53
            and count == math.floor(count)) and count or 0
    end
    local complete = stats and stats.complete or false
    -- A complete scan has read every listing even if its caller did not set `walked`.
    local walked = complete or (stats and stats.walked or false)
    local keepBetter = BBB.StoredBound(BBB.SCAN_KEEP_BETTER_SECONDS, 6 * 60 * 60)
    if stats and stats.takenFrameOnly then
        keepBetter = BBB.StoredBound(BBB.SCAN_TAKEN_FRAME_KEEP_BETTER_SECONDS, keepBetter)
    end
    -- A large enough part of a Classic market may replace a fuller scan, because the website counts
    -- each one it receives (`SCAN_PARTIAL_GRANT_MIN_ROWS`). Never on WoW Forever, and only with
    -- consent.
    local grantFloor = BBB.StoredBound(BBB.SCAN_PARTIAL_GRANT_MIN_ROWS, 500)
    local earnsWindow = grantFloor > 0 and rowTotal >= grantFloor
        and BBB:GetGameVersion() ~= "forever"
        and BBB:ScanCollectionAllowed(region)
    -- But a whole-market export stays until its own price window is nearly over.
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
            earnsWindow = shared.madeAt(prior) <= now - (window - margin)
        end
    end
    if not walked and not earnsWindow and priorRows > rowTotal and now
        and shared.madeAt(prior) > now - keepBetter
    then
        return false, "kept-better"
    end
    if localOnly then
        local envelope = {
            region = region,
            -- A realm id is not a name, so the envelope then has no `realm`.
            realm = kind ~= "id" and realm or nil,
            faction = faction,
            gameVersion = BBB:GetGameVersion(),
            addonVersion = BBB.version,
            scannedAt = scannedAt,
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
    -- The flat envelope keeps exactly the fields that every desktop app since `svSchema` 2 reads.
    local envelope = {
        region = region,
        realm = realm,
        faction = faction,
        gameVersion = BBB:GetGameVersion(),
        addonVersion = BBB.version,
        collectionGeneration = BBB:CollectionGeneration(),
        -- `packExportEnvelope` sets it again for packed rows.
        svSchema = BBB.SV_SCHEMA,
        scanType = stats and stats.scanType or "getAll",
        scannedAt = scannedAt,
        -- The desktop app compares this with the time the player agreed to share.
        scanStartedAt = stats and stats.startedAt or nil,
        pagesSeen = stats and stats.pagesSeen or nil,
        listingsTotal = stats and stats.listingsTotal or nil,
        complete = complete,
        stopReason = stats and stats.stopReason or nil,
        seen = stats and stats.seen or nil,
        auctionsFlat = not packed and flattenExportRows(rows) or nil,
        priceSummary = not packed and buildPriceSummary(rows, stats and stats.priceSummary)
            or nil,
    }
    -- The desktop app checks the client build to recognise an edited file. A field that does not
    -- look like a real client's answer is left out.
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
    if packed then
        -- No desktop app that still reads the flat rows knows these three.
        if envelope.gameVersion == "forever" then
            envelope.guidRealmId, envelope.ruleset = realmFacts()
            envelope.regionCertain = BBB:RegionCertain()
        end
        packExportEnvelope(envelope, rows, stats)
    end
    -- A desktop app that cannot read this many rows then skips the scan whole. Without the stamp it
    -- would upload the first 200,000 rows, which breaks an item's listings apart.
    if (envelope.rowCount or #rows) > BBB.SCAN_WHOLE_READ_ROWS then
        envelope.svSchema = BBB.SCAN_SV_SCHEMA_LARGE
    end
    exports[key] = envelope
    sessionWrites.exports[key] = envelope
    -- The export replaces the local reading of the same market.
    local held = self.db.global[LOCAL_SCAN_STORE]
    if type(held) == "table" then held[key] = nil end
    self:PruneExports(key)
    for i = 1, #exportStoredListeners do pcall(exportStoredListeners[i], key, envelope) end
    return true, nil, key, envelope
end

-- ── A WoW Forever scan's low listings ────────────────────────────────────────
--
-- One listing far below an item's other listings is a bargain, not what the item is worth. For such
-- an item the envelope also keeps the price level of its cheapest listings, in `lowLevelsPacked`,
-- and `ScanPrices.lua` uses it. A goblin house's scan is never judged. The same walk tells the
-- Market's Deals which goods stand far enough under their level (MarketDeals.lua's MOST_PERCENT).

-- The website's market value of one item, which this must match exactly. Units are taken cheapest
-- first: 15 percent always, up to 30 percent while each price is at most 1.2 times the last. Then
-- units above 1.5 times the mean are dropped, and the rest averaged. Rows are `[_, quantity,
-- unitPrice]`. Nil when nothing is usable.
local lowestSlice
do
    local SAFE = 2 ^ 53 - 1
    local BASE_PERCENT, MAX_PERCENT, STEP, DROP = 15, 30, 1.2, 1.5
    local sort = table.sort

    -- Weighted by quantity, or the plain mean of the prices when a sum would pass 2^53. A nil `cut`
    -- takes all.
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
        -- Grouping by price keeps sorting fast and gives the website's order exactly.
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

-- Finds the low listings of one scan in bounded turns; `step` answers true when done. An item is
-- judged only when the lowest of its `rows` is its figure in `prices`, which shows that the rows
-- hold all its listings. Neither table may change between steps. `goods()`, where `most` (a
-- percent) was given, answers every judged item's level where its min is at or under that percent
-- of it, else false; then the units standing there, or all the units of one with too few listings
-- to judge.
local newLevelPass
do
    -- The same as `MAX_PERCENT` in `lowestSlice`.
    local SLICE_PERCENT = 30

    newLevelPass = function(rows, prices, percent, minListings, judged, most)
        local count, units, cheap, low = {}, {}, {}, {}
        local verdicts, listings, order = {}, {}, {}
        local levels, goods, standing = {}, {}, {}
        local widest = math.max(percent, most or 0)
        local phase, index, total = 1, 0, #rows
        local pass = {}

        -- Whether `id` needs its level, decided at its first row in the second walk. An
        -- item whose units priced under 100 / widest times its min fill the widest
        -- slice is valued under that, so its min cannot be under either bound.
        local function candidate(id)
            local n, min = count[id], prices[id]
            if n == nil or low[id] ~= min or (n < minListings and not most) or judged(id) ~= true then
                return false
            end
            if n < minListings then
                standing[id] = units[id]
                return false
            end
            if (cheap[id] or 0) >= math.max(1, floor(units[id] * SLICE_PERCENT / 100)) then
                goods[id] = false
                return false
            end
            return true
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
                            if price * widest < min * 100 then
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
                if most and level then
                    local share = floor(level * most / 100)
                    goods[id] = prices[id] <= share and level or false
                    if goods[id] then
                        local there = 0
                        for k = 1, #held do
                            if held[k][3] <= share then there = there + held[k][2] end
                        end
                        standing[id] = there
                    end
                end
                if processed >= budget or (overdue and overdue()) then
                    return index >= #order
                end
            end
            return true
        end

        function pass:levels() return levels end

        -- Every priced item's units, once the pass is done: whole, since a sweep prices no item with
        -- a listing it did not read.
        function pass:units() return units end

        function pass:goods()
            if most then return goods, standing end
            return nil
        end
        return pass
    end
end

-- The items whose level is most times their lowest price are kept first.
local LOW_LEVELS_MAX = 64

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

-- What the reading counted of what Waylaid Crates take (ListedUnits.lua), kept beside one that stays
-- on this computer: an export is read by the desktop app and carries none.
local function keepListedUnits(key, envelope, units)
    if type(BBB.ListedUnitsScanned) ~= "function" then return end
    local ok, text = pcall(BBB.ListedUnitsScanned, BBB, envelope.scannedAt, units)
    if ok and type(text) == "string" and shared.localKeyOf(envelope, key) ~= nil then
        envelope.listedUnits = text
    end
end

-- Finishes the running pass at once; nil when none runs. A newer scan replaces it, and `/reload` or
-- logout calls it before the game saves.
local levelPassFinish = nil

-- After the scans' own logout step (priority 0), which can start a pass, and before
-- `SavedVarsBudget.lua` measures the file (90).
local LEVEL_PASS_LOGOUT_PRIORITY = 50

-- Runs the level pass over a scan just stored, in turns after the store's frame, or at once where
-- the client offers no timer. It writes only if the store still holds this envelope.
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
    local deals = BBB.MarketDeals
    local pass = newLevelPass(rows, prices, percent,
        BBB.StoredBound(BBB.PRICE_LOW_OUTLIER_MIN_LISTINGS, 10), readsAsItem,
        type(deals) == "table" and deals.MOST_PERCENT or nil)
    local finishNow
    local function settle()
        if levelPassFinish == finishNow then levelPassFinish = nil end
        keepListedUnits(key, envelope, pass:units())
        local levels = capLevels(pass:levels(), prices)
        local at = key
        if not (rawequal(currentEnvelope(key), envelope)
            or rawequal(currentEnvelope(key, LOCAL_SCAN_STORE), envelope)) then
            -- The local reading may have moved to its realm's key while the pass ran.
            at = movedTo[envelope]
            if not rawequal(currentEnvelope(at, LOCAL_SCAN_STORE), envelope) then return end
        end
        if next(levels) ~= nil then envelope.lowLevelsPacked = packSummaryPairs(levels) end
        shared.adoptScanLevels(at, envelope, pass:goods())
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
        -- A clock reading that comes back secret ends the turn.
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

-- `/reload` fires `PLAYER_LOGOUT` too.
function BBB:OnScanLevelPassLogout()
    local finish = levelPassFinish
    levelPassFinish = nil
    if finish then finish() end
end

-- ── What the scans call to store (`shared.records`) ──────────────────────────
--
-- It is `ReplicateScan.lua`'s only way to disk: it calls `StoreExport`, then adopts the prices and
-- reports.
local records = {}

records.timeLeftBand = clampTimeLeft

records.maxRows = scanMaxRows

records.variantsOpen = variantsOpen

-- Only WoW Forever's scans become published prices, item by item. An unreadable version counts as
-- another edition.
function records.sweepIsFeed()
    local ok, version = pcall(BBB.GetGameVersion, BBB)
    return ok and version == "forever"
end

-- Nil when the desktop app does not read the packed format. Handing the packer to `store` saves
-- packing the market twice.
function records.newPacker()
    if not exportPackingOpen() then return nil end
    return newExportPacker(variantsOpen())
end

-- For a scan that keeps no rows; hand its chunks to `store` as `summaryPacked`.
records.newSummaryPacker = newSummaryPacker

-- While true, the rows handed to `store` must not change.
function records.levelPassPending()
    return levelPassFinish ~= nil
end

-- ── What a Retail scan may price ─────────────────────────────────────────────
--
-- One price per item id is true only where listings do not differ by item level, bonus or species.
-- So weapons (class 2), armor (4), battle pets (17), profession equipment (19) and Pet Cages
-- (82800) get none, nor does an item whose class cannot be read. `ScanPrices.lua` applies this
-- again when it rebuilds prices at login.
local OWN_SCAN_VARIANT_CLASSES = { [2] = true, [4] = true, [17] = true, [19] = true }
local OWN_SCAN_VARIANT_ITEM_IDS = { [82800] = true }

-- `C_Item`'s function, or the global that older clients have instead.
function records.itemClassReader()
    local ns = rawget(_G, "C_Item")
    if type(ns) == "table" then
        local read, f = pcall(function() return ns.GetItemInfoInstant end)
        if read and type(f) == "function" then return f end
    end
    local bare = rawget(_G, "GetItemInfoInstant")
    return type(bare) == "function" and bare or nil
end

function records.ownScanPriceable(itemId, reader)
    if OWN_SCAN_VARIANT_ITEM_IDS[itemId] or type(reader) ~= "function" then return false end
    local ok, _, _, _, _, _, classID = pcall(reader, itemId)
    if not ok or type(classID) ~= "number" then return false end
    return not OWN_SCAN_VARIANT_CLASSES[classID]
end

-- Stores a scan, adopts its prices and reports it. Returns whether it was stored, the refusal, and
-- the rows in the export (nil for a local write). Not named `commit`, which a test reserves for
-- actions the player confirms. `levelRows` are all the rows the scan held, when it held more than
-- `rows`. A scan that keeps no rows hands `rowCount` and `summaryPacked` instead. `ownedPrices`
-- means that `priceMap` may be kept without copying it.
function records.store(rows, opts)
    opts = opts or {}
    if type(rows) ~= "table" then return false, "identity" end
    local manual = opts.manual and true or false
    local stats = opts.stats or {}
    stats.scanType = opts.scanType == "partial" and "partial" or "getAll"
    stats.startedAt = tonumber(opts.startedAt) or nil
    stats.readAt = opts.readAt
    stats.house = opts.house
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
    -- Must be read before this scan's own prices are adopted.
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
    -- Must come before the prices are adopted, because those listeners read the versions too.
    -- `replaced` supplies versions that nothing prices now.
    if stored and type(opts.versions) == "table" and type(shared.keepVersions) == "function" then
        shared.keepVersions(key, envelope, replaced, opts.versions, opts.priceMap)
    end
    -- After a refusal the prices keep describing the stored scan.
    adoptScanPrices({ priceMap = opts.priceMap, owned = opts.ownedPrices and true or nil },
        stored, key, envelope)
    -- A goblin house's scan prices nothing on this client.
    if stored and opts.house == nil and records.sweepIsFeed() then
        setAsideLowListings(type(opts.levelRows) == "table" and opts.levelRows or rows,
            opts.priceMap, key, envelope)
    end
    if origin == "foreign" and not manual then
        if not stored then return stored, reason end
    else
        reportStoreOutcome(stats.complete and true or false, stored, reason, count, manual, nil, nil,
            origin, facts)
    end
    lastOutcome = {
        complete = stats.complete and true or false,
        resumable = false,
        parked = false,
        stored = stored and true or false,
        reason = reason,
        rows = count,
        banked = count,
        seen = tonumber(stats.seen) or count,
        pages = tonumber(stats.pagesSeen) or 0,
        manual = manual,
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

-- The verdict of a whole-market scan that ended with no rows. `seen` tells a scan that kept nothing
-- from one that read nothing.
function records.settleEmpty(manual, reason, seen)
    lastOutcome = {
        complete = false, resumable = false, parked = false,
        stored = false, reason = reason, rows = 0, banked = 0, seen = tonumber(seen) or 0,
        pages = 0, manual = manual and true or false,
    }
    notifyScanState()
end

function records.noteTiming(worstTurnMs, packMs)
    if not lastOutcome or type(worstTurnMs) ~= "number" or type(packMs) ~= "number" then
        return
    end
    lastOutcome.worstTurnMs, lastOutcome.packMs = worstTurnMs, packMs
end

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
-- The Market's deal rule judges what the house answers for a good by the same level.
if type(BBB.MarketDeals) == "table" then BBB.MarketDeals.slice = lowestSlice end
shared.newLevelPass = newLevelPass
shared.LOW_LEVELS_MAX = LOW_LEVELS_MAX
