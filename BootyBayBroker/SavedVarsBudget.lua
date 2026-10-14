-- SavedVarsBudget.lua — the logout safety net for the account-wide SavedVariables file.
--
-- WHAT IT GUARDS. WoW loads `BootyBayBrokerDB` as ONE Lua 5.1 chunk, and PUC 5.1's
-- LOADK indexes that chunk's constant table with an 18-bit operand: 262,143 DISTINCT
-- literals and no more (measured, docs/research/savedvars-constant-table-20260905.md).
-- A file past it does not compile, AceDB opens defaults, and the next flush overwrites
-- every export, character, Black Market record, realm registry row and item-name list
-- at once — with nothing said to the player. Collectors.lua's AGGREGATE BUDGET block
-- bills the caps and shows the file past the ceiling AT its documented caps (issue
-- #429), and the packed scan export takes out the one term a single scan could grow;
-- what remains is a file no real account is expected to reach and nothing that stops
-- the one that does. This is that stop.
--
-- WHEN. At PLAYER_LOGOUT, through Collectors.lua's fan-out at priority
-- SAVED_VARS_LOGOUT_PRIORITY — after AceDB's own logout pass (its frame is created at
-- library load and runs first) and after every collector's logout flush (they register
-- at the default priority 0, and the fan-out dispatches in ascending priority). So the
-- count describes the bytes WoW is about to serialize: nothing earlier would, and
-- nothing later can change what compiles at the next login.
--
-- WHAT IT COUNTS, exactly the compiler's way rather than through the budget's model of
-- the caps: one slot per distinct string and one per distinct number, anywhere in the
-- file; nothing for a table; nothing for a sequence POSITION (an array cell is written
-- positionally), and one for every other key (`["k"]` and `[n]` are literals); plus
-- the global's own name. A BOOLEAN costs a slot too, but only in a keyed field and at
-- most once per value: PUC 5.1 (lcode.c luaK_exp2RK) makes `true` a constant when it
-- is a SETTABLE operand and the table still holds fewer than 256, and loads it with
-- LOADBOOL otherwise — so at most two slots, and none in a file whose first boolean
-- comes after its 256th literal. Billed whenever it appears, because two slots are not
-- worth tracking the compiler's order for; measured on the committed fixture
-- (addon/tests/fixtures/SavedVariables.budget.lua), where `luac -p -l` lists both.
-- The budget's slopes answer "what can the caps cost"; this answers "what does THIS
-- account's file cost", which is the only question an eviction may be taken on. It
-- walks `_G.BootyBayBrokerDB` — the table WoW serializes — never `BBB.db.global`, which
-- AceDB's logout pass can leave pointing at an orphan (test_logout_flush.lua's header).
-- Raw reads only (`next`, `rawget`, `#`), so no metatable decides what is counted.
--
-- WHAT IT DOES PAST THE LINE. SAFE_LITERALS is 85 % of the ceiling — the budget's own
-- gate — and the 15 % above it is for what a count taken here cannot see (a listener at
-- a higher priority, this file's own record). Past it the net drops whole entries off a
-- fixed ladder, cheapest to lose and re-creatable first, until the file is back under:
--   1. item-name lists of every locale but the client's own (they re-fill on hover in
--      that locale's client; their only reader is the severed in-app name search);
--   2. scan exports in the FLAT or nested shape, oldest sweep first — the shape whose
--      slot cost the market decides; a scan re-creates one, and the site keeps what
--      was uploaded;
--   3. PACKED scan exports, oldest first — rarely worth a slot, dropped only when
--      nothing cheaper is left;
--   4. the client's own item-name list;
--   5. each character's MAILBOX reading (Mail.lua's `entry.mail`), oldest reading
--      first — local, never uploaded, and rebuilt the next time that character opens a
--      mailbox. Its rows cost almost nothing in slots (item ids the name index already
--      pays for, small counts, and the mail-gold stamp's own value), so this rung
--      drops a reading only where dropping it SAVES a slot: a reading whose every
--      literal lives elsewhere in the file would be lost for nothing;
--   6. the RE-CREATABLE CACHES, each under the same saves-a-slot rule: first the
--      prices a guildmate's or groupmate's scan delivered (`global.peerPrices`,
--      PeerPrices.lua, oldest received first: a three-hour reading the next ask brings
--      back), then the in-game menus' (the local-first overhaul, owner 2026-09-25): the
--      dashboard's per-character roll-ups and item snapshots (`global.dashboard.rollup`
--      and `.items`, one packed string per character, rebuilt at that character's next
--      login), then the remembered post terms per market (`global.auctioningTerms`,
--      oldest market first), which the next post writes again;
--   7. a STANDALONE install's own sweep summaries (`global.localScanPrices`, Scanner.lua's
--      LOCAL_SCAN_STORE, at most four markets), oldest sweep first, under the same
--      saves-a-slot rule. The same class as the scan exports above — a scan writes one
--      again — and last because it is the only copy there is: nothing of it was ever
--      uploaded. Recorded as a scan, by its market and its banked count, so the login
--      line names the market to scan again.
-- Then it STOPS. Characters (beyond that one re-creatable reading), locations, the Black
-- Market, workflow receipts, the post lane's own bookkeeping (`global.ahActions`: its
-- unresolved attempts and each task revision's running total of listed units, bounded
-- oldest-first by that lane and rebuilt by nothing, so a drop would re-offer a task
-- already listed), the realm registry, the verify and record tables, profiles and every
-- consented upload table are never touched by this addon on its own — and
-- neither is anything the PLAYER wrote: the shopping lists (`global.shopping.lists`),
-- the warehouse rules and the auctioning defaults (in the profile), which refuse a
-- write past their own caps instead (Constants.lua's local-first block). A file still
-- past the line is recorded as a BREACH and said out loud at the next login — the
-- pre-existing overrun made visible on the one account that reaches it, rather than a
-- silent loss.
--
-- EXACT, AND ONE WALK — not a re-count per eviction. The file is walked once into a
-- literal -> occurrences tally; each rung's entry is walked into its own tally; and an
-- entry saves exactly the literals whose every occurrence is inside it (its key
-- included). So the answer is the one a re-count would give, and the whole ladder costs
-- at most two walks of the file however many entries it drops. The constant-budget
-- design named this as the lever if re-counting stalled a logout; at the documented caps
-- a single walk is already the larger part of the cost.
--
-- NOTHING IS DROPPED UNTIL THE WHOLE PLAN IS MADE. The walk and the ladder run first and
-- decide every drop; only then are the entries removed and the record written. So a walk
-- that raises (a record it cannot read) drops nothing, and the fault is written to the
-- record for the next login to report — a print made here would be made to a UI that is
-- tearing down.
--
-- WHAT IT RECORDS: `db.global.savedVarsBudget`, replaced at every logout, a few dozen
-- literals — the reading, the line and the ceiling, what was dropped (at most
-- MAX_RECORDED_DROPS entries by name, and the totals over every drop, overall and by
-- kind), and whether it ended in a breach. Nothing uploads it: the helper reads no
-- section it does not name (desktop/src-tauri/src/savedvars.rs). The per-character
-- file's reading is NOT in it: that file is counted when the status line asks
-- (SavedVarsCharacterReading), for the character asking.
--
-- THE LIMIT, stated so nobody reads more into the net than it does: past the ceiling
-- itself the file does not compile, and this record goes with it, so the breach that is
-- REPORTED is the one between the safe line and the ceiling. The margin exists so that
-- is the breach an account meets first.
local ADDON_NAME, BBB = ...

local SavedVarsBudget = {}
BBB.SavedVarsBudget = SavedVarsBudget

-- The ceiling and the line. File-locals rather than fields on BBB, the rule
-- MAX_WORKFLOW_RECEIPT_ROWS follows: a line on the namespace is a line AppData.lua can
-- move. addon/tests/test_savedvars_safety_net.lua reads both from this declaration and
-- ties the line to the budget model's 85 % gate.
local CONSTANT_CEILING = 262143
local SAFE_LITERALS = 222821
-- Deeper than any table this addon writes, and the desktop parser's own bound
-- (luaval.rs MAX_DEPTH: 64 tables parse, 65 are refused). A table past it RAISES rather
-- than being skipped: what lies below would be literals the count never saw, and an
-- undercount is the one error the net may not make, so the plan faults, nothing is
-- dropped, and the next login names it.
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

-- The tally's slots for `true` and `false`. A boolean is billed only in a keyed field,
-- so it never enters the tally under its own value: the fast path below looks a value
-- up BEFORE asking its type, and a positional `true` must not find a slot there.
local TRUE_SLOT, FALSE_SLOT = {}, {}

-- THE POSITIONAL RUN is 1..n with no hole, read cell by cell rather than off `#t`: the
-- length operator may answer any border, one past a hole included, and a cell past a
-- hole is written with its key — so taking `#t` could call a key free that the file
-- pays for. Stopping at the first hole can only bill a key the serializer writes
-- positionally, the safe direction.
local function runLength(t)
    local n = 0
    while rawget(t, n + 1) ~= nil do n = n + 1 end
    return n
end

-- Add one occurrence of every literal the compiler emits for the tables under `root`
-- to `refs` (literal -> occurrences), and answer how many literals `refs` had not held.
-- Iterative, over an explicit stack, so a deep file costs memory rather than C stack;
-- cycle-safe through `visited`, which also counts a table reached twice once. A
-- non-finite number is skipped (`x - x == 0` is false for NaN and both infinities):
-- NaN cannot be a table key, and neither it nor an infinity is a literal WoW's
-- serializer writes back as one.
--
-- ONE `next` PASS PER TABLE, shaped for the 600,000-cell flat export it may meet
-- (the constant-budget design's reference size; addon/tests/test_savedvars_safety_net.lua
-- times it). A run position costs no key, and a boolean in one is loaded rather than
-- made a constant. Positions arrive first and in order wherever the table keeps them
-- in its array part, so `c` counts that prefix with one comparison a cell (key c + 1
-- exists, so the run reaches it); only a number key off the prefix asks for the run's
-- length, once per table, and a pure sequence or a table of names never does. A value
-- is looked up before its type is asked, so a literal already tallied costs one
-- lookup and one store — the type is asked once per distinct literal, not per cell.
local function tally(root, refs)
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

-- The whole file's tally: its literal -> occurrences map and its distinct count, the
-- global's own name included (a SETGLOBAL names it; it is free only if the file already
-- carries the same string).
local function tallyFile(root, globalName)
    local refs = {}
    local distinct = tally(root, refs)
    if type(globalName) == "string" then
        local held = refs[globalName]
        if held then refs[globalName] = held + 1 else refs[globalName] = 1; distinct = distinct + 1 end
    end
    return refs, distinct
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

