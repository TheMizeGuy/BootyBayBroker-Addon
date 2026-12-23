-- SavedVarsBudget.lua — the logout safety net for the account-wide SavedVariables file.
--
-- WoW loads `BootyBayBrokerDB` as ONE Lua 5.1 chunk whose constant table holds at most
-- 262,143 distinct literals (docs/research/savedvars-constant-table-20260905.md). Past
-- it the file does not compile, AceDB opens defaults, and the next flush silently
-- overwrites everything. Collectors.lua's AGGREGATE BUDGET block bills the caps; this
-- is the stop for the account that still reaches the line.
--
-- WHEN: PLAYER_LOGOUT, through Collectors.lua's fan-out at SAVED_VARS_LOGOUT_PRIORITY,
-- after AceDB's logout pass and every collector's flush, so the count describes the
-- bytes WoW is about to serialize.
--
-- WHAT IT COUNTS, the compiler's way: one slot per distinct string and number; nothing
-- for a table or a sequence POSITION, one for every other key; the global's own name;
-- and a BOOLEAN only in a keyed field, at most once per value (PUC 5.1 luaK_exp2RK;
-- measured on addon/tests/fixtures/SavedVariables.budget.lua). It walks
-- `_G.BootyBayBrokerDB`, never `BBB.db.global` (AceDB's logout pass can orphan it),
-- with raw reads only.
--
-- PAST SAFE_LITERALS (85 % of the ceiling; the rest covers what this count cannot see)
-- it drops whole entries off a fixed ladder, cheapest and re-creatable first:
--   1. item-name lists of every locale but the client's own;
--   2. FLAT or nested scan exports, oldest sweep first;
--   3. PACKED scan exports, oldest first;
--   4. the client's own item-name list;
--   5. each character's mailbox reading (`entry.mail`), oldest first, only where the
--      drop SAVES a slot;
--   6. the re-creatable caches, same saves-a-slot rule: `global.pageScan` (the Scan tab's
--      page-by-page readings, oldest market first), `global.peerPrices` (oldest received
--      first), the dashboard's roll-ups and item snapshots, `global.auctioningTerms`
--      (oldest market first), `global.merchantGoods` (what merchants asked, the side read
--      longest ago first), `global.trainerFees` (the fees other characters saw, the line
--      read longest ago first), `global.gearRecords` (what each character wore, the record
--      written longest ago first), then `global.recipesKnown` (each character's copy of its
--      known recipes, the oldest copy first);
--   7. a STANDALONE install's sweep summaries (`global.localScanPrices`), oldest first,
--      same rule, last because nothing of them was ever uploaded.
-- Then it STOPS. Characters, locations, the Black Market, workflow receipts, the post
-- lane's bookkeeping (`global.ahActions`), when each character's long cooldowns end
-- (`global.craftCooldowns`), the replaced settings file's said mark
-- (`global.appDataReplacedSaid`), the update last told of (`global.news`), how long each
-- house's last scan took (`global.scanner.houses`), what the bags said
-- no merchant buys (`global.merchantRefused`), the client build that refused the Disenchant press
-- (`global.disenchantRefused`), whom the player's goods are mailed to (`global.mailTo`), the
-- realm registry, the verify and record tables, profiles, every consented upload table and
-- everything the PLAYER wrote are never dropped. A file still past the line is recorded as a
-- BREACH and said at the next login. The per-character file (its ledger, its loot sightings,
-- its vendor and mail histories, billed at their caps in support/savedvars_budget.lua) is its
-- own chunk: the net never walks it, and `SavedVarsCharacterReading` counts it for the status
-- line.
--
-- EXACT, in at most two walks: the file is tallied once (literal -> occurrences), and
-- an entry saves exactly the literals whose every occurrence lies inside it. The whole
-- plan is made before anything is dropped, so a walk that raises drops nothing and its
-- fault is recorded for the next login (no UI to print to at logout).
--
-- The record (`db.global.savedVarsBudget`, replaced each logout) holds the reading, the
-- line, the ceiling, up to MAX_RECORDED_DROPS named drops with totals by kind, and any
-- breach; the helper never reads it. Past the ceiling itself the record is lost with
-- the file, so the breach REPORTED is the one between the line and the ceiling.
local _, BBB = ...

local SavedVarsBudget = {}
BBB.SavedVarsBudget = SavedVarsBudget

-- The ceiling and the line, file-locals so AppData.lua cannot move them.
-- test_savedvars_safety_net.lua reads both from these declarations.
local CONSTANT_CEILING = 262143
local SAFE_LITERALS = 222821
-- The desktop parser's depth bound (luaval.rs MAX_DEPTH). A deeper table RAISES rather
-- than being skipped: an undercount is the one error the net may not make.
local MAX_WALK_DEPTH = 64
-- How many drops the record names; the total is kept beside them.
local MAX_RECORDED_DROPS = 8
-- How much of a fault's text the record keeps: enough to name it in a bug report.
local MAX_FAULT_BYTES = 240
-- After every collector's flush on the fan-out (they register at 0).
local SAVED_VARS_LOGOUT_PRIORITY = 90

local ACCOUNT_GLOBAL = "BootyBayBrokerDB"
local CHARACTER_GLOBAL = "BootyBayBrokerCharDB"
local RECORD_KEY = "savedVarsBudget"

local HUGE = math.huge
local next, rawget, type = next, rawget, type

-- ── The count ───────────────────────────────────────────────────────────────

-- The tally's slots for `true` and `false`, distinct tables so a positional boolean
-- never finds a slot on the value fast path.
local TRUE_SLOT, FALSE_SLOT = {}, {}

-- The positional run 1..n with no hole, read cell by cell: `#t` may answer a border
-- past a hole, and a cell past a hole is written with its key. Stopping at the first
-- hole can only over-bill, the safe direction.
local function runLength(t)
    local n = 0
    while rawget(t, n + 1) ~= nil do n = n + 1 end
    return n
end

-- Add one occurrence of every literal under `root` to `refs` (literal -> occurrences);
-- answers how many literals were new. Iterative over an explicit stack, cycle-safe via
-- `visited`. Non-finite numbers are skipped (`x - x == 0` is false for them): none is a
-- literal WoW writes back. ONE `next` pass per table, shaped for a 600,000-cell flat
-- export (test_savedvars_safety_net.lua times it): `c` counts the in-order positional
-- prefix, runLength is asked at most once per table, and a value is looked up before
-- its type is asked. `reached` (table -> references from the tables walked) is what
-- tells a table saved at two paths, which WoW writes at both and `visited` walks once.
local function tally(root, refs, reached)
    local fresh = 0
    local visited = { [root] = true }
    local stack, depths, top = { root }, { 1 }, 1
    while top > 0 do
        local t, depth = stack[top], depths[top]
        stack[top], depths[top] = nil, nil
        top = top - 1
        local c, n = 0, nil
        for k, v in next, t do
            local keyed = true
            if k == c + 1 then
                c = c + 1
                keyed = false
            else
                local tk = type(k)
                if tk == "string" then
                    local held = refs[k]
                    if held then refs[k] = held + 1 else refs[k] = 1; fresh = fresh + 1 end
                elseif tk == "number" then
                    if n == nil then n = runLength(t) end
                    if k >= 1 and k <= n and k % 1 == 0 then
                        keyed = false
                    elseif k - k == 0 then
                        local held = refs[k]
                        if held then refs[k] = held + 1 else refs[k] = 1; fresh = fresh + 1 end
                    end
                elseif tk == "boolean" then
                    local slot = k and TRUE_SLOT or FALSE_SLOT
                    local held = refs[slot]
                    if held then refs[slot] = held + 1 else refs[slot] = 1; fresh = fresh + 1 end
                end
            end
            local held = refs[v]
            if held then
                refs[v] = held + 1
            else
                local tv = type(v)
                if tv == "number" then
                    if v - v == 0 then refs[v] = 1; fresh = fresh + 1 end
                elseif tv == "string" then
                    refs[v] = 1; fresh = fresh + 1
                elseif tv == "table" then
                    reached[v] = (reached[v] or 0) + 1
                    if not visited[v] then
                        if depth >= MAX_WALK_DEPTH then
                            error(("a table nested deeper than %d levels"):format(MAX_WALK_DEPTH), 0)
                        end
                        visited[v] = true
                        top = top + 1
                        stack[top], depths[top] = v, depth + 1
                    end
                elseif tv == "boolean" and keyed then
                    local slot = v and TRUE_SLOT or FALSE_SLOT
                    held = refs[slot]
                    if held then refs[slot] = held + 1 else refs[slot] = 1; fresh = fresh + 1 end
                end
            end
        end
    end
    return fresh
end

-- The whole file's tally and distinct count, the global's own name included (free only
-- if the file already carries that string), and how often each table is referenced.
local function tallyFile(root, globalName)
    local refs, reached = {}, {}
    local distinct = tally(root, refs, reached)
    if type(globalName) == "string" then
        local held = refs[globalName]
        if held then refs[globalName] = held + 1 else refs[globalName] = 1; distinct = distinct + 1 end
    end
    return refs, distinct, reached
end

--- How many constant-table slots `root` costs as the SavedVariables global `globalName`
--- — the compiler's own count, by construction.
function SavedVarsBudget.Estimate(root, globalName)
    if type(root) ~= "table" then return 0 end
    local _, distinct = tallyFile(root, globalName)
    return distinct
end

-- ── The ladder ──────────────────────────────────────────────────────────────

-- How many entries a map holds.
local function size(t)
    local n = 0
    if type(t) == "table" then for _ in next, t do n = n + 1 end end
    return n
end

-- An export envelope's row count, for the record. Scanner.lua's accessor is private and
-- this file ships on flavors that do not load it.
local function exportRows(envelope, packed)
    if packed then
        local count = rawget(envelope, "rowCount")
        return (type(count) == "number" and count == count and count >= 0) and count or nil
    end
    local flat = rawget(envelope, "auctionsFlat")
    if type(flat) == "table" then return math.floor(#flat / 5) end
    local nested = rawget(envelope, "auctions")
    if type(nested) == "table" then return #nested end
    return nil
end

-- The stamp an export is ordered by: Collectors.lua's normalizeStamp rule (unreadable or
-- non-finite is 0, the oldest).
local function sweepStamp(envelope)
    if type(BBB.NormalizeStamp) == "function" then
        return BBB.NormalizeStamp(envelope, "scannedAt")
    end
    local at = tonumber(envelope.scannedAt)
    if not at or at ~= at or at >= HUGE or at <= -HUGE then return 0 end
    return at
end

local function byStampThenKey(a, b)
    if a.stamp ~= b.stamp then return a.stamp < b.stamp end
    return tostring(a.key) < tostring(b.key)
end

local function bySizeThenKey(a, b)
    if a.names ~= b.names then return a.names > b.names end
    return tostring(a.key) < tostring(b.key)
end

-- Mailbox readings tie-break on their character: every reading sits under the same key.
local function byStampThenOwner(a, b)
    if a.stamp ~= b.stamp then return a.stamp < b.stamp end
    return tostring(a.owner) < tostring(b.owner)
end

-- A mailbox reading's stamp, on the shared rule (an unreadable one is the oldest).
local function readingStamp(reading)
    if type(BBB.NormalizeStamp) == "function" then
        return BBB.NormalizeStamp(reading, "at")
    end
    local at = tonumber(reading.at)
    if not at or at ~= at or at >= HUGE or at <= -HUGE then return 0 end
    return at
end

-- The newest reading in a packed string whose entries each end in their time.
local function newestIn(value)
    local newest = 0
    for at in (value .. ","):gmatch(":(%d+),") do
        local n = tonumber(at)
        if n ~= nil and n > newest then newest = n end
    end
    return newest
end

-- Every entry the ladder may drop, in order. When the client cannot name its locale,
-- every name list waits for rung 4. Rung 1 drops the LARGEST list first (no record of
-- the last-used locale); rungs 2 and 3 the OLDEST sweep.
local function ladder(root, locale)
    local rungs = {}
    local global = rawget(root, "global")
    if type(global) ~= "table" then return rungs end

    local foreign, own = {}, {}
    local names = rawget(global, "itemNames")
    if type(names) == "table" then
        for key, bucket in next, names do
            if type(bucket) == "table" then
                local entry = { parent = names, key = key, kind = "itemNames",
                    names = size(rawget(bucket, "names")) }
                if locale ~= nil and key ~= locale then
                    foreign[#foreign + 1] = entry
                else
                    own[#own + 1] = entry
                end
            end
        end
    end
    table.sort(foreign, bySizeThenKey)
    table.sort(own, bySizeThenKey)

    local flat, packed = {}, {}
    local exports = rawget(global, "exports")
    if type(exports) == "table" then
        for key, envelope in next, exports do
            if type(envelope) == "table" then
                local isPacked = type(rawget(envelope, "auctionsPacked")) == "table"
                local isFlat = not isPacked and (type(rawget(envelope, "auctionsFlat")) == "table"
                    or type(rawget(envelope, "auctions")) == "table")
                if isPacked or isFlat then
                    local entry = { parent = exports, key = key, kind = "export",
                        shape = isPacked and "packed" or "flat",
                        stamp = sweepStamp(envelope),
                        rows = exportRows(envelope, isPacked) }
                    if isPacked then packed[#packed + 1] = entry else flat[#flat + 1] = entry end
                end
            end
        end
    end
    table.sort(flat, byStampThenKey)
    table.sort(packed, byStampThenKey)

    -- Rung 5: the mailbox readings, each a sub-table of its character's record.
    local mail = {}
    local characters = rawget(global, "characters")
    if type(characters) == "table" then
        for key, record in next, characters do
            if type(record) == "table" then
                local reading = rawget(record, "mail")
                if type(reading) == "table" then
                    mail[#mail + 1] = { parent = record, key = "mail", kind = "mail",
                        owner = key, stamp = readingStamp(reading) }
                end
            end
        end
    end
    table.sort(mail, byStampThenOwner)

    -- Rung 6: the walk's readings oldest market first, then peer prices oldest received
    -- first; the dashboard's two maps by character key (a packed string has no readable
    -- stamp); remembered post terms by `at`.
    local caches = {}
    local walked = {}
    local pages = rawget(global, "pageScan")
    if type(pages) == "table" then
        for key, envelope in next, pages do
            if type(envelope) == "table" then
                walked[#walked + 1] = { parent = pages, key = key, kind = "cache",
                    store = "pageScan", stamp = readingStamp(envelope) }
            end
        end
    end
    table.sort(walked, byStampThenKey)
    for _, entry in ipairs(walked) do caches[#caches + 1] = entry end
    local peers = {}
    local received = rawget(global, "peerPrices")
    if type(received) == "table" then
        for key, envelope in next, received do
            if type(envelope) == "table" then
                local stamp = 0
                if type(BBB.NormalizeStamp) == "function" then
                    stamp = BBB.NormalizeStamp(envelope, "receivedAt")
                end
                peers[#peers + 1] = { parent = received, key = key, kind = "cache",
                    store = "peerPrices", stamp = stamp }
            end
        end
    end
    table.sort(peers, byStampThenKey)
    for _, entry in ipairs(peers) do caches[#caches + 1] = entry end
    local dashboard = rawget(global, "dashboard")
    if type(dashboard) == "table" then
        for _, store in ipairs({ "rollup", "items" }) do
            local map = rawget(dashboard, store)
            if type(map) == "table" then
                local keys = {}
                for key in next, map do keys[#keys + 1] = key end
                table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
                for _, key in ipairs(keys) do
                    caches[#caches + 1] = { parent = map, key = key, kind = "cache",
                        store = store == "rollup" and "dashboardRollup" or "dashboardItems" }
                end
            end
        end
    end
    local terms = {}
    local remembered = rawget(global, "auctioningTerms")
    if type(remembered) == "table" then
        for key, market in next, remembered do
            if type(market) == "table" then
                terms[#terms + 1] = { parent = remembered, key = key, kind = "cache",
                    store = "auctioningTerms", stamp = readingStamp(market) }
            end
        end
    end
    table.sort(terms, byStampThenKey)
    for _, entry in ipairs(terms) do caches[#caches + 1] = entry end
    -- Then what merchants asked the player's characters, the side read longest ago first.
    local goods = {}
    local asked = rawget(global, "merchantGoods")
    if type(asked) == "table" then
        for key, value in next, asked do
            if type(value) == "string" then
                goods[#goods + 1] = { parent = asked, key = key, kind = "cache",
                    store = "merchantGoods", stamp = newestIn(value) }
            end
        end
    end
    table.sort(goods, byStampThenKey)
    for _, entry in ipairs(goods) do caches[#caches + 1] = entry end
    -- Then a trainer's fees other characters saw, the line read longest ago first.
    local fees = {}
    local sides = rawget(global, "trainerFees")
    if type(sides) == "table" then
        for _, lines in next, sides do
            if type(lines) == "table" then
                for key, value in next, lines do
                    if type(value) == "string" then
                        fees[#fees + 1] = { parent = lines, key = key, kind = "cache",
                            store = "trainerFees", stamp = newestIn(value) }
                    end
                end
            end
        end
    end
    table.sort(fees, byStampThenKey)
    for _, entry in ipairs(fees) do caches[#caches + 1] = entry end
    -- Last of the caches: what each character wore, then its copy of its known recipes, the
    -- one written longest ago first, since another character's comes back only at its own
    -- next login.
    for _, store in ipairs({ "gearRecords", "recipesKnown" }) do
        local copies = {}
        local held = rawget(global, store)
        if type(held) == "table" then
            for key, copy in next, held do
                if type(copy) == "table" then
                    copies[#copies + 1] = { parent = held, key = key, kind = "cache",
                        store = store, stamp = readingStamp(copy) }
                end
            end
        end
        table.sort(copies, byStampThenKey)
        for _, entry in ipairs(copies) do caches[#caches + 1] = entry end
    end

    -- Rung 7: a standalone install's sweep summaries by `scannedAt`, oldest first
    -- (shape "summary": only the banked count).
    local summaries = {}
    local held = rawget(global, "localScanPrices")
    if type(held) == "table" then
        for key, envelope in next, held do
            if type(envelope) == "table" then
                summaries[#summaries + 1] = { parent = held, key = key, kind = "export",
                    shape = "summary", stamp = sweepStamp(envelope),
                    rows = exportRows(envelope, true) }
            end
        end
    end
    table.sort(summaries, byStampThenKey)

    for _, rung in ipairs({ foreign, flat, packed, own, mail, caches, summaries }) do
        for _, entry in ipairs(rung) do rungs[#rungs + 1] = entry end
    end
    return rungs
end

-- An entry's own tally, its key included (the key goes with it). With `fileReached`,
-- nil where a table under the entry is also referenced from outside it: dropping the entry
-- frees none of that table's literals, so it is measured as saving nothing.
local function entryTally(entry, fileReached)
    local own = {}
    local value = rawget(entry.parent, entry.key)
    if type(value) == "table" then
        local reached = { [value] = 1 }
        tally(value, own, reached)
        if fileReached then
            for t, n in next, reached do
                if (fileReached[t] or 0) > n then return nil end
            end
        end
    elseif type(value) == "string" or (type(value) == "number" and value - value == 0) then
        -- An entry that IS one literal (a packed menu cache) costs that literal.
        own[value] = (own[value] or 0) + 1
    end
    local key = entry.key
    if type(key) == "string" or (type(key) == "number" and key == key) then
        own[key] = (own[key] or 0) + 1
    end
    return own
end

-- Slots saved by dropping an entry with tally `own`: literals whose every occurrence
-- lies inside it. Measures only.
local function slotsSaved(own, refs)
    local saved = 0
    for literal, occurrences in next, own do
        local held = refs[literal]
        if held and held <= occurrences then saved = saved + 1 end
    end
    return saved
end

-- Remove an entry's occurrences from `refs`, so the next rung measures the file as it
-- will be.
local function commitTally(own, refs)
    for literal, occurrences in next, own do
        local held = refs[literal]
        if held then
            if held <= occurrences then
                refs[literal] = nil
            else
                refs[literal] = held - occurrences
            end
        end
    end
end

-- How many slots dropping `entry` saves, committed. An entry sharing a table with the rest
-- of the file is measured as saving nothing and leaves the tally as it was, the count
-- erring high.
local function commitDrop(entry, refs, reached)
    local own = entryTally(entry, reached)
    if not own then return 0 end
    local saved = slotsSaved(own, refs)
    commitTally(own, refs)
    return saved
end

-- ── The plan, then the drops, then the record ───────────────────────────────

local function serverNow(self)
    if type(self.ServerNow) ~= "function" then return nil end
    local ok, now = pcall(self.ServerNow, self)
    if ok and type(now) == "number" and now == now and now > 0 and now < HUGE then return now end
    return nil
end

-- The client's locale, or nil when it will not say.
local function clientLocale()
    if type(BBB.ClientCall) ~= "function" then return nil end
    local locale = BBB.ClientCall(_G.GetLocale)
    return type(locale) == "string" and locale ~= "" and locale or nil
end

-- The reading and, past `safe`, every drop needed to get back under it. Removes nothing.
local function plan(root, safe)
    local refs, distinct, reached = tallyFile(root, ACCOUNT_GLOBAL)
    local result = { before = distinct, literals = distinct, drops = {} }
    if distinct <= safe then return result end
    for _, entry in ipairs(ladder(root, clientLocale())) do
        if entry.kind == "mail" or entry.kind == "cache" or entry.shape == "summary" then
            -- Taken only where it saves a slot, measured BEFORE committing, so a kept
            -- entry leaves the tally exact.
            local own = entryTally(entry, reached)
            local saved = own and slotsSaved(own, refs) or 0
            if saved > 0 then
                commitTally(own, refs)
                result.drops[#result.drops + 1] = entry
                distinct = distinct - saved
            end
        else
            result.drops[#result.drops + 1] = entry
            distinct = distinct - commitDrop(entry, refs, reached)
        end
        if distinct <= safe then break end
    end
    result.literals = distinct
    return result
end

-- `text` cut to `limit` bytes, backed off any UTF-8 continuation byte: the record is
-- written into the account file, and the helper's parser refuses a split codepoint.
local function clipUtf8(text, limit)
    if #text <= limit then return text end
    local cut = limit
    while cut > 0 do
        local b = text:byte(cut + 1)
        if not b or b < 0x80 or b > 0xBF then break end
        cut = cut - 1
    end
    return text:sub(1, cut)
end

-- The account `global` the record is written into, or nil when AceDB's logout pass
-- unlinked an all-empty section (then no record: re-creating it would undo that sweep).
local function savedGlobal(root)
    local global = rawget(root, "global")
    return type(global) == "table" and global or nil
end

-- A dropped scan the last visit stored (under its key, scanned at or after it began): the
-- record stops naming that market, as ScanStore.lua's own drops do, so /bbb status and the
-- Dashboard never date it as a scan the desktop app took away (ScanStore.lua LastScanSavedAt).
-- A removal, so the reading stays exact or high.
local function forgetDroppedVisitKey(global, entry)
    local scanner = global and rawget(global, "scanner")
    local visit = type(scanner) == "table" and rawget(scanner, "lastVisit") or nil
    if type(visit) ~= "table" or rawget(visit, "key") ~= entry.key then return end
    local started = tonumber(rawget(visit, "visitStartedAt"))
    if started and entry.stamp < started then return end
    visit.key = nil
end

--- Count the file, drop off the ladder while past `safe` (default SAFE_LITERALS; a
--- parameter for fixtures), write the record. Answers the record, or nil with no file.
function SavedVarsBudget.Enforce(self, safe)
    local root = rawget(_G, ACCOUNT_GLOBAL)
    if type(root) ~= "table" then return nil end
    safe = type(safe) == "number" and safe or SAFE_LITERALS
    local ok, result = pcall(plan, root, safe)
    local record = {
        at = serverNow(self),
        safe = safe,
        ceiling = CONSTANT_CEILING,
    }
    if not ok then
        -- Nothing was dropped (the plan is complete before any drop). The fault text is
        -- capped, and an error whose __tostring raises is recorded as unreadable.
        local spelled, text = pcall(tostring, result)
        if not spelled or type(text) ~= "string" or text == "" then text = "unreadable fault" end
        record.fault = clipUtf8(text, MAX_FAULT_BYTES)
    else
        record.literals = result.literals
        if #result.drops > 0 then
            record.before = result.before
            record.evictedTotal = #result.drops
            -- Totals by kind over EVERY drop, beside the eight the record names.
            record.evictedScans, record.evictedNameLists = 0, 0
            record.evicted = {}
            for index, entry in ipairs(result.drops) do
                entry.parent[entry.key] = nil
                if entry.kind == "export" then
                    forgetDroppedVisitKey(savedGlobal(root), entry)
                    record.evictedScans = record.evictedScans + 1
                elseif entry.kind == "mail" then
                    record.evictedMail = (record.evictedMail or 0) + 1
                elseif entry.kind == "cache" then
                    record.evictedCaches = (record.evictedCaches or 0) + 1
                else
                    record.evictedNameLists = record.evictedNameLists + 1
                end
                if index <= MAX_RECORDED_DROPS then
                    record.evicted[index] = {
                        kind = entry.kind,
                        -- A mailbox reading or menu cache is named by stamp and store,
                        -- not key: its key is a character or market the record need
                        -- not keep.
                        key = (entry.kind ~= "mail" and entry.kind ~= "cache") and entry.key
                            or nil,
                        store = entry.store,
                        shape = entry.shape,
                        rows = entry.rows,
                        scannedAt = entry.kind == "export" and entry.stamp or nil,
                        names = entry.kind == "itemNames" and entry.names or nil,
                        at = (entry.kind == "mail" or entry.kind == "cache") and entry.stamp
                            or nil,
                    }
                end
            end
        end
        if result.literals > safe then record.breach = true end
    end
    local global = savedGlobal(root)
    if global then global[RECORD_KEY] = record end
    return record
end

-- ── Wiring ──────────────────────────────────────────────────────────────────

--- The PLAYER_LOGOUT listener.
function BBB:OnSavedVarsBudgetLogout()
    SavedVarsBudget.Enforce(self)
end

-- Under a closed market lane, a dropped export's market and size are market residue
-- (ApplyCollectionPolicy clears the exports for the same reason): the record keeps its
-- reading and the drop's KIND only. A dropped summary of the player's own scan is not: a
-- revocation keeps that store.
local function scrubMarketResidue(self)
    if type(self.appInfo) ~= "table" or self.appInfo.marketCollectionEnabled ~= false then
        return
    end
    local global = self.db and self.db.global
    local record = type(global) == "table" and rawget(global, RECORD_KEY) or nil
    local evicted = type(record) == "table" and record.evicted or nil
    if type(evicted) ~= "table" then return end
    for _, entry in ipairs(evicted) do
        if type(entry) == "table" and entry.kind == "export" and entry.shape ~= "summary" then
            entry.key, entry.rows, entry.scannedAt = nil, nil, nil
        end
    end
end

--- Join the logout fan-out, after every flush. Idempotent, run from OnInitialize and
--- OnEnable (a :Disable() drops registrations and OnInitialize never reruns).
function BBB:InitSavedVarsBudget()
    scrubMarketResidue(self)
    if type(self.AddEventListener) ~= "function" then return end
    self:AddEventListener("PLAYER_LOGOUT", "OnSavedVarsBudgetLogout", SAVED_VARS_LOGOUT_PRIORITY)
end

--- The last logout's record as a fresh copy, or nil: a holder of the live table could
--- rewrite the only trace a drop leaves.
function BBB:SavedVarsBudgetRecord()
    local global = self.db and self.db.global
    if type(global) ~= "table" then return nil end
    local record = rawget(global, RECORD_KEY)
    if type(record) ~= "table" then return nil end
    local copy = {}
    for key, value in next, record do
        if type(value) ~= "table" then copy[key] = value end
    end
    if type(record.evicted) == "table" then
        copy.evicted = {}
        for index, entry in ipairs(record.evicted) do
            if index > MAX_RECORDED_DROPS then break end
            if type(entry) == "table" then
                local drop = {}
                for key, value in next, entry do
                    if type(value) ~= "table" then drop[key] = value end
                end
                copy.evicted[#copy.evicted + 1] = drop
            end
        end
    end
    return copy
end

--- THIS character's own file (`BootyBayBrokerCharDB`, its own chunk and ceiling),
--- counted when the status line asks: the logout record is account-wide and would show
--- whichever character logged out last. Answers the count and the line, or nil.
function BBB:SavedVarsCharacterReading()
    local root = rawget(_G, CHARACTER_GLOBAL)
    if type(root) ~= "table" then return nil end
    local ok, literals = pcall(SavedVarsBudget.Estimate, root, CHARACTER_GLOBAL)
    if not ok or type(literals) ~= "number" then return nil end
    return literals, SAFE_LITERALS
end

--- Stamp the record as reported to the player, so the login print is made once.
function BBB:MarkSavedVarsBudgetReported()
    local global = self.db and self.db.global
    local record = type(global) == "table" and rawget(global, RECORD_KEY) or nil
    if type(record) ~= "table" then return end
    record.reportedAt = serverNow(self) or true
end