-- An export envelope's row count, off whichever row container it carries, for the
-- record and the print. Scanner.lua's own accessor is a file-local of that file, and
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

-- The stamp an export is ordered by: the rule every pruner in this addon shares
-- (Collectors.lua's normalizeStamp: an unreadable or non-finite stamp is 0, the oldest).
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

-- A mailbox reading is ordered by its own stamp and then by the character it belongs to:
-- every reading sits under the same key, so the key cannot break a tie.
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

-- Every entry the ladder may drop, in the order it drops them. `locale` is the
-- client's; when the client cannot say, EVERY list is treated as its own and waits for
-- rung 4, because a name list is not worth guessing wrong about.
--
-- Within rung 1 the LARGEST list goes first (then by key): the file has no record of
-- which locale a player last used, and the largest list saves the most for the one
-- drop. Within rungs 2 and 3 the OLDEST sweep goes first (then by key): the newest
-- reading of a market is the one worth keeping.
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

    -- Rung 6: the re-creatable caches. A peer scan's prices first, oldest received
    -- first; then the menus' own: the dashboard's two per-character maps by character
    -- key (a packed string carries no stamp the net can read), then the remembered post
    -- terms by each market's own `at`, oldest first.
    local caches = {}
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

    -- Rung 7: a standalone install's sweep summaries, by each market's own `scannedAt`,
    -- oldest first. Shape "summary": no row array, only the count its sweep banked.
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

-- An entry's own tally: every literal inside it, its key's occurrence included, since
-- the key goes with it.
local function entryTally(entry)
    local own = {}
    local value = rawget(entry.parent, entry.key)
    if type(value) == "table" then
        tally(value, own)
    elseif type(value) == "string" or (type(value) == "number" and value - value == 0) then
        -- An entry that IS one literal (a menu cache's packed string) costs that
        -- literal, beside its key.
        own[value] = (own[value] or 0) + 1
    end
    local key = entry.key
    if type(key) == "string" or (type(key) == "number" and key == key) then
        own[key] = (own[key] or 0) + 1
    end
    return own
end

-- How many slots dropping an entry with tally `own` saves, given the file's tally
-- `refs`: the literals whose every occurrence lies inside the entry. Measures only.
local function slotsSaved(own, refs)
    local saved = 0
    for literal, occurrences in next, own do
        local held = refs[literal]
        if held and held <= occurrences then saved = saved + 1 end
    end
    return saved
end

-- Commit an entry's occurrences out of `refs`, so the next rung is measured against
-- the file as it will be.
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

-- How many slots dropping `entry` saves, committed.
local function commitDrop(entry, refs)
    local own = entryTally(entry)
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

-- The plan: the reading, then — past `safe` — every drop the ladder makes before the
-- file is back under it. Nothing is removed here.
local function plan(root, safe)
    local refs, distinct = tallyFile(root, ACCOUNT_GLOBAL)
    local result = { before = distinct, literals = distinct, drops = {} }
    if distinct <= safe then return result end
    for _, entry in ipairs(ladder(root, clientLocale())) do
        if entry.kind == "mail" or entry.kind == "cache" or entry.shape == "summary" then
            -- Taken only where it saves a slot (the rung's own rule, header above), and
            -- measured BEFORE it is committed: an entry that is kept must leave the
            -- tally describing the file exactly as it will be written.
            local own = entryTally(entry)
            local saved = slotsSaved(own, refs)
            if saved > 0 then
                commitTally(own, refs)
                result.drops[#result.drops + 1] = entry
                distinct = distinct - saved
            end
        else
            result.drops[#result.drops + 1] = entry
            distinct = distinct - commitDrop(entry, refs)
        end
        if distinct <= safe then break end
    end
    result.literals = distinct
    return result
end

-- The account-wide `global` table the record is written into: the one WoW serializes.
-- Absent only when AceDB's logout pass unlinked an all-empty section — a file with
-- nothing in it to guard — and then no record is written: re-creating the section
-- would undo AceDB's own sweep for a reading nobody needs (test_harness.lua models
-- that sweep, acedb_unlinks_an_all_empty_global_at_logout).
local function savedGlobal(root)
    local global = rawget(root, "global")
    return type(global) == "table" and global or nil
end

--- Count the account-wide file, drop off the ladder while it is past `safe`, and write
--- the record. `safe` defaults to SAFE_LITERALS and is a parameter so a caller can put
--- the line where a fixture can reach it; the logout listener passes nothing. Answers
--- the record written, or nil when there is no file to count.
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
        -- Nothing was dropped: the plan is made in full before any entry goes. The fault
        -- is written into the file this guards, so it is cut to MAX_FAULT_BYTES, and an
        -- error object whose own __tostring raises is recorded as unreadable rather than
        -- raising out of the listener and leaving the next login nothing to report.
        local spelled, text = pcall(tostring, result)
        if not spelled or type(text) ~= "string" or text == "" then text = "unreadable fault" end
        record.fault = text:sub(1, MAX_FAULT_BYTES)
    else
        record.literals = result.literals
        if #result.drops > 0 then
            record.before = result.before
            record.evictedTotal = #result.drops
            -- Counted over EVERY drop, beside the eight the record names: the ladder at
            -- the documented caps drops more than eight, and what went is said by kind.
            record.evictedScans, record.evictedNameLists = 0, 0
            record.evicted = {}
            for index, entry in ipairs(result.drops) do
                entry.parent[entry.key] = nil
                if entry.kind == "export" then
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
                        -- A mailbox reading is named by its stamp alone: its key is the
                        -- same word on every character, and the character it belonged to
                        -- is identity this record has no need to keep. A menu cache is
                        -- named by its store, for the same reason: its key is a
                        -- character or a market.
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

-- A market revocation withdraws consent to KEEP market residue (Core's
-- ApplyCollectionPolicy clears the exports and the scanner's visit record for exactly
-- that reason), and a dropped export's entry names its market and its size. So under a
-- closed market lane the record keeps its reading and what KIND was dropped, and loses
-- which market and how many listings. The record itself stays: it is a statement about
-- the file, and the next logout replaces it.
local function scrubMarketResidue(self)
    if type(self.appInfo) ~= "table" or self.appInfo.marketCollectionEnabled ~= false then
        return
    end
    local global = self.db and self.db.global
    local record = type(global) == "table" and rawget(global, RECORD_KEY) or nil
    local evicted = type(record) == "table" and record.evicted or nil
    if type(evicted) ~= "table" then return end
    for _, entry in ipairs(evicted) do
        if type(entry) == "table" and entry.kind == "export" then
            entry.key, entry.rows, entry.scannedAt = nil, nil, nil
        end
    end
end

--- Join the logout fan-out, after every flush. Idempotent, and run from both
--- OnInitialize and OnEnable: an AceAddon :Disable() drops the addon's event
--- registrations and OnInitialize never runs again, so the enable is what re-asserts
--- it (the fan-out dedupes the listener and re-registers the event).
function BBB:InitSavedVarsBudget()
    scrubMarketResidue(self)
    if type(self.AddEventListener) ~= "function" then return end
    self:AddEventListener("PLAYER_LOGOUT", "OnSavedVarsBudgetLogout", SAVED_VARS_LOGOUT_PRIORITY)
end

--- The last logout's record, as a fresh copy (its drops copied entry by entry), or nil.
--- Read-only by construction: a surface holding the live table could rewrite the only
--- trace a dropped list leaves.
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

--- THIS character's own file — `BootyBayBrokerCharDB`, a chunk of its own with its own
--- 262,143 — counted now, for the status line only: 4.9 % of its table at its caps, and
--- holding consented player-owned evidence the ladder never touches. Counted when asked
--- rather than kept in the logout record, because that record is ACCOUNT-wide: a figure
--- taken at the last logout would be whichever character logged out last, shown to every
--- other one. Answers the count and the line, or nil when there is no file to count or
--- the walk raises.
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
