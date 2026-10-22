-- Scanner.lua — the LEGACY auction-house scan lane, and the scan-record seam every
-- lane writes through. Loaded by the Classic TOCs and, for WoW Forever, by the
-- Mainline TOC under `[AllowLoadGameType camelot]`; runtime-gated either way. Where
-- the client runs the modern auction house (IsUsingLegacyAuctionClient false, which
-- includes Forever) the legacy lane stands down, and this file still provides the
-- record writer (BBB.ScanRecords), the scan-fresh price source and the `/bbb scan`
-- entry that ReplicateScan.lua's lane is reached through.
--
-- The legacy lane scans the Auction House and writes a deduped, protocol-shaped
-- export into BootyBayBrokerDB.global.exports. The desktop helper reads that
-- SavedVariables file AFTER the player /reloads or logs out (SavedVariables flush
-- only then), then uploads it.
--
-- Trigger (owner directive 2026-07-21): capture is AUTOMATIC. Opening the AH
-- starts a throttled, Blizzard-guideline-compliant scan whenever collection is
-- consented. Every sweep crawls the listing page by page, slowly, always yielding
-- the query slot to the player; a MANUAL sweep (`/bbb scan`, an explicit immediate
-- boost) also bids once per visit, after its opening sprint, for the server's
-- whole-market getAll download (see bidWholeMarketDownload).
-- Consent is UNCHANGED — MarketCollectionConsented() + IsScanUploadSupported()
-- remain the sole gate on an UPLOAD; only the trigger moved from a slash command to
-- the event. Since 2026-10-09 an install running WITHOUT the desktop app sweeps too
-- (Bridge.lua `IsStandalone`, through the `ScanSweepAllowed` seam), for its own
-- scan-fresh prices only: StoreExport writes that sweep's price summary into
-- `db.global.localScanPrices`, a table the helper never reads, and the export above
-- receives nothing.
--
-- "Slowly" is two mechanisms, both below. A PACE TIER (db.profile.scanner.pace,
-- set by `/bbb pace`) scales the per-turn work budgets and the inter-page interval, and an
-- adaptive governor scales the tier further whenever the client reports the player
-- is actually losing frames. A RESUME CHECKPOINT lets a crawl the player walked away
-- from be picked up at the page it never banked on their next visit, rather than
-- re-reading a realm that takes 800+ pages to walk. The checkpoint is session-scoped
-- and in memory; see `resumePoint` for why persisting it would be wrong.
--
-- HOW ROWS REACH DISK WHEN THE PLAYER /RELOADS, which is load-bearing and was
-- undocumented. Nothing in this file listens for the reload itself; rows reach
-- SavedVariables because the client fires AUCTION_HOUSE_CLOSED as the UI tears down,
-- and OnAuctionHouseClosed settles whatever is in flight through StoreExport. The
-- field evidence for that is the visit quoted under SCAN_SPRINT_ROWS: 350 rows banked
-- across a thirteen-second TBC visit the player ended with a reload. Two consequences
-- this file is built around. First, EVERY lane that can hold unwritten rows has to be
-- settled from that one handler — the paged crawl and, since the sprint-first change,
-- the traversal of a landed download too (see OnAuctionListUpdate's retirement, which
-- commits the crawl's fragment before destroying it). Second, the dependency is on a
-- client behaviour we do not control, so PLAYER_LOGOUT carries the same settle as
-- belt and braces: on a client that tears the auction house down without the event,
-- or that logs the player out from the auctioneer, it is the only settle there is.
--
-- The export is a PLAIN Lua table so the desktop can parse it with its no-VM Lua
-- value parser; no serializer library is involved, and since issue #158 the addon
-- ships none. Its identity fields mirror packages/protocol `Scan`
-- (region/realm/faction/gameVersion/scannedAt/scanType). Its rows are stored PACKED
-- (svSchema 3) when the helper has advertised a reader for that shape —
-- `auctionsPacked`, decimal chunk strings, beside `priceSummaryPacked` — and FLAT
-- (svSchema 2) otherwise: `auctionsFlat`, five cells a listing, beside a compact
-- per-item `priceSummary`. Either way the helper rebuilds the same wire `auctions`
-- array from them. The nested `auctions` array older versions wrote is only ever READ
-- now (see the row-store accessors). The NAMED completeness fields StoreExport
-- documents ride alongside, so the helper can build the upload payload 1:1.

local ADDON_NAME, BBB = ...

-- Defence in depth; never scan Retail.
--
-- IT IS A LOAD-TIME READ, and on WoW: Forever that matters to a file that never
-- scans there either. This file defines the record-writer seam `ReplicateScan.lua`
-- writes through (`BBB.ScanRecords`, at the foot), the `InitScanner` step that
-- wires that lane, and the `StartScan` entry `/bbb scan` routes through it — so a
-- `true` here on a Forever client leaves that client with no scan lane AT ALL, not
-- merely with this one shut. Forever runs the modern engine, so its `WOW_PROJECT_ID`
-- can read MAINLINE (decision D16); `Constants.lua` is what must therefore answer
-- `IS_RETAIL` false below interface 100000, and this line depends on it doing so.
--
-- ONLY ON A POSITIVE READING. With the build unreadable at load, Constants keeps the
-- MAINLINE id's Retail claim (only a reading may overturn it) and repairs IS_RETAIL
-- when the reading arrives — a repair a file-scope return cannot see, so a Forever
-- client that was a beat late naming its build lost both scan lanes for the session.
-- An absent reading is exactly the one Constants says not to trust, so the file loads
-- and the runtime gates decide: Retail is never scanned by them either (its scan
-- upload is unsupported, so InitScanner is never wired and StartScan refuses).
if BBB.IS_RETAIL and BBB.INTERFACE then return end

-- CLIENT row budget, derived from what each game's SavedVariables FILE can hold —
-- not from the protocol's per-upload maximum. packages/protocol caps Scan.auctions
-- at 200_000, but that bounds one wire payload; the on-disk aggregate is a different
-- budget and it is SHARED with every other collector.
--
-- THE CEILING PUC ITSELF ENFORCES IS THE CONSTANT TABLE. WoW loads a SavedVariables
-- file as ONE Lua chunk (one function); PUC 5.1's LOADK indexes that chunk's constant
-- table with the 18-bit Bx operand (MAXARG_Bx = 262,143; lcode.c raises "constant table
-- overflow"), and every DISTINCT literal in the whole account-wide file shares it.
-- Crossing it is not a degradation: the file fails to compile, AceDB opens defaults,
-- and the next flush overwrites every export, character and BMAH record at once. (A PUC
-- fact, not a measured WoW-client one: the budget model grades every client fact
-- hypothesis-grade until a live client proves it.)
--
-- WHAT A ROW COSTS THAT TABLE IS DECIDED BY THE SHAPE IT IS WRITTEN IN. Measured with
-- PUC Lua 5.1.5 `luac -p -l` on the client's exact serialization, 120,000 rows over
-- 20,000 items with every price distinct (the constant-budget design,
-- docs/superpowers/specs/2026-09-22-savedvars-constant-budget.md, Appendix A):
--
--     shape                               | constants | % of 262,143 | instructions |   bytes
--     flat   `auctionsFlat`   (svSchema 2) |   243,196 |        92.8% |      683,519 | 13.4 MB
--     packed `auctionsPacked` (svSchema 3) |       169 |        0.06% |          165 |  3.0 MB
--
--   * FLAT pays one slot per DISTINCT number, so its cost is how many distinct prices
--     the market holds — which nobody controls — and at the Forever cap the worst case
--     fills the table on its own. The nested one-table-per-row shape older builds wrote
--     costs the same slots (repetition is free in the constant table).
--   * PACKED writes the rows as decimal chunk strings of EXPORT_PACK_ROWS rows, and a
--     string costs one slot however long it is — so its cost is the chunk count, which
--     this file controls, and it does not move with the market at all.
--
-- So StoreExport writes PACKED whenever the helper can read it (`HelperMaxSvSchema`)
-- and FLAT only for a helper that never advertised the packed reader, and the
-- row-store accessors below read all three shapes.
--
-- THE INSTRUCTION COUNT IS NOT A CEILING. An earlier revision of this comment said PUC
-- 5.1 caps a function at 2^18 instructions and that the nested shape "blew" it — the
-- theory behind the Forever beta's reload price loss. Both halves were wrong. PUC's code
-- vector grows to MAX_INT (lcode.c, `luaK_code`); 2^18 is `MAXARG_Bx`, the constant-table
-- bound above; and `luac` compiles the 683,519-instruction flat file without complaint.
-- Nor has any WoW-client instruction ceiling been measured: the one client that refused
-- the file refuses it at EVERY size, a 6.6 KB file included, which is a different bug
-- entirely (docs/handoff/handoff-reload-price-loss-20260919.md). The flat shape replaced
-- the nested one for being a quarter cheaper to compile (~5.2 instructions a row against
-- ~7) and one table rather than one per row — a cheaper, smaller file, never a load fix.
--
-- PER-SWEEP CAPS. Loading clients keep 40,000 rows, sized against the flat shape an old
-- helper's install still writes: a generated worst case puts 40,000 flat rows at 157,819
-- distinct constants, 60% of the ceiling (the real Forever beta file carries only ~2,104
-- at 40,000 rows; a fresh market's buyouts and bids repeat heavily). Forever gets
-- 120,000: three times its 41,302-listing megaserver, below the protocol and helper's
-- 200,000-row ceilings, and a worst-width 120,000-row JSON body still fits the scan
-- route's dedicated 16 MiB parser. The desktop parser's node ceilings (MAX_VALUE_NODES /
-- MAX_TABLE_FIELDS, 4,000,000 each, luaval.rs) are the second-tightest: a flat row is six
-- parser units and a packed chunk of EXPORT_PACK_ROWS rows is one. The flat worst-case
-- figures, kept for the aggregate budget this file shares (Collectors.lua's block):
--
--     flat rows | distinct constants | % of 262143 | parser nodes | file bytes
--        40000  |            157819  |        60%  |    2,130,902 |     45.8M
--       200000  |            477802  |       182%  |    3,090,902 |     66.7M
--
-- THE AGGREGATE — SCAN_EXPORT_MAX_TOTAL_ROWS, what every realm's export together may
-- hold — IS A WHOLE NUMBER OF PACKED SWEEPS: FOUR on the loading clients, THREE on WoW
-- Forever. PruneExports charges a flat (or nested) row EXPORT_FLAT_ROW_WEIGHT and a
-- packed row one — the measured byte ratio, 13.4 MB against 3.0 MB per 120,000 rows —
-- and the default is the per-sweep cap times a per-edition sweep count.
--   * Loading clients: four sweeps, which is one flat sweep's weight (4 x 40,000), so a
--     flat-only store (an old helper) retains exactly what it retained when the
--     aggregate was one sweep of rows, and a packed store four realm-factions.
--   * WoW Forever: three. Not four, because the desktop reads the whole account file
--     under ONE parse budget (luaval.rs MAX_STREAMING_PARSE_BYTES, 64 MiB) and reads the
--     scans last: measured on the production reader, the documented caps without scans
--     charge 32.2 MB of it and each packed 120,000-row sweep 9.6 MB, so three sweeps land
--     at 90.9 % and four at 105.2 % — past it, the oldest sweep would go unread on every
--     pass. Three is both factions of one ruleset and one more.
-- A flat Forever sweep weighs 480,000, past the three-sweep default; it is kept anyway,
-- because PruneExports never evicts the just-written key (budget = max(configured,
-- keepWeight)) — so a flat-only store still holds its latest sweep, and only that. The
-- same rule is why both defaults move with the per-sweep cap: a larger per-sweep cap
-- would otherwise defeat the aggregate one. Overridable for tests.
--
-- THE MAIN CHUNK RUNS CLOSE TO LUA 5.1'S CEILING OF 200 ACTIVE LOCALS (183 at the last
-- count), which is why a constant or helper used by exactly one function lives in a `do`
-- block beside it, here and at every site whose note points back to this paragraph. A
-- load that crosses the ceiling does not degrade: the file fails to compile, and with it
-- both scan lanes (ReplicateScan.lua writes through this file's ScanRecords). Check
-- `luac -l` (the main function's slot count) before adding one.
--
-- `defaultScanMaxRows()` answers the per-sweep cap and `defaultScanMaxRows(true)` the
-- aggregate's default, per edition: ONE main-chunk local for both, because the chunk
-- has no local to spare on a second.
local defaultScanMaxRows
do
    local SCAN_LOADING_MAX_ROWS = 40000
    local SCAN_FOREVER_MAX_ROWS = 120000
    -- Whole packed sweeps the aggregate holds by default (the header says why each).
    local SCAN_LOADING_AGGREGATE_SWEEPS = 4
    local SCAN_FOREVER_AGGREGATE_SWEEPS = 3
    defaultScanMaxRows = function(aggregate)
        local forever = BBB:GetGameVersion() == "forever"
        local rows = forever and SCAN_FOREVER_MAX_ROWS or SCAN_LOADING_MAX_ROWS
        if not aggregate then return rows end
        return rows * (forever and SCAN_FOREVER_AGGREGATE_SWEEPS or SCAN_LOADING_AGGREGATE_SWEEPS)
    end
end
-- What one flat (or nested) row costs the aggregate budget, in packed rows: the byte
-- ratio the header measures. On the loading clients the aggregate's four sweeps are
-- exactly one flat sweep at this weight, which is what keeps a flat-only store's
-- retention where it was (the header's last paragraph). A main-chunk local, read by
-- PruneExports.
local EXPORT_FLAT_ROW_WEIGHT = 4
-- An unresolved interface is not an Era answer. Do not store its temporary
-- fallback as an explicit override; readers resolve it after identity settles.
-- A known client still publishes its ordinary defaults, and AppData overrides
-- (including an explicit 40,000 on Forever) keep their existing precedence.
--
-- THE AGGREGATE'S UNIT IS WEIGHT — packed rows — and an explicit override is read in
-- that unit too: SCAN_EXPORT_MAX_TOTAL_ROWS = 40000 holds 40,000 packed rows or 10,000
-- flat ones, since PruneExports charges a flat row EXPORT_FLAT_ROW_WEIGHT. The per-sweep
-- SCAN_MAX_ROWS stays plain rows.
if BBB.INTERFACE then
    BBB.SCAN_MAX_ROWS = BBB.SCAN_MAX_ROWS or defaultScanMaxRows()
    BBB.SCAN_EXPORT_MAX_TOTAL_ROWS = BBB.SCAN_EXPORT_MAX_TOTAL_ROWS or defaultScanMaxRows(true)
end
-- How long the player's OWN banked sweep may price this realm's in-game surfaces
-- (owner directive 2026-09-01). It mirrors the window a valid scan earns from the
-- server (SCAN_ENTITLEMENT_WINDOW_MINUTES, 180) deliberately: the two are answers to
-- the same question — how long is one reading of a market worth showing — and a
-- device that scanned holds both at once, so a local source outliving the delivered
-- one it feeds would be the addon disagreeing with the server about its own data.
--
-- A WINDOW, so it is read through StoredBound and an unreadable value falls back to
-- the shipped default rather than to zero (Constants.lua argues the classification).
-- An EXPLICIT zero (or less) is returned verbatim and switches this source off
-- entirely, on every edition — Forever's open-ended source included, which ignores
-- every positive value — and that is the escape hatch that contract promises and the
-- shape a kill flip would take (openScanPrices reads it before the Forever arm).
BBB.SCAN_PRICE_WINDOW_SECONDS = BBB.SCAN_PRICE_WINDOW_SECONDS or 3 * 60 * 60
-- Re-listen budget: how many AUCTION_ITEM_LIST_UPDATE events to wait for full row
-- resolution before exporting whatever resolved. On the paged crawl this is a
-- PER-PAGE budget (many legitimate pages must not force a premature finish).
--
-- EVENTS THE CLIENT FIRED, and nothing else (#179). It also used to stand in for four
-- budgets that count something else — timer TURNS the crawl took re-reading one page,
-- QUERIES the client refused, and STARTS the automatic path attempted — so tuning the
-- one this name describes silently moved the others. Each of those now has a budget
-- of its own below, all shipped at the 40 they ran on here, so the split changes no
-- default behaviour; what it changes is that each is spent only by what it counts.
-- Overridable for tests.
BBB.SCAN_MAX_EVENTS = BBB.SCAN_MAX_EVENTS or 40
-- How many recheck TURNS the paged crawl may spend on ONE page that keeps reading
-- empty (the "empty-page" give-up), or on one whose frame never stops holding the
-- previous page or a frame wider than a page (the "page-unanswered" give-up; its own
-- counter, the same bound). Timer turns, one per recheck interval — not events.
BBB.SCAN_MAX_PAGE_RECHECKS = BBB.SCAN_MAX_PAGE_RECHECKS or 40
-- How many times the recheck chain may re-begin a page whose readiness probe stalled
-- on a row the client has not resolved, before the page is FORCED through with the
-- rows that did resolve. Turns spent waiting on the client's item cache.
BBB.SCAN_MAX_RESOLUTION_RECHECKS = BBB.SCAN_MAX_RESOLUTION_RECHECKS or 40
-- How many page queries in a row the client may refuse by RAISING before the sweep
-- settles ("query-refused"). Reset by any query that goes out.
BBB.SCAN_MAX_QUERY_REFUSALS = BBB.SCAN_MAX_QUERY_REFUSALS or 40
-- How many times the automatic start may re-attempt, when the query throttle was busy
-- at the auction house opening, before it drops the visit. Attempts, not events.
BBB.SCAN_MAX_START_RETRIES = BBB.SCAN_MAX_START_RETRIES or 40
-- How long (seconds) the crawl keeps ASKING for a slot the client's own gate will
-- not grant, before it settles the sweep as `gate-refused`.
--
-- WHY THIS IS A WALL CLOCK AND SCAN_MAX_EVENTS IS NOT. That budget was sized as a
-- PER-PAGE list-update allowance and was then reused, unchanged, as the run of
-- consecutive gate refusals — polled once a second. Forty list-updates on one page
-- is generous; forty seconds of a busy shared query slot is not, and it is the whole
-- of what the crawl was given: measured on the harness, a gate that shut two seconds
-- into a visit settled the sweep 40.1 s later, after which nothing re-armed it (only
-- AUCTION_HOUSE_SHOW starts a scan) and every /bbb scan the player then typed
-- answered "can't query the auction house right now" for as long as the client's
-- allowance stayed spent. A count reused across two tick rates is how one tunable
-- comes to mean two things.
--
-- 600 s: longer than a legacy whole-market download's own allowance (the community's
-- full-scan implementations hard-code a fifteen-minute re-scan countdown, cited in
-- docs/addon-design.md rather than here), so a visit that opens while somebody
-- else's download cooldown is draining is one this crawl WAITS OUT rather than one it
-- abandons. It is also the same number SCAN_VISIT_PAGE_BUDGET_SECONDS calls "longer
-- than any visit measured in the field", which is the honest ceiling on how long a
-- player stands at an auctioneer at all: past it the auction house closing settles
-- the sweep anyway, through the teardown that has always owned that ending.
--
-- CONTINUOUS, and that is what makes a long window safe: any query that actually goes
-- out resets the clock (see pagedTick's gate arm), so this bounds one unbroken run of
-- refusals rather than a lifetime of them. An explicit 0 settles on the first refusal,
-- which is what "no patience" means on this axis. Overridable for tests.
BBB.SCAN_GATE_PATIENCE_SECONDS = BBB.SCAN_GATE_PATIENCE_SECONDS or 600
-- Bound per-frame work twice: a deterministic row ceiling and, on live clients,
-- a small elapsed-time budget. This keeps both the readiness pass and row
-- extraction from turning a large AH into a single-frame hitch while retaining
-- every resolved row. Both are overridable for tests.
-- How many unresolved rows ONE page may ask the client to load before it gives up on
-- the rest of them (see noteColdRow / beginColdRetry).
--
-- The retry creates an Item object and a closure PER ROW, all inside one slice of one
-- turn, and then holds the page open until they answer. At the scale it was designed
-- for — a legacy auction-house page, fifty rows — that is a handful of allocations and
-- a bounded wait. Unbounded, it is neither: this file's whole extraction apparatus
-- (SCAN_ROWS_PER_TICK, SCAN_WORK_BUDGET_MS, the pace governor) exists to keep a large
-- result off one frame, and an arming loop with no ceiling would walk straight past all
-- three.
--
-- 50 is `NUM_AUCTION_ITEMS_PER_PAGE`, i.e. every row of one page: on the lane this
-- feature serves, the budget cannot bind at all, and it exists to bound the shapes that
-- are not that lane. Rows past it are skipped exactly as they were before the retry
-- existed, so the net is still never FEWER rows than the addon banked before — only
-- fewer recovered ones. A client with wider pages loses the excess on the same terms.
-- An explicit 0 turns the retry off entirely. Overridable for tests.
BBB.SCAN_COLD_ROWS_PER_PAGE = BBB.SCAN_COLD_ROWS_PER_PAGE or 50
BBB.SCAN_ROWS_PER_TICK = BBB.SCAN_ROWS_PER_TICK or 500
BBB.SCAN_WORK_BUDGET_MS = BBB.SCAN_WORK_BUDGET_MS or 2
-- Minimum spacing (seconds) between the paged crawl's own QueryAuctionItems calls.
-- "Slowly" per the owner directive; the client's CanSendAuctionQuery gate is the
-- hard throttle, this is the polite floor on top of it. Overridable for tests.
BBB.SCAN_PAGE_INTERVAL = BBB.SCAN_PAGE_INTERVAL or 1.0
-- Whether each page query is preceded by pinning the browse list's sort column.
--
-- The legacy auction house serves a page in whatever order the SERVER last sorted
-- the list into, and nothing in this file was asking for one — so two queries seconds
-- apart could describe the same listing in two different orders. The whole
-- page-boundary apparatus here is paying for that instability: frameFingerprint
-- samples the first and last row of a batch, SCAN_MAX_RESTARTS guards "a listing that
-- will not hold still", and crawl.frameTaken withholds the wire completeness label
-- whenever the guard cannot clear a frame. A deterministic sort column costs one API
-- call per page and takes the instability away at the source.
--
-- LIVE-CLIENT CAVEAT, and the reason this is a knob rather than a constant: the
-- browse list is a SHARED frame — the same one the player's own search renders into
-- — so pinning our sort changes the order they are looking at if they are looking at
-- it when we query. Everything else in this file already overwrites that frame's
-- CONTENTS on every page (which is what the whole yield apparatus exists to be polite
-- about), so the ordering is not a new intrusion; but it is a visible one, and an
-- owner who finds it perturbs browsing can set this false and lose nothing but the
-- stability above. `false` is honoured: read with an explicit nil test rather than
-- `or true`, which would silently promote a deliberate false back to the default.
if BBB.SCAN_PIN_SORT == nil then BBB.SCAN_PIN_SORT = true end
-- How many RAW listings one auction-house visit may read before the polite floor
-- above starts applying to it at all.
--
-- WHY A SPRINT EXISTS. The floor is the addon being a good citizen across a sweep
-- that runs for MINUTES; it was also being charged to the first ten seconds of every
-- visit, which is the only part of a visit most players ever give us. Measured on a
-- live TBC anniversary client (Nightslayer-US Horde, 135,780 listings, 2026-08-18):
-- the player opened the auction house, the crawl read seven pages at ~1.86 s each,
-- the player reloaded thirteen seconds later, and the visit banked 350 rows — under
-- the ingest service's 500-row partial-grant floor, so the upload was rejected and
-- the visit bought that player nothing whatsoever. The realm needs 68-110 minutes at
-- that cadence, which no visit has.
--
-- WHY IT IS SAFE. The client's own CanSendAuctionQuery gate is Blizzard's rule about
-- how often a page may be asked for, and this file already obeys it unconditionally
-- (selfQuery's caller checks it, and a refusal keeps the existing backoff). The
-- polite floor is an ADDITIONAL courtesy this addon invented; the widely used legacy
-- scanners on this client keep no such floor at all — they queue the next page
-- straight off CanSendAuctionQuery(), which is the community-standard cadence here.
-- (The source read to establish that is cited in docs/addon-design.md; naming it in
-- this file is forbidden, and rightly — see test_scan_addon_yield's standing rule
-- that no third-party addon is referenced here.) So the sprint is not a new risk, it
-- is this addon declining to be slower than every other scanner for the one stretch
-- where slowness costs the player the whole visit.
--
-- BOUNDED, which is what keeps the courtesy: 600 rows is twelve 50-row pages, after
-- which pageIntervalSeconds() governs for the rest of the visit exactly as before.
-- 600 rather than 500 leaves margin over the server's partial-grant floor for the
-- rows the export filter drops (bid-only listings, rows the client never resolved).
--
-- VISIT-LOCAL, never sweep-local: a crawl resumed from an earlier visit's checkpoint
-- sprints ITS first pages too, because the quantity this bounds is how long the
-- player has been standing at the auctioneer, not how much listing the checkpoint
-- carries. Overridable for tests.
BBB.SCAN_SPRINT_ROWS = BBB.SCAN_SPRINT_ROWS or 600
-- The other half of that bound, in the unit the paragraph above actually argues in.
--
-- "The first ten seconds of every visit" is a TIME claim, and the row allowance was
-- the only thing enforcing it. A sprint that cannot QUERY reads no rows, so
-- visitRowsRead cannot advance and the allowance never spends: on a client whose
-- query slot is held for the visit — a second auction-house addon crawling hard, a
-- server-side throttle — the crawl polled a shut CanSendAuctionQuery at the sprint's
-- 4 Hz cadence for the whole visit and never de-escalated to the 1 Hz one. Measured on
-- the harness: 60 consecutive polls, all at 0.250 s, bounded only by the probe.
--
-- 20 s rather than 10 leaves the shipped row allowance the thing that normally ends a
-- sprint: twelve 50-row pages at the measured ~1.5 s a page is ~18 s of healthy
-- crawling, so this bound bites on the sweep that is NOT reading rather than on the
-- one that is. An explicit 0 ends the sprint at its first tick, which is what "no
-- sprint" means on this axis too. Overridable for tests.
BBB.SCAN_SPRINT_MAX_SECONDS = BBB.SCAN_SPRINT_MAX_SECONDS or 20
-- How long a crawl may plausibly spend walking one listing before the pace tier's
-- COURTESY STRETCH stops being a courtesy and becomes the reason the realm is never
-- read (#316).
--
-- The tiers stretch SCAN_PAGE_INTERVAL by 1.5x (balanced) or 2x (background) to keep
-- the shared listing frame usable while a sweep runs. On a small realm that costs
-- seconds. On the 135,670-listing realm this issue was filed against it is 2,714 pages
-- at 1.5 s each — 68 minutes, against a visit measured at thirteen seconds — so the
-- stretch is not making a long crawl politer, it is making a finishable crawl
-- unfinishable, and the player pays the politeness for a frame nobody is reading by
-- then anyway.
--
-- 600 s: longer than any visit measured in the field, and a third of
-- SCAN_RESUME_MAX_SPAN — the window a stitched capture may span at all — so a listing
-- whose TIER-PACED walk cannot fit inside it is one the stretch is charging the player
-- for nothing. An explicit 0 disables the relief, which is what "never give the
-- stretch up" means. Overridable for tests.
BBB.SCAN_VISIT_PAGE_BUDGET_SECONDS = BBB.SCAN_VISIT_PAGE_BUDGET_SECONDS or 600
-- How long (seconds) a crawl parked on a whole-market download waits for it before
-- taking the listing back.
--
-- The download is now bid for from INSIDE a crawl that has already banked its sprint
-- (see SCAN_SPRINT_ROWS and the bid in finishScan), which changes what the wait can
-- be measured in. It used to be measured in re-reads — SCAN_MAX_EVENTS of them at
-- SCAN_PAGE_INTERVAL each — because the sweep held nothing and every turn spent
-- waiting was a turn not spent reading. With six hundred rows already banked the
-- wait costs the visit only the difference between a whole-market answer and the
-- pages the crawl would otherwise have walked, so it is a TIME bound and a generous
-- one: the community's own full-scan implementations wait for this same query with
-- no timeout at all (cited in docs/addon-design.md, not here — see SCAN_SPRINT_ROWS).
--
-- Three minutes is longer than any legacy getAll observed answering and short enough
-- that a player who stays at the auctioneer still gets a crawl out of the visit.
-- Overridable for tests.
BBB.SCAN_GETALL_WAIT = BBB.SCAN_GETALL_WAIT or 180
-- How long (seconds) the crawl steps aside after observing a query WE did not
-- issue (the player browsing, or another addon). The user always wins the query
-- slot; the window is refreshed on every foreign query, and SCAN_MAX_YIELD_DEFERRAL
-- below bounds how far those refreshes may push it. Overridable for tests.
BBB.SCAN_USER_YIELD = BBB.SCAN_USER_YIELD or 10
-- How many times ONE auction-house visit's crawl may step aside for the player
-- before it gives up for that visit. The crawl and the player share a SINGLE
-- listing frame, so every resumed page query replaces what the player is reading.
-- Without a bound, a player who keeps searching is interrupted for the whole visit.
-- Past the budget the sweep finishes with whatever it captured and the rest of the
-- visit belongs to the player; `/bbb scan` re-opens the budget on request.
-- Overridable for tests.
BBB.SCAN_MAX_USER_YIELDS = BBB.SCAN_MAX_USER_YIELDS or 3
-- How long (seconds) ONE step-aside episode may be stretched by further foreign
-- queries before the yield window is allowed to expire regardless.
--
-- SCAN_USER_YIELD bounds the wait after the LAST interruption; nothing bounded the
-- wait overall. The budget above counts only interruptions landing OUTSIDE an open
-- window (see OnForeignAuctionQuery), and every interruption refreshed the window —
-- so a second auction-house addon querying more often than once per SCAN_USER_YIELD
-- re-parked the crawl before it could ever have a turn, spent exactly one unit of a
-- budget of three, and held the visit for as long as it kept working: no page
-- banked, no listing total learned, no export, no checkpoint, and a panel still
-- reading "waiting for the auction house to answer". Measured 2026-08-07 on a live
-- TBC client over three consecutive auction-house visits, with a second
-- auction-house addon crawling in the background.
--
-- WHICH addon does not matter and is deliberately not recorded: it was the
-- reproduction condition, not a dependency. The coupling is Blizzard's — one
-- QueryAuctionItems slot and one listing frame, shared by every consumer — so any
-- second consumer reproduces it, and nothing here is or may become a special case
-- for a particular one.
--
-- The two rules are individually right and compose into a hole, so this closes it
-- from the side neither of them watches: elapsed time. Past the ceiling the window
-- stops being extended, it expires, the crawl takes a turn, and the next foreign
-- query lands outside a window — which costs a unit, opens a fresh episode, and
-- after SCAN_MAX_USER_YIELDS of them reaches the give-up that exports what the
-- sweep read and parks a cursor for the next visit.
--
-- 30 is three SCAN_USER_YIELDs: long enough that a player firing off several
-- searches in a row is still one step-aside (the burst rule the window exists for),
-- short enough that a stream which outlasts half a minute is treated as the machine
-- it is. With SCAN_MAX_USER_YIELDS at 3 the worst case is three such episodes —
-- about a minute and a half of parked time across a visit that runs for minutes —
-- and the sweep settles with rows rather than stalling silently.
-- Overridable for tests.
BBB.SCAN_MAX_YIELD_DEFERRAL = BBB.SCAN_MAX_YIELD_DEFERRAL or 30
-- How long (seconds) the crawl steps aside for a query another ADDON issued, as
-- opposed to one the player made through the auction house UI.
--
-- The two are not the same event and were being treated as one. A player's search
-- deserves the full SCAN_USER_YIELD: they are reading the listing frame we would
-- otherwise overwrite, and a burst of searches is one intent, which is what the
-- refresh-and-episode machinery above exists to model. Another addon's background
-- crawl is reading nothing a person is looking at. It ran the visit budget down,
-- and each of its queries bought a ten-second stand-down that a stream arriving
-- faster than that renewed indefinitely — the livelock SCAN_MAX_YIELD_DEFERRAL
-- bounds but does not remove.
--
-- So an addon-origin query is answered differently in three ways, and all three
-- matter (see OnForeignAuctionQuery): it parks the crawl only briefly, it does
-- NOT refresh a window that is already open, and it costs no unit of
-- SCAN_MAX_USER_YIELDS. The first two together are what guarantee forward
-- progress: without the no-refresh rule a short window renewed on every foreign
-- query is the same livelock at a smaller scale. The third is what stops another
-- addon from ending our sweep for the whole visit.
--
-- What does NOT change with origin is the frame invalidation — the generation
-- bump and the dropped page work. Their query fills the SAME listing
-- frame ours would have, so rows captured across it are not ours to keep no
-- matter who asked. Only the pacing is origin-dependent; the integrity rule is not.
--
-- 1.5 is one SCAN_PAGE_INTERVAL plus a margin: long enough that our next page
-- query does not land on top of the response they are waiting for, short enough
-- that two scanners interleave instead of one starving. Overridable for tests.
BBB.SCAN_ADDON_YIELD = BBB.SCAN_ADDON_YIELD or 1.5
-- How long (seconds) a query may go unanswered before the sweep gives up. Every
-- OTHER recovery chain in this file is armed from INSIDE a list-update handler, so
-- a query the client never answers used to leave scanInProgress true with an empty
-- timer queue: nothing was exported for the visit, the next automatic start was
-- swallowed by the in-progress guard, and /bbb scan answered "a scan is already
-- running" until the auction house closed. Generous against a real client, which
-- answers a page in well under a second. Overridable for tests.
BBB.SCAN_RESPONSE_TIMEOUT = BBB.SCAN_RESPONSE_TIMEOUT or 30
-- How many times ONE paged sweep may restart from page 0 before it settles. The
-- getAll path bounds itself (SCAN_MAX_EVENTS eventually forces the traversal
-- through); the crawl had no equivalent, so a listing that keeps shifting could
-- re-crawl for the whole visit, export nothing, and hold scanInProgress so
-- /bbb scan refused. A restart only happens on a sweep that has captured nothing
-- (see OnForeignAuctionQuery), so the give-up costs no captured rows.
-- Overridable for tests.
BBB.SCAN_MAX_RESTARTS = BBB.SCAN_MAX_RESTARTS or 10
-- How many times the paged crawl re-reads a browse frame it cannot distinguish from
-- the one that was there before it asked. Past the budget the frame is TAKEN —
-- whatever the frame's provenance was when the snapshot was armed. ONE window, both
-- arms: an unknown frame that never changes is far more likely to be a market that
-- did not move than a response that never came, and the alternative is refusing a
-- legitimate answer forever.
--
-- The refusal used to be unbounded whenever we KNEW the frame held a different page
-- of ours, which is unsafe in the one case the fingerprint cannot see: it samples the
-- first and last row of the batch, so a mass-poster's run of identical auctions makes
-- two consecutive pages hash the same and the genuine answer to page N+1 reads as
-- page N still on display. The crawl then re-read until its per-page budgets drained
-- and exported a 2-of-6-row fragment.
--
-- The accepted trade: a frame that really IS stale and survives the budget gets
-- banked twice. That is the pre-guard behaviour (nothing correlated a response at
-- all before this snapshot existed), and for the homogeneous runs that defeat the
-- fingerprint the duplicate is content-identical anyway — while the unbounded
-- refusal reproducibly truncated whole sweeps. Community scanners (aux, Auctioneer,
-- TSM) correlate nothing at all, so a bounded guard still exceeds the norm.
--
-- That trade is about the ROWS, and an earlier version of this comment stopped there —
-- which quietly left the WIRE LABEL resting on it too. It cannot carry that weight. When
-- the take is wrong the duplicate batch also inflates `seen`, so the crawl reaches the
-- advertised total a page EARLY and a sweep with a hole in it was stamped complete = true:
-- measured at itemIds 1,2,2,2,2,2 over a six-listing realm, with itemIds 3-6 never read.
-- Nothing in the paragraph above argues for that; it argues for keeping the rows. So a
-- take now sets crawl.frameTaken, and BOTH derived answers refuse the sweep resting on
-- it: sweptWholeListing withholds the wire label, and walkedWholeListing withholds the
-- retention claim. The rows are still banked exactly as this budget intends — what the
-- take no longer buys is the right to EVICT a materially larger, still-fresh export for
-- the same key (see StoreExport's keep-better guard), which is a decision the rows-only
-- argument above was never making. How long "still fresh" lasts against a take is a
-- SHORTER window than against the other give-ups, because the false-positive case above
-- is a standing property of a realm rather than a transient — see
-- SCAN_TAKEN_FRAME_KEEP_BETTER_SECONDS.
-- Overridable for tests.
BBB.SCAN_FRAME_RECHECKS = BBB.SCAN_FRAME_RECHECKS or 3
-- How long a strictly LARGER prior export for the same key is protected from being
-- replaced by a smaller one. Both finishers already refuse to clobber a prior
-- export with NOTHING; a give-up sweep that captured two pages is the same hazard,
-- because the desktop uploads whatever the file holds. Age-bounded so a genuinely
-- shrinking market still gets through: 6 h is well inside the hourly-to-daily cadence
-- of the canonical feeds this data is audited against. Overridable for tests.
BBB.SCAN_KEEP_BETTER_SECONDS = BBB.SCAN_KEEP_BETTER_SECONDS or 6 * 60 * 60
-- The same protection, sized for the one hole signal whose evidence is AMBIGUOUS rather
-- than counted. The two are not the same kind of fact and do not fire at the same rate.
-- A forced page needs SCAN_MAX_EVENTS list-updates, or SCAN_MAX_RESOLUTION_RECHECKS
-- re-reads of a page stalled on an unresolved row, on a SINGLE page before
-- beginPageWork re-enters with force = true, and what it then records is a skip the
-- extract pass actually made. A taken frame needs only SCAN_FRAME_RECHECKS re-reads of a fingerprint
-- that samples the FIRST and LAST row of a batch — and frameFingerprint says in its own
-- comment that a run spanning a page boundary defeats it, because two full pages of one
-- mass-posted run carry the same batch, the same total and the same two row identities.
-- So on a realm carrying such a run the take fires on every sweep, and charging those
-- sweeps the full window would pin that realm's export at one reading per 6 h for as
-- long as its market kept shrinking. The take still refuses to evict — nothing in this
-- file can tell a true take from a false one, and the loss it guards is unbounded while
-- this one is not — it simply stops holding the incumbent for longer than the hazard
-- lasts. Sized against the case that was measured (a larger export banked MINUTES
-- earlier) with room for a repeat sweep in the same visit, and short enough that an
-- honest complete sweep refused by a false take is still well inside the hourly cadence
-- of the canonical feeds. Overridable for tests.
BBB.SCAN_TAKEN_FRAME_KEEP_BETTER_SECONDS = BBB.SCAN_TAKEN_FRAME_KEEP_BETTER_SECONDS
    or 30 * 60
-- The ingest service's partial-grant floor, mirrored (its SCAN_PARTIAL_GRANT_MIN_ROWS,
-- default 500): an honest fragment carrying at least this many listings earns the
-- Classic price window exactly as a complete sweep does, and the window is renewed per
-- valid scan. So where one can be earned (the market lane armed, on a Classic grant
-- flavor), the keep-better guard does not hold such a fragment back against a
-- larger fragment, nor against a whole-market export once that export needs renewing
-- (SCAN_WINDOW_RENEWAL_MARGIN_SECONDS) — see StoreExport. A value of zero or less
-- means what the server's zero means, that no fragment earns a window, and the guard
-- then holds every fragment as it always did. Overridable for tests.
BBB.SCAN_PARTIAL_GRANT_MIN_ROWS = BBB.SCAN_PARTIAL_GRANT_MIN_ROWS or 500
-- How much of SCAN_PRICE_WINDOW_SECONDS a WHOLE-MARKET export must have left before a
-- fragment that earns the window may replace it. Such an export already earns the
-- window and prices every item it saw, so a short visit that banked the cheapest pages
-- renews nothing the export has not, and replacing it shrank the scan-fresh source to
-- those pages. Once the export is within this margin of the window's end, the next
-- visit renews it. A WINDOW, so StoredBound: an unreadable value is the shipped hour.
-- Overridable for tests.
BBB.SCAN_WINDOW_RENEWAL_MARGIN_SECONDS = BBB.SCAN_WINDOW_RENEWAL_MARGIN_SECONDS or 60 * 60
-- ── Frame-aware pacing (owner directive: "slow the pace of the scanning so it
-- doesn't lag your UI while it runs") ───────────────────────────────────────────
-- The budgets above bound ONE turn; nothing bounded how much of the frame the
-- sweep took overall. SCAN_WORK_BUDGET_MS of a 16.6 ms frame is ~12% of the
-- player's frame budget, spent every frame for the whole sweep, and on the paged
-- crawl that is minutes. These four knobs drive the ADAPTIVE half of the answer:
-- the pace tier (db.profile.scanner.pace) is the player's standing choice, and the
-- governor below scales it further whenever the client says frames are actually
-- being lost.
--
-- The band is deliberate. A single threshold oscillates: the sweep backs off, the
-- frame rate recovers past the same number, the sweep speeds up, and the player
-- feels a saw. Backing off below MIN_FPS and recovering only above GOOD_FPS leaves
-- 30..50 fps as a "this is fine, change nothing" zone.
--
-- MIN_SCALE is a floor rather than a stop: a sweep throttled to nothing still holds
-- scanInProgress and still owes the visit an export, so the slowest state has to
-- remain a state that finishes. Overridable for tests, like every knob above.
BBB.SCAN_PACE_MIN_FPS = BBB.SCAN_PACE_MIN_FPS or 30
BBB.SCAN_PACE_GOOD_FPS = BBB.SCAN_PACE_GOOD_FPS or 50
-- The share of the client's OWN pre-sweep frame rate below which the governor backs
-- off, whatever the absolute numbers are.
--
-- The two thresholds above answer "is this machine struggling". The question the
-- governor actually has is "am I costing this player frames", and that one is
-- RELATIVE — measured, an absolute rule is blind to it twice. A vsync-capped client
-- reports 60 however much frame time the sweep eats, so the governor never engages
-- at all; and a client whose baseline is 100 fps dropped to 40 by the sweep has lost
-- 60% of its frames — the most perceptible case there is — while sitting inside the
-- 30..50 band this file calls fine.
--
-- So the sweep samples the frame rate ONCE, before it does any work, and treats a
-- reading below `baseline * this` as the same evidence a sub-MIN_FPS reading is.
-- Recovery is unchanged: it still waits for GOOD_FPS, because recovering is a guess
-- about headroom and the multiplicative-down/additive-up asymmetry is what damps it.
-- A client that publishes no readable baseline degrades to the absolute floor alone,
-- which is exactly what it had before. Overridable for tests.
BBB.SCAN_PACE_DROP_RATIO = BBB.SCAN_PACE_DROP_RATIO or 0.8
BBB.SCAN_PACE_MIN_SCALE = BBB.SCAN_PACE_MIN_SCALE or 0.2
-- Ceiling on the inter-turn delay the governor may impose. The worker runs on
-- C_Timer.After turns, so a delay is dead time added to every sweep; a quarter of a
-- second per turn is already the difference between a sweep that finishes a visit
-- and one that does not.
BBB.SCAN_PACE_MAX_DELAY = BBB.SCAN_PACE_MAX_DELAY or 0.25
-- How many times SCAN_PAGE_INTERVAL the paged crawl may stretch to. The tier and
-- the governor multiply, so background (2x) at the governor's floor (0.2) would ask
-- for 10x — 10 s a page, i.e. a 40,000-row realm no visit could ever finish. Four
-- is a crawl that is still a crawl.
BBB.SCAN_PACE_MAX_PAGE_STRETCH = BBB.SCAN_PACE_MAX_PAGE_STRETCH or 4
-- ── Resume checkpoint ───────────────────────────────────────────────────────────
-- Three bounds on one hazard — a stitched export whose pages describe a market that
-- has moved on — and each bounds a DIFFERENT quantity. An earlier version of this
-- comment justified 900 s as "well inside the hourly cadence of the canonical feeds
-- this data is audited against" and was wrong about which quantity it was bounding,
-- so the numbers below are each described by what they actually measure:
--
--   SCAN_RESUME_MAX_AGE   ONE HOP. How long a parked cursor stays worth picking up,
--                         measured from the moment it was parked. savedAt is
--                         re-stamped at every park, so this says nothing at all
--                         about the age of the pages the checkpoint is carrying.
--   SCAN_MAX_RESUMES      HOW MANY hops one checkpoint may make. More visits than
--                         one realm's crawl should ever need.
--   SCAN_RESUME_MAX_SPAN  THE ARTIFACT the hops build: wall clock from the original
--                         capture-window start to now. Without it the first two
--                         MULTIPLY rather than intersect — five hops of 900 s stack
--                         into a 75-minute capture window (measured) under a tunable
--                         that reads as if it bounded 15. Half an hour is the widest
--                         stitch that still lands inside the hourly windows the
--                         ingest service buckets contributions into.
--                         Enforced in TWO places, and the second is what makes the
--                         sentence above true of the stored envelope. restoreResumePoint
--                         can only measure the span a checkpoint ARRIVES with; the visit
--                         that accepts it then adds its own crawl on top, which this
--                         file's own numbers put at 13-20 minutes on a 40,000-row realm
--                         before the pace tiers stretch it. Measured: a 600 s hop this
--                         bound had just admitted produced one envelope describing
--                         2,840 s. So pagedTick re-reads the span before every page that
--                         would widen the window and settles the sweep once it is spent,
--                         leaving the artifact bounded by this number plus the single
--                         page already in flight.
--
-- All three overridable for tests.
BBB.SCAN_RESUME_MAX_AGE = BBB.SCAN_RESUME_MAX_AGE or 900
BBB.SCAN_MAX_RESUMES = BBB.SCAN_MAX_RESUMES or 5
BBB.SCAN_RESUME_MAX_SPAN = BBB.SCAN_RESUME_MAX_SPAN or 1800

local scanInProgress = false
local currentScanType = "getAll"
local currentScanRegion = nil
local scanEventCount = 0
local scanGeneration = 0
local scanWork = nil
-- Server epoch (seconds) at which the capture window backing the CURRENT sweep
-- actually began. StoreExport records it alongside scannedAt (the completion
-- stamp) as the OPTIONAL envelope field scanStartedAt, so the desktop can bound a
-- multi-minute paged crawl against the consent floor by its START, not just its
-- end — a revoke→regrant DURING the crawl would otherwise slip through a
-- scannedAt-only check. Set when a scan begins and reset on every restart-from-
-- page-0 (the rows captured before a restart are discarded, so the window
-- restarts too).
local scanStartedAt = nil
-- When the sweep the player is WATCHING began, which is a different question from
-- the one above and needs two clocks to answer honestly.
--
-- `sweepStartedAt` is the server epoch, the stamp a surface can render as a time of
-- day, and it is deliberately NOT scanStartedAt: a resume carries that one back to
-- the original capture window (restoreResumePoint), which is the right lower bound
-- for the export's consent floor and the wrong answer to "the scan in front of you
-- started when" — it would open a resumed crawl already a quarter of an hour old.
-- `sweepStartedFrame` is the same instant on the monotonic frame clock, and it is
-- what the elapsed reading is taken from, so a client that publishes no server time
-- still gets a duration. Both are set in StartScan's commit block and read only
-- while a sweep is in flight.
local sweepStartedAt = nil
local sweepStartedFrame = nil
-- Manual `/bbb scan` prints progress and every refusal; the automatic trigger
-- prints ONLY a stored completion (owner request 2026-08-02, reversing the
-- fully-silent automatic path of 2026-07-21). The reasoning behind that reversal:
-- a capture that actually saved rows is the one line the player asked for, and it
-- happens at most once or twice per auction-house visit, while a REFUSAL repeats
-- on every visit for as long as the closed axis stays closed — so refusals and
-- errors stay manual-only. reportStoreOutcome owns the split.
local scanIsManual = false
-- Paged-crawl state (nil unless a paged sweep is active). Fields:
--   region, page (0-based), seen (raw rows across visited pages),
--   rows (accumulated protocol tuples), lastQueryAt (GetTime of our last query),
--   yieldUntil (GetTime we resume after a foreign query), restartRequested,
--   parked (stepped aside for the player; no list-update is ours until we query
--     again — restartRequested used to imply this, but a sweep that keeps its
--     captured rows does not restart, so the two are tracked separately),
--   pageEvents (per-page readiness-event counter for the force fallback),
--   recheckScheduled (single-chain guard: a page-recheck timer is pending),
--   recheckSeq (which chain owns that guard; a stale timer must not free a guard
--     a newer chain armed),
--   responsePending (our page query has gone out and no list-update of ours has
--     been consumed yet — the browse frame still holds the PREVIOUS page),
--   restarts (restart-from-page-0 count, bounded by SCAN_MAX_RESTARTS),
--   pagesSeen / listingsTotal (completeness signal carried into the export;
--     listingsTotal is the last READABLE total, never a fabricated 0),
--   totalMoved (the advertised total changed during this sweep, so the pages we
--     stitched together no longer describe one listing — see recordListingTotal),
--   preFrame / frameChecks (the correlation snapshot for the page query currently
--     outstanding: what the browse frame read like the instant we asked, and how
--     many times we have re-read it since — see frameFingerprint and armPreFrame),
--   frameTaken (this crawl released a page's correlation guard against a frame that
--     STILL matched its pre-query snapshot, once frameChecks ran out — so whatever it
--     read next rests on evidence the guard was actively contradicting. Set where the
--     budget is spent rather than where the page lands, because that is the moment the
--     evidence was overridden; see SCAN_FRAME_RECHECKS and walkedWholeListing, which
--     refuses BOTH derived answers to a sweep carrying it),
--   forced (at least one page was banked with its readiness budget spent, so the
--     extract pass skipped whatever the client had not resolved on it while `seen`
--     still counted the whole batch — the paged twin of the getAll lane's
--     work.force, and read at the same place: the finish. With frameTaken above it is
--     PROOF the sweep has a gap rather than evidence of drift, so the two veto the
--     retention answer as well as the wire label — unlike totalMoved and stitched — and
--     both are carried in the resume checkpoint; see walkedWholeListing),
--   midPageChecks (how many uncorrelated list-updates have landed while THIS page
--     was under extraction, bounded by the same frameRechecks budget frameChecks
--     is; a SECOND counter deliberately, because the wait for a page's answer and
--     the reading of it are consecutive halves of one round trip and a shared
--     budget lets the first half spend what the second needs — see
--     OnPagedListUpdate's mid-traversal branch),
--   resumed (this crawl was hydrated from a checkpoint an earlier auction-house
--     visit parked, so its early pages were read minutes ago; reported through
--     GetScanProgress and reset by a restart, which discards exactly those pages),
--   resumes (how many times the checkpoint behind this crawl has already been
--     resumed, carried so a later park re-saves with the incremented count and the
--     chain stays bounded by SCAN_MAX_RESUMES),
--   resumedPagesSeen (how many pages this crawl was ALREADY holding when it was
--     hydrated, so "did this visit read anything" is a delta rather than a test on
--     an accumulator that no longer starts empty — see finishPagedSweep),
--   resumedRows (the same baseline for the row array, so the outcome record can say
--     how many rows THIS visit read as well as how many the export carries; both
--     are reset together by a restart, which discards exactly the pages they
--     describe),
--   stitched (this crawl's pages were read either side of a gap the market was free
--     to move across, so however completely they cover the listing they are not ONE
--     snapshot of it — see sweptWholeListing).
local pagedCrawl = nil
-- Set true only for the brief span of our OWN QueryAuctionItems calls so the
-- foreign-query hook can tell the player's queries from ours.
local selfQueryInFlight = false
local scannerHookInstalled = false
-- Single-chain guard for the getAll readiness watchdog (see
-- scheduleGetAllReadinessRecheck). The paged crawl hangs its equivalent on
-- crawl.recheckScheduled; a getAll sweep has no per-crawl table, so the flag lives
-- here. Declared with the other module state because StartScan and
-- OnAuctionHouseClosed both clear it and are defined ABOVE the scheduler — a local
-- declared next to that function would leave those two assigning a stray global.
local getAllRecheckScheduled = false
-- Automatic-start retry state (the AH opened while the query throttle was busy, so
-- no scan is in flight yet). `autoStartPending` is true while a scheduleStartRetry
-- chain is live; `autoStartRetryYieldUntil` is a GetTime deadline armed by a foreign
-- query seen DURING that window (the player took the slot) so the retry steps aside
-- before its FIRST query instead of racing the just-freed throttle. Distinct from
-- pagedCrawl.yieldUntil, which exists only once a scan is actually running.
local autoStartPending = false
local autoStartRetryYieldUntil = 0
-- The pending start's half of the owed-turn rule (pagedCrawl.turnOwed is the paged
-- half). Same boundary, same failure: a periodic addon query landing exactly at
-- autoStartRetryYieldUntil, before the retry callback runs, would otherwise reopen
-- the expired window every time and spend SCAN_MAX_START_RETRIES attempts without our
-- first query ever leaving. Cleared in selfQuery, where a query of ours actually
-- goes out, and by a PLAYER deferral — the debt is owed against another machine,
-- never against somebody reading the frame.
local autoStartTurnOwed = false
-- How many times the crawl has stepped aside for the player during the CURRENT
-- auction-house visit. Reset on open/close and by an explicit /bbb scan.
local visitYields = 0
-- Whether this visit has already spent its whole-market download bid. ONE bid per
-- visit: the crawl asks at the moment its sprint is spent, and whatever the answer
-- was — the download landed, it never came, the client would not sanction one, the
-- player's preference is off — it does not ask again. Reset wherever visitYields is:
-- both ends of a visit, and an explicit /bbb scan, which is the player asking for
-- this visit's budgets over again.
local downloadSpent = false
-- RAW LISTINGS THIS VISIT HAS READ, and the LATCH that says its sprint is over.
--
-- Both are file-locals reset at each end of a visit, beside `downloadSpent`, because
-- that is the lifetime they have. They lived on the CRAWL until 2026-08-18 and it made
-- the sprint per-SWEEP by accident: any second crawl in one visit (a `/bbb scan` after
-- an interrupted download, and until it was removed an automatic conversion of the
-- interrupted traversal) got a second six-hundred-row allowance of floor-free
-- querying — 1,200 rows in one visit, against a courtesy bound the whole sprint is
-- justified by, and flatly contradicting this file's own "a visit gets its fast
-- opening once".
--
-- The reset sites were audited when the fields moved onto the crawl; the CONSTRUCTION
-- sites were not, and a field a constructor forgets is invisible to a grep for that
-- field. A budget whose lifetime is the visit lives at the scope of the visit.
--
-- `visitRowsRead` is also what GetScanProgress publishes as `visitSeen`, so the panel's
-- "N listings this visit" survives the crawl being retired for a download rather than
-- dropping back to zero at the landing.
local visitRowsRead = 0
local visitSprintDone = false
-- The frame-clock instant this visit's sprint opened, or nil before the sweep that
-- owns it commits. The visit's third per-visit counter, on the same lifetime as the
-- two above and reset beside them; see SCAN_SPRINT_MAX_SECONDS for what it bounds and
-- why the row allowance could not.
--
-- ANCHORED AT StartScan's COMMIT (2026-08-22), with sprintTick's own lazy planting
-- kept as the fallback for a visit that somehow reaches a tick without one. It used to
-- be planted ONLY by sprintTick, whose call sites are all inside or downstream of
-- pagedTick — so a crawl advancing through the empty-batch recheck chain never planted
-- it, and `isSprinting`'s `visitSprintStartedAt or now` reading made the UNSET state
-- read as "the window just started". A twenty-second timeout that only ever armed on
-- the paths that did not need it. The whole argument is at the planting site.
local visitSprintStartedAt = nil
-- Whether this refusal EPISODE has already told the player the client would not take
-- our query. /bbb scan is a command a frustrated player repeats, and the sentence is
-- true every time — which is how a correct message becomes noise. Reset by any query
-- that actually goes out (pagedTick) and by a gate found open (StartScan), i.e. at
-- exactly the moments an episode ends. Session-scoped rather than visit-scoped
-- deliberately: the client's allowance is not reset by walking away from the
-- auctioneer, so neither is the fact that we already said so.
local throttleNoticeGiven = false
-- How many AUCTION_ITEM_LIST_UPDATE events have reached OUR OWN frame this session.
-- A monotonic counter, never reset, read as a difference: pagedTick records it beside
-- each query it issues, and the response watchdog compares. Queries accepted with the
-- count unmoved is the one shape that says the event is being delivered somewhere we
-- are not — see listingContended.
local listUpdatesSeen = 0
-- Our own event frame, and the OnUpdate watcher the sprint arms. Both created lazily
-- and UNNAMED: CreateFrame publishes a named frame as a global, and neither of these
-- is a surface anything outside this file may reach for.
local listUpdateFrame = nil
local sprintReadyFrame = nil

-- Take the sprint's OnUpdate watcher down. Defined HERE, above every teardown that
-- has to call it (abandonScan, the finishers, the auction-house close), and kept
-- separate from the arming half for exactly that reason. Idempotent: a frame with no
-- script installed is the state this leaves behind.
local function disarmSprintReadyEdge()
    if sprintReadyFrame and sprintReadyFrame.SetScript then
        sprintReadyFrame:SetScript("OnUpdate", nil)
    end
end
-- The frame-clock instant the sprint's clock was SUSPENDED by a step-aside, or nil
-- when the crawl is not parked for one. The fourth per-visit counter, reset beside the
-- three above; see noteSprintPark for why a park may not be charged to a window that
-- measures sprinting.
local sprintParkedAt = nil
-- The frame-clock instant the CURRENT step-aside episode began, or nil when no
-- episode is open. An episode begins at the interruption that spends a unit of
-- visitYields — the one landing outside an open yield window — and ends when the
-- window it opened is finally allowed to expire. Foreign queries in between extend
-- that window, and SCAN_MAX_YIELD_DEFERRAL bounds the extension measured from HERE
-- rather than from the latest of them, which is the whole difference between an
-- episode that ends and one that does not. Cleared wherever visitYields is reset,
-- and in abandonScan, so an episode can never span two auction-house visits.
local yieldEpisodeStart = nil
-- The (numBatch, numTotal) the browse frame held at the instant we issued a getAll.
-- AUCTION_ITEM_LIST_UPDATE carries no correlation token and the client re-fires it
-- for status changes and late item resolution, so a frame that still reads EXACTLY
-- as it did before we asked is not our download — it is the player's previous
-- (possibly filtered) browse, and consuming it would upload a filtered search as a
-- full-market snapshot. nil while no getAll is outstanding, and never armed on an
-- empty pre-query frame (0 rows correlates nothing).
local getAllPreBatch, getAllPreTotal = nil, nil
-- How many list-updates the snapshot above has REFUSED as not ours. Its own counter,
-- not scanEventCount, and for the reason the paged lane spells out for midPageChecks
-- (see OnPagedListUpdate): the wait for a download's answer and the reading of that
-- answer are consecutive halves of one round trip, and scanEventCount is documented
-- as the budget for the second half alone ("how many AUCTION_ITEM_LIST_UPDATE events
-- to wait for full row resolution", SCAN_MAX_EVENTS). Charging the first half to it
-- meant a leftover browse frame the client kept re-firing over spent the readiness
-- budget of a download that had not arrived yet: when ours finally landed, `force`
-- was already set, the probe stopped waiting on unresolved rows and the extract pass
-- dropped every one of them — the visit's single sanctioned getAll allowance spent on
-- a slice. Each half now gets the whole SCAN_MAX_EVENTS budget, because each measures
-- a different failure and neither is evidence for the other. Reset with
-- scanEventCount in StartScan's commit block.
local getAllFrameChecks = 0
-- Which of OUR paged queries the shared listing frame currently holds the answer
-- to, or nil when we do not know (nobody has answered us yet, or someone else's
-- query filled it). The legacy browse API publishes no correlation token, so this
-- is the only way to tell "the page we just asked for" from "the page still
-- sitting there while the server works".
local framePage = nil
-- The widest page THIS SWEEP has actually been handed, kept where the guard that needs
-- it can still read it after the crawl that measured it is gone.
--
-- `crawl.pageBatchSeen` is the same measurement and stays where it is — the crawl's own
-- oversized-frame refusal reads it, and the resume checkpoint carries it between visits.
-- This is a SECOND copy for one reason: the download lane's page-size invariant ("a
-- frame no wider than ONE PAGE is never the whole-market download") outlives the crawl,
-- because the retirement destroys the crawl the instant a download is identified and the
-- traversal that follows still consumes frames. A bound read off `pagedCrawl` was
-- therefore scoped by the LIFETIME of an object rather than by the property it protects,
-- which is how an invariant its own comment calls the one market-data rule this file
-- rests on stopped applying at exactly the moment the file stops holding a crawl.
--
-- Reset by StartScan's commit block, so a sweep measures its own client. Until it
-- measures anything the bound is `pageRowLimit()` alone, which is what it always was.
local lastPageBatchSeen = nil
-- Whether an auction house is open in front of the player, tracked from the two
-- events this file already handles: true after AUCTION_HOUSE_SHOW, false after
-- AUCTION_HOUSE_CLOSED, and NIL until the client has told us either — three states,
-- not two, because "we have not seen an auction house yet" is not the same claim as
-- "you are not at one" and only the latter may refuse a command. Needed because
-- CanSendAuctionQuery reports the query THROTTLE, not proximity: 15 minutes after
-- the last full download it happily says "yes, take a getAll" to a player standing
-- in a field, and that getAll answers nothing while spending the allowance the next
-- real visit needed.
local ahOpen = nil
-- WHICH auction house is open, as far as the client will say: "neutral", "faction",
-- or nil for "cannot tell". Read at AUCTION_HOUSE_SHOW (readAuctionHouseKind) and
-- cleared at the close, so it describes exactly the visit in front of the player.
local auctionHouseKind = nil
-- Row tables the getAll traversal allocated before a mid-traversal list-update
-- discarded it. A restart re-reads the SAME frame from row 1, so slot k is simply
-- overwritten with slot k's fresh values; without the pool a 40,000-row sweep
-- orphans ~5.5 MB of five-element tables on EVERY invalidation, and the readiness
-- storm the budget permits can repeat that up to SCAN_MAX_EVENTS times. Only the
-- table objects are reused — every value in them is re-read from the client.
-- getAll only: the paged path hands its per-page row tables to crawl.rows by
-- REFERENCE (finishScan), so recycling those would rewrite rows already banked.
local getAllRowPool = nil
-- How far the readiness probe got before a stall, so the bounded recheck chain can
-- resume instead of re-walking the prefix. Only valid for a re-entry from that
-- chain against an unchanged frame: a REAL list-update means the client rebuilt
-- the listing, and a row that answered hasAllInfo == true under the old one proves
-- nothing about the new one. Shape: {generation, numBatch, numTotal, resumeAt}.
local readinessResume = nil
-- True only while scheduleGetAllReadinessRecheck's own chain is re-entering
-- OnAuctionListUpdate. That handler cannot otherwise tell our bounded re-read from
-- the client's own event, and the two must not be trusted equally.
local inReadinessRecheck = false
-- Set once the client tells us the legacy auction script is deprecated on this
-- realm; never cleared, so one such answer costs at most one sweep per session.
local auctionScriptDeprecated = false
-- The adaptive pacing governor's current multiplier, in
-- [SCAN_PACE_MIN_SCALE, 1]. Scales the tier the player chose, never replaces it:
-- 1 means "the tier's own budgets, unmodified", which is the value it holds for
-- the whole sweep on any client that publishes no readable framerate. Sampled once
-- per work turn and once per paged tick, and reset to 1 by StartScan so one bad
-- visit cannot permanently throttle the next. Declared with the other module state
-- because StartScan and SetScanPace both reset it and the second is defined above
-- the first.
-- The frame-clock instant the pacing governor was last sampled from a page query, so
-- the sprint can hold it to about one reading a second (see pagedTick). Reset with the
-- governor itself in StartScan's commit block.
local lastPaceSampleAt = nil
local paceScale = 1
-- The frame rate this client was managing BEFORE the current sweep took any of it,
-- or nil when it could not be read. Sampled once, in StartScan, so it is the only
-- reading in this file the sweep itself cannot have influenced — which is what makes
-- "am I costing this player frames" answerable at all (see SCAN_PACE_DROP_RATIO).
-- Nil leaves the governor on the absolute thresholds alone.
local paceBaseline = nil
-- The parked paged crawl waiting to be picked up again, or nil. SESSION-SCOPED and
-- deliberately IN MEMORY: it survives AUCTION_HOUSE_CLOSED → AUCTION_HOUSE_SHOW,
-- which is the gap it exists to bridge, and nothing else.
--
-- Not persisted, for three reasons that all point the same way. WoW flushes
-- SavedVariables only on /reload, logout and quit, so a checkpoint written to disk
-- would be invisible to the very session it is meant to serve. Persisting up to
-- SCAN_MAX_ROWS rows a SECOND time would double the scan lane's share of the file —
-- its compiled cost, its constant-table draw and its bytes, the budgets the header at
-- the top of this file and Collectors.lua's block are sized against — for a value only
-- this session can use. And the DATA is not at risk in any case: OnAuctionHouseClosed banks what the
-- crawl holds through StoreExport before it parks, so a /reload or a logout costs the
-- cursor, never the rows.
--
-- Shape (see saveResumePoint): key, gameVersion, collectionGeneration, page, seen,
-- rows, uniqueIds, uniqueCount, pagesSeen, listingsTotal, totalMoved, pageBatchSeen,
-- frameTaken, forced, restarts, scanStartedAt, savedAt, resumes.
local resumePoint = nil

-- The verdict of the sweep that just ENDED, or nil. SESSION-SCOPED, in memory, and
-- never persisted: it is a statement about the last few seconds, not about the
-- realm, so it has nothing to say to a later session and nothing to add to the
-- SavedVariables budget (eight scalars, no per-row state).
--
-- Shape (see GetLastScanOutcome): complete, resumable, parked, stored, reason,
-- rows, banked, seen, pages, manual.
local lastOutcome = nil

-- What the RETIREMENT wrote when a landed download destroyed the crawl that bid for it
-- (OnAuctionListUpdate), or nil. The crawl's rows are stored and its cursor parked
-- before the download's traversal begins, so every way that traversal can end without
-- storing anything of its own has to say so from THIS record: the endings used to
-- write the zero-read verdict and "nothing was saved" over a six-hundred-row envelope
-- (settleOnRetiredCrawl). Written at the retirement, consumed by that settle, and
-- cleared by StartScan's commit and abandonScan so no later sweep can inherit it.
--
-- Shape: stored, reason (StoreExport's refusal enum, nil when nothing was written),
-- rows, banked, seen, pages, parked, uniqueCount, and priceMap (the crawl's prices,
-- which price a traversal that stops short of the market: finishGetAllScan).
local retiredCrawl = nil

-- ── What the last auction-house VISIT did, written where a diagnosis can reach it ──
--
-- `lastOutcome` above is session-scoped and in memory, which is right for a sentence
-- a surface renders while the player is standing there and wrong for the question
-- this record answers: what happened at the auctioneer, read HOURS later off the
-- SavedVariables file by somebody who was not there. The 2026-08-18 field failure
-- took a whole diagnosis wave and a live client to narrow, because the only durable
-- trace a visit left was the export it did or did not write — and the two visits
-- that mattered wrote nothing at all. In particular nothing anywhere could answer
-- "does a getAll on this realm EVER come back", because no code path had ever waited
-- long enough to find out and no code path recorded that it had stopped waiting.
--
-- ONE record, fixed shape, twenty-one scalars, REPLACED each visit — never a log. It
-- lives under `db.global.scanner`, a section the desktop's SavedVariables parser does
-- not read (savedvars.rs takes realms/exports/characters/itemNames and ignores every
-- other `global` sibling), so it is a local diagnostic and not a wire change.
--
-- Written IN MEMORY as the visit progresses rather than assembled at the end, for
-- the reason the field failure demonstrates: the visits worth diagnosing are the ones
-- the player cut short, and a /reload mid-visit flushes whatever the record holds at
-- that instant. A record that was only complete at the end would be empty exactly
-- when it is needed.
local visitRecord = nil

-- The visit record, or nil where it cannot be reached. `db.global` is unreadable on a
-- client whose SavedVariables were hand-edited into a scalar, and this is a
-- diagnostic: it may never be the thing that stops a scan.
local function visitLog()
    return visitRecord
end

-- Begin a visit's record. Called once per auction-house visit, from the event that
-- opens one, before any scan is started — so a visit that never gets as far as a
-- query still leaves a record saying so.
local function beginVisitRecord()
    visitRecord = nil
    local scanner = BBB.GlobalTable and BBB:GlobalTable("scanner")
    if type(scanner) ~= "table" then return end
    local record = {
        visitStartedAt = BBB:ServerNow(),
        ahClosedAt = nil,
        key = nil,
        listingsTotal = nil,
        sprintPages = nil,
        sprintRows = nil,
        sprintDoneAt = nil,
        getAllIssuedAt = nil,
        getAllFirstEventAt = nil,
        getAllLandedAt = nil,
        getAllEndedAt = nil,
        getAllBatch = nil,
        getAllTotal = nil,
        getAllOutcome = nil,
        -- A whole-market frame that arrived AFTER this visit stopped waiting for one,
        -- and how much market it was holding. Their own fields rather than a value of
        -- `getAllOutcome`, because the two are different facts and the record has to be
        -- able to carry both: how the wait ended is what says whether the download comes
        -- back on this realm at all, and `getAllLateAt - getAllIssuedAt` is the only
        -- measurement that can size SCAN_GETALL_WAIT against it (#292).
        getAllLateAt = nil,
        getAllLateBatch = nil,
        pagesSeen = 0,
        rowsBanked = 0,
        -- What the crawl was ALREADY holding when this visit picked its cursor up, so
        -- the two counters above stay cumulative (they match the export beside them)
        -- while a reader can still recover what THIS visit did. The visit ring is the
        -- reader that has to: its `seconds` is visit-local by construction, so pages
        -- and rows have to be too or the seconds-per-page it exists to measure is a
        -- ratio between two different visits. Zero on the download lane, which never
        -- resumes.
        resumedPagesSeen = 0,
        resumedRows = 0,
        stopReason = nil,
        parkedAtRetirement = nil,
        retirementStored = nil,
        retirementRefusedWhy = nil,
        addonVersion = BBB.version,
    }
    -- The market this visit is at, resolved once. Both halves are pcall'd at their
    -- own sites elsewhere in this file for the reason that applies here too: they
    -- read the client's realm/region APIs, which a broken client can raise from.
    local ok, key = pcall(function()
        local region = BBB:GetUploadRegionKey()
        if not region then return nil end
        return region .. "/" .. BBB:GetRealmKey()
    end)
    record.key = ok and key or nil
    scanner.lastVisit = record
    visitRecord = record
end

-- Record one field of the visit in flight, if there is one. A single writer so no
-- call site has to carry the nil check, and so the record can never gain a field the
-- shape above does not declare.
local function noteVisit(field, value)
    local record = visitLog()
    if record then record[field] = value end
end

-- ── A bounded ring of visits, beside the single record above ────────────────
--
-- `lastVisit` is REPLACED every visit, which is right for "what happened at this
-- auctioneer" and cannot answer any question about a DISTRIBUTION. Both pacing
-- tunables still waiting on field data are exactly that kind of question.
-- SCAN_VISIT_PAGE_BUDGET_SECONDS (#333) is a claim that 600 is "longer than any visit
-- measured in the field" — a percentile over `ahClosedAt - visitStartedAt`. The
-- sub-second inter-page floor (#332) turns on `pagesSeen / duration`, the realm's true
-- seconds-per-page. One surviving sample settles neither, and it is a BIASED one: the
-- record that reaches disk is the one written during the visit the player quit, which
-- is the wrong tail of both distributions.
--
-- TWENTY entries of three scalars, appended at the close. Sixty numbers against the
-- Lua 5.1 constant-table ceiling this file's header measures at 262,143 — of which
-- 40,000 scan rows already spend 157,819 — i.e. about 0.02% of the budget, in a section
-- the desktop's SavedVariables parser does not read (savedvars.rs takes
-- realms/exports/characters/itemNames and ignores every other `global` sibling). So
-- there is no wire change and nothing for the helper to coordinate with.
--
-- OLDEST FIRST OUT and a plain array, so a reader takes the entries in order and the
-- newest is simply the last. (Scoped in a block for the local ceiling the row-cap
-- block at the top of this file describes.)
local recordVisitSample
do
    local SCAN_VISIT_SAMPLES = 20

    recordVisitSample = function()
        local record = visitLog()
        if not record then return end
        local scanner = BBB.GlobalTable and BBB:GlobalTable("scanner")
        if type(scanner) ~= "table" then return end
        -- BOTH stamps or nothing. A duration derived from one of them is a fabricated
        -- number, and the whole value of this ring is that it can be counted.
        local startedAt = tonumber(record.visitStartedAt)
        local closedAt = tonumber(record.ahClosedAt)
        if not startedAt or not closedAt then return end
        local seconds = closedAt - startedAt
        -- The same non-finite rule the pruners keep: NaN compares false in both
        -- directions and would poison any later sort or percentile taken over this
        -- array, and a negative duration is a clock that went backwards rather than a
        -- visit.
        if seconds ~= seconds or seconds < 0 or seconds == math.huge then return end
        local ring = scanner.visits
        if type(ring) ~= "table" then
            ring = {}
            scanner.visits = ring
        end
        -- VISIT-LOCAL, against the same restored baselines lastOutcome.banked uses.
        -- The record's own pagesSeen/rowsBanked are cumulative across resumes — they
        -- match the export — while `seconds` above is this visit's alone, so sampling
        -- the pair raw divided one visit's pages by another visit's clock: a resume
        -- that walked 2 pages in 8 s on top of a predecessor's 13 read as 0.53 s/page
        -- against a true 4, and every such sample pushed the #332 sub-second-floor
        -- percentile toward "this realm is fast" — less polite on precisely the
        -- megarealms the checkpoint exists for.
        ring[#ring + 1] = {
            seconds = seconds,
            pages = math.max(0, (tonumber(record.pagesSeen) or 0)
                - (tonumber(record.resumedPagesSeen) or 0)),
            rows = math.max(0, (tonumber(record.rowsBanked) or 0)
                - (tonumber(record.resumedRows) or 0)),
        }
        -- Trimmed in ONE pass rather than by repeated table.remove(ring, 1): a
        -- hand-edited SavedVariables file can hand back an array of any length, and the
        -- shift-per-drop form is quadratic in exactly that case.
        if #ring > SCAN_VISIT_SAMPLES then
            local trimmed = {}
            for i = #ring - SCAN_VISIT_SAMPLES + 1, #ring do
                trimmed[#trimmed + 1] = ring[i]
            end
            scanner.visits = trimmed
        end
    end
end

-- The verdict of a sweep that ended holding NOTHING — no rows read, no export, no
-- cursor. The two finishers build their own records out of numbers they have; every
-- OTHER way a sweep can end is this one record, and it was spelled out by hand at
-- each site that remembered to. The sites that did not remember are why this is a
-- function: StartScan's commit block clears the record when a sweep begins, so a
-- settle that writes nothing leaves GetLastScanOutcome() answering nil, and the
-- auction-house panel then renders its PRE-SCAN idle sentence — "no scan yet this
-- visit" over a sweep the player watched start and die (AuctionTab's refreshProgress
-- falls through to refreshIdle when outcomeText() is nil).
--
-- Written only where a sweep was actually in flight. `manual` is read from the
-- sweep's own flag rather than passed, so the two chat-silent automatic arms record
-- the same verdict the manual ones do.
--
-- `stopReason` is PASSED and goes to the VISIT RECORD, not to `lastOutcome` — there is
-- no export on any of these paths for it to ride on. It is the half of the diagnostic
-- that was missing: the record exists so a visit that ended badly leaves a durable
-- trace, and the settles that hold nothing are precisely the endings a reader of the
-- file cannot otherwise tell apart. Named per SITE out of the closed vocabulary listed
-- at finishPagedSweep.
local function recordEmptyOutcome(stopReason)
    noteVisit("stopReason", stopReason)
    lastOutcome = {
        complete = false, resumable = false, parked = false,
        stored = false, reason = nil, rows = 0, banked = 0, seen = 0, pages = 0,
        manual = scanIsManual and true or false,
    }
end

-- The settle of a sweep a SWALLOWED ERROR killed, which is a different fact from the
-- one above and was being told as that one.
--
-- Every scheduled turn runs inside scheduleGuarded's pcall, so an error in one never
-- reaches the global handler and never reaches an error-catching addon: the only
-- account of it anybody gets is this settle. It wrote recordEmptyOutcome, and over a
-- crawl several pages deep that was two untruths rather than one — "no listings were
-- read" is a claim about the AUCTION HOUSE, and it is the claim the player reads.
-- Measured: a crawl carrying four listings across two pages reported rows = 0,
-- pages = 0 and rendered "scan stopped — no listings were read" on the panel.
--
-- `reason` is how the surfaces tell the two apart, and it is why this ending is worth
-- a record of its own rather than a truer set of counts. The field carried
-- StoreExport's refusal enum verbatim; it now carries "why this sweep ended badly",
-- which is the question every one of those values already answered. Core's
-- ScanOutcomeText MATCHES the enum rather than re-deriving it, so it renders the new
-- value where it renders the others — ahead of the counts, which is the whole point:
-- a sweep that died owes the player the failure, not an inventory.
--
-- FORWARD-DECLARED because the guard that calls it (scheduleGuarded) is defined
-- hundreds of lines above settleUnwrittenRows, which is the thing that makes the rows
-- survive. The definition sits beside that function; see it for the mechanism.
local salvageFailedSweep

-- Hot-loop escape: processScanWork resolves math.floor TWICE per emitted row, so a
-- 40,000-row sweep walked the global table ~80,000 times for one constant.
local floor = math.floor

-- Unique-item bookkeeping for the completion report, maintained INCREMENTALLY on
-- whichever table actually banks the row: `work` for a getAll (its rows ARE the
-- export) and `crawl` for a paged sweep (per-page work tables cannot see a
-- crawl-wide set, and the row cap is applied where pages are accumulated).
--
-- Never a pass over the finished set at report time: extraction is budgeted at
-- SCAN_ROWS_PER_TICK / SCAN_WORK_BUDGET_MS precisely so a large sweep cannot
-- monopolize one frame, and a single O(n) walk of 40,000 rows at the finish would
-- reintroduce exactly the hitch those budgets exist to prevent. One table lookup
-- per banked row, inside the turn budget that is already being spent on it.
local function noteUniqueItem(holder, itemId)
    local seen = holder.uniqueIds
    if not seen then
        seen = {}
        holder.uniqueIds = seen
    end
    if not seen[itemId] then
        seen[itemId] = true
        holder.uniqueCount = (holder.uniqueCount or 0) + 1
    end
end

-- Clamp timeLeft into the protocol's 1..4 band (GetAuctionItemTimeLeft returns
-- 1..4, Short..VeryLong). An unexpected/nil/out-of-range value maps to 1 (the
-- lowest valid bucket) rather than emitting a 0 the ingest service rejects.
local function clampTimeLeft(v)
    v = tonumber(v) or 1
    if v < 1 then return 1 elseif v > 4 then return 4 else return v end
end

-- ── The client globals this file used to call BARE ──────────────────────────
--
-- Constants.lua ships BBB.ClientCall / BBB.ClientCallAll for exactly this class of
-- read — feature-detect the TYPE, then pcall, and answer "the client cannot say"
-- rather than raising — and this file already routes SortAuctionSetSort and
-- GetAuctionItemLink through it. Four names were the exception: GetTime,
-- GetNumAuctionItems, CanSendAuctionQuery and C_Timer. A PRESENCE check does not
-- cover them, because the shape that actually happens on a live install is a
-- co-resident addon HOOKING one of them, and a hook is a function: it passes every
-- `if _G.X then` probe and then raises. Measured over a driven session, that raise
-- escaped an ordinary auction-house visit and `/bbb scan` — the one handler
-- AceConsole does not wrap, so it reaches the player as a red Lua error naming this
-- addon rather than as the refusal this file writes everywhere else.
--
-- The readers are file-local rather than methods: they are this file's containment
-- of ITS callers, and nothing outside asks these questions.

-- (finiteNumber is readableClock's alone, so the two are scoped in a block for the
-- local ceiling the row-cap block at the top of this file describes.)
local readableClock
do
    -- A number this file can pace, compare or store, or nil. NaN and both infinities are
    -- refused with the absent and the wrong-typed: a NaN compares false in BOTH
    -- directions, so a gate keyed on `now - then` never opens and the sweep sits there.
    local function finiteNumber(v)
        v = tonumber(v)
        if type(v) ~= "number" or v ~= v or v == math.huge or v == -math.huge then
            return nil
        end
        return v
    end

    -- The frame clock, or nil when this client will not answer one. PROBED at each call
    -- rather than latched: an addon that clobbers GetTime part-way through a session and
    -- one that puts it back are both things that happen, and a latch would keep the first
    -- answer for the rest of the login.
    readableClock = function()
        return finiteNumber(BBB.ClientCall(_G.GetTime))
            or finiteNumber(BBB.ClientCall(_G.time))
    end
end

-- Monotonic seconds for crawl pacing. GetTime (frame clock) is preferred; fall
-- back to the coarse wall clock, then 0 so tests without either still run.
--
-- ALWAYS A FINITE NUMBER, and that is the deliberate half of the decision: two dozen
-- callers do arithmetic on this, so answering nil would MOVE the raise rather than
-- remove it. The other half is that 0 is not a clock — every pacing gate keyed on
-- `now - then` reads 0 forever and the sweep stalls in silence, which is precisely the
-- failure this file's fail-visible rule forbids. So the two sweep entry points ask
-- `readableClock()` BEFORE starting a visit and refuse it visibly instead; past that
-- door a clock that disappears mid-crawl degrades the PACING and the watchdogs end the
-- visit, which is the same recovery every other unanswerable client read gets here.
local function nowSeconds()
    return readableClock() or 0
end

-- The browse frame's (batch, total) pair, or nil twice when the client will not
-- answer. The TUPLE form, because the second return is load-bearing: every caller
-- distinguishes "the client published no total" (nil) from a number, and
-- recordListingTotal's whole contract is that a nil is UNREADABLE and not zero. The
-- raw returns are passed through unconverted for the same reason — the callers each
-- apply their own rule to them, and coercing here would make two of those rules
-- unreachable.
local function auctionItemCounts(which)
    local ok, batch, total = BBB.ClientCallAll(_G.GetNumAuctionItems, which or "list")
    if not ok then return nil, nil end
    return batch, total
end

-- The client's own query throttle: `canQuery, canGetAll` as booleans, or nil when the
-- client would not answer at all. Those are DIFFERENT facts and this file already
-- keeps them apart in its sentences — a shut gate clears on its own and says "wait a
-- few seconds", while a gate that raised is a clobbered client and says "try /reload"
-- — so the reader answers a third value rather than folding a raise into "shut".
local function auctionQueryGate()
    local ok, canQuery, canGetAll = BBB.ClientCallAll(_G.CanSendAuctionQuery)
    if not ok then return nil end
    return canQuery and true or false, canGetAll and true or false
end

-- Server epoch comes from the shared BBB:ServerNow() (Constants.lua): the SAME
-- clock StoreExport stamps into scannedAt and the desktop compares against the
-- consent floor, nil rather than 0 when the client publishes none. scanStartedAt
-- MUST use it, NOT the GetTime frame clock nowSeconds() uses for pacing.

-- Every SCAN_* tunable in this file comes through BBB.StoredBound or BBB.StoredBudget
-- (Constants.lua, which loads first in every TOC). The rule and its reasoning live
-- there once; what this file adds is the CLASSIFICATION at each site, which the two
-- names now carry — a bound falls back to its shipped default, a count of a
-- consumable falls back to 0, and the direction is decided by the comparison the
-- value feeds. paceMinScale and paceDropRatio keep their own readers because they
-- clamp into a range as well.
--
-- This was a file-local `tunable(value, fallback)` until the fallback argument was
-- shown to be the wrong shape for the decision it encodes. Three reads here are
-- budgets — SCAN_MAX_USER_YIELDS, SCAN_MAX_RESUMES and SCAN_MAX_RESTARTS, declaring
-- 3, 5 and 10 — and each used to spell a literal 0 beside that declaration, where it
-- read as a typo a later "cleanup" would arm. StoredBudget takes no such argument, so
-- no literal to correct survives and the three bounds cannot be silently opened.
-- (A fourth read was on that list, SCAN_RESPONSE_TIMEOUT, and did not belong: it is a
-- window, and the same change that split the readers reclassified it.)

-- The two hottest tunables, read the way every other tunable in this file and in
-- four sibling collectors is read: as a BOUND, with the shipped default behind it.
-- Known clients publish defaults at this file's load. An unresolved client
-- leaves the default unset until a reader asks for it after identity settles.
-- AppData.lua — desktop-written, executed as ordinary addon Lua — is last in every
-- TOC that carries it, so a later assignment survives that default. A non-numeric
-- one raises "attempt to compare number with string" at the comparison sites below,
-- inside scheduleGuarded's pcall, which answers by discarding the visit's whole
-- sweep — silently, once per visit, for as long as the value stands.
-- BlackMarket.lua, OwnedAuctions.lua, Inventory.lua and Gold.lua each state the same
-- rule over their own cap; this file was applying it at three sites of fourteen.
--
-- The subject above is TUNABLES. The checkpoint guards (saveResumePoint,
-- restoreResumePoint) read tunables through the shared readers like everything else
-- here — SCAN_RESUME_MAX_AGE, SCAN_MAX_RESUMES and SCAN_RESUME_MAX_SPAN all do. What
-- does NOT come through them is the checkpoint's own RECORD FIELDS (point.savedAt,
-- point.scanStartedAt, point.page): `tonumber(x)` with no fallback at all, so an
-- unreadable one refuses the cursor outright, which is the fail-closed reading every
-- clock and identity read in this file gets. Substituting a default there would
-- restore a cursor on the strength of a value nobody could read.
--
-- PREFIXED, unlike the four helpers below it: processScanWork holds a local `maxRows`
-- that is the pace governor's per-TURN row budget, an entirely different number, and
-- a file-local of that name would be shadowed there — silently, since the shadowed
-- call site raises inside the same swallowing pcall this rule exists to keep out of.
local function scanMaxRows()
    return BBB.StoredBound(BBB.SCAN_MAX_ROWS, defaultScanMaxRows())
end

-- The LIST-UPDATE budget alone: the paged crawl's per-page event counter and the
-- download's readiness and refusal counters. The four budgets split out of it (#179)
-- are read inline at their own sites as `BBB.StoredBound(BBB.SCAN_MAX_<X>, 40)`, so a
-- join of declarations against reads can see every one of them.
local function scanMaxEvents()
    return BBB.StoredBound(BBB.SCAN_MAX_EVENTS, 40)
end

-- ── The scan-fresh in-game price source ─────────────────────────────────────
--
-- What the player's own last BANKED sweep observed, so the tooltip and the bag
-- total can price this realm the instant the sweep finishes rather than after the
-- round trip that ends in a /reload (owner directive 2026-09-01). Delivery is the
-- other source and supersedes this one per item whenever it is the newer reading;
-- Bridge.lua owns that arbitration, because both surfaces read through it and a
-- rule kept in two places is a rule two surfaces can disagree about.
--
-- FILE-LOCAL, for the reason Bridge.lua's `priceIndex` is: BBB is the table
-- AceAddon registers under this addon's name, so a public field here answers
-- `LibStub("AceAddon-3.0"):GetAddon("BootyBayBroker").scanPrices` to every addon in
-- the client — a whole realm's readings, past the window check, from four lines in
-- someone else's OnEnable. Held as upvalues the accessors close over, the choke
-- below is the only path BY CONSTRUCTION. test_locales's SCAN_SNAPSHOT_INTERNALS
-- guard is the second, textual half of the same rule: no shipped file but this one
-- may so much as NAME these — nor `priceMap`, which is the same data one step
-- earlier, hanging off the sweep in flight.
--
-- THE MAP DESCRIBES THE ENVELOPE, always. It is adopted only where StoreExport
-- actually wrote, rebuilt from the persisted envelope at OnEnable, and cleared with
-- `db.global.exports` by a market revocation — so "what is on disk" and "what the
-- tooltip prices from" cannot drift apart. A sweep the keep-better guard refused
-- put nothing on disk and therefore changes nothing here.
--
-- THE SNAPSHOT OWNS ITS MAP OUTRIGHT — `installScanPrices` COPIES rather than
-- storing the caller's table, and that is the invariant the rest of this comment
-- rests on. The crawl's own `priceMap` keeps living after adoption: the resume
-- checkpoint carries it by reference (as it carries `uniqueIds`), the next visit
-- hydrates a crawl from it, and `finishScan`'s banking loop then writes into it on
-- every page — before, and independently of, any StoreExport of its own. Sharing
-- that table made those writes land in the LIVE snapshot, so a resumed visit's rows
-- were rendered under the PREVIOUS envelope's stamp and window while the envelope
-- itself had not changed and the cross-check below could see nothing wrong.
-- Measured: a two-page visit, park, resume, one more page → `ScanPriceFor(3) = 30`
-- against an envelope holding two rows. The row array needs no such copy: the
-- envelope holds a FLATTENED copy of it (StoreExport's `auctionsFlat`), while this
-- MAP is the very table a rendering surface would read. `uniqueIds` may still be
-- shared because nothing outside the sweep ever reads it.
local scanPriceMap = nil   -- itemId -> the lowest unit buyout the sweep banked (OUR copy)
local scanPriceKey = nil   -- the fail-closed identity key the envelope was written under
local scanPriceAt = nil    -- the envelope's OWN scannedAt, never the adoption's clock
-- The envelope TABLE the map was built beside, held by reference and compared with
-- `rawequal` in the choke. The stamp equality beside it is second-granular
-- (`scannedAt` is `BBB:ServerNow()`), so a same-second replacement of the envelope
-- by a writer that does not adopt would pass it; identity of the table itself
-- cannot be forged by a value. `StoreExport` is a public method, so "no shipped
-- caller does that today" is a fact about today rather than a property.
local scanPriceEnvelope = nil

-- Cached only on SUCCESS, exactly as Bridge.currentBucket caches its own pool
-- check: a temporarily unresolved region may become readable later, while a real
-- scanning session pays the capability check once rather than once per hover.
local scanPricePoolEligible = false

-- The widest window this source will honour whatever the tunable says. A CEILING
-- rather than a readability rule — StoredBound owns readability and returns a
-- readable value verbatim, which is what makes an explicit `0` a kill switch — so
-- the two live in different places on purpose. Seven days is the desktop's own
-- sanity bound on a delivered chunk's stamp (CLAUDE.md § Price delivery: a payload
-- stamped >7 d past the host clock writes no chunk), so both lanes refuse an absurd
-- horizon at the same distance.
--
-- DERIVED from `BBB.PriceWindowMaxSeconds()` since the delivered lane grew a horizon
-- of its own, and read at CALL time rather than captured here: Constants.lua declares
-- the distance and owns the hard maximum a replaced `AppData.lua` cannot lift, and
-- that file loads AFTER this one, so a load-time copy would miss a lowering. This
-- file-local is the fallback for a build whose Constants.lua did not publish the
-- accessor — the same feature-detection every other cross-file read here uses — AND
-- this lane's own ceiling: the published horizon carries the desktop's one-hour
-- clock-skew allowance on top of seven days, which is a property of a delivered
-- stamp, not of a sweep this client banked itself. So the scan window follows the
-- published value DOWN and never above seven days.
-- (Scoped in a block with scanPriceWindowMax, its one reader, for the local ceiling
-- the row-cap block at the top of this file describes.)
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

-- The identity key the snapshot was written under, memoized on SUCCESS — the same
-- pattern, for the same reason, that `Bridge.primeDataKey`/`dataKey` apply to the
-- delivered lane's key. Recomputing it per read cost four fail-closed identity
-- accessors and a fresh string concatenation on every priced slot: measured at 121
-- identity calls for one 20-slot bag walk, against the delivered lane's 1.
--
-- A settled session mints this once. It is refused (and therefore recomputed) while
-- identity is still settling, which is the population that can still change — and it
-- is CLEARED wherever the snapshot is, so it can never outlive the key it describes.
local scanKeyMemo = nil

-- One item's lowest unit buyout, into a map the caller owns.
--
-- Held to the same contract the export row is: a positive number, because the
-- extract already drops sub-1c-per-unit stacks (see processScanWork) and a zero or
-- negative here could only come from a value the extract never produces.
-- The renderer's plausibility ceiling, mirrored. Bridge's MAX_COPPER is a
-- file-local there (10^12, an order of magnitude past the per-character gold cap),
-- and a figure above it is one every surface REFUSES at draw time — so admitting
-- one here builds a snapshot that reports an active source while rendering
-- nothing, the exact "window open, nothing drawable" contradiction the empty-map
-- refusal in installScanPrices exists to prevent. The reachable shape is a corrupt
-- or hand-edited envelope whose only buyout is 1e300 (or math.huge, which passes
-- both the NaN and the sign tests below). The pairing is pinned cell-for-cell by
-- test_scan_prices, so the two constants cannot drift apart silently.
-- (The ceiling is recordScanPrice's alone, so the two are scoped in a block for the
-- local ceiling the row-cap block at the top of this file describes.)
local recordScanPrice
do
    local SCAN_PRICE_MAX_COPPER = 10 ^ 12

    recordScanPrice = function(prices, itemId, unitBuyout)
        if type(itemId) ~= "number" or itemId ~= itemId then return end
        if type(unitBuyout) ~= "number" or unitBuyout ~= unitBuyout then return end
        if unitBuyout <= 0 or unitBuyout > SCAN_PRICE_MAX_COPPER then return end
        local held = prices[itemId]
        if held == nil or unitBuyout < held then prices[itemId] = unitBuyout end
    end
end

-- Price bookkeeping for the sweep in flight, maintained INCREMENTALLY on whichever
-- table actually banks the row — `work` for a getAll (its rows ARE the export) and
-- `crawl` for a paged sweep — which is the same pair, and the same reason,
-- noteUniqueItem above states. Never a pass over the finished set: extraction is
-- budgeted at SCAN_ROWS_PER_TICK / SCAN_WORK_BUDGET_MS precisely so a large sweep
-- cannot monopolize a frame, and a single walk of 40,000 rows at the finish would
-- reintroduce the hitch those budgets exist to prevent. One table lookup and at
-- most one compare per banked row, inside the turn budget already being spent.
--
-- Never at HOVER time either, which is the other end of the same argument: a
-- tooltip on Retail re-dispatches several times a second, and the delivered lane's
-- own index exists so a hover is a lookup rather than a scan of anything.
local function noteScanPrice(holder, itemId, unitBuyout)
    local prices = holder.priceMap
    if not prices then
        prices = {}
        holder.priceMap = prices
    end
    recordScanPrice(prices, itemId, unitBuyout)
end

-- The key StoreExport writes an envelope under, or nil where it would refuse to
-- write one at all.
--
-- Deliberately the SAME accessors and the SAME refusal set, spelled here rather
-- than inferred from the key: the region half comes from the fail-closed
-- `GetUploadRegionKey` (never `GetRegionKey`, whose documented "US" display
-- fallback would let a client that cannot name its own region price itself — the
-- regression Bridge.dataKey's last arm exists to close), the realm must resolve,
-- and a Neutral Pandaren has no auction house to have read. Recomputed at every
-- read and compared against the snapshot's own key, so a faction switch, a realm
-- change or an identity that stopped resolving all close this source rather than
-- pricing one market with another market's readings.
--
-- MEMOIZED ON SUCCESS (see `scanKeyMemo`). The four accessors below are each a
-- pcall-wrapped client call, and this runs on every priced bag slot; the delivered
-- lane memoizes its own key for exactly that reason. A refusal is never cached —
-- it is the state that can still resolve.
local function scanExportKey()
    if scanKeyMemo then return scanKeyMemo end
    local region = BBB:GetUploadRegionKey()
    if not region then return nil end
    if not BBB:GetUploadRealmName() then return nil end
    local faction = BBB:GetFactionKey()
    if faction ~= "Alliance" and faction ~= "Horde" then return nil end
    scanKeyMemo = region .. "/" .. BBB:GetRealmKey()
    return scanKeyMemo
end

-- ── Snapshot listeners: the lanes that act when the scan-fresh snapshot moves ──
--
-- `BBB.OnScanSnapshotChanged` is Bags.lua's one method and stays the first call. The
-- listeners registered here are the lanes that need the envelope itself — the peer
-- share and the screen export (docs/superpowers/specs/2026-10-14-live-lanes.md) —
-- and they receive `(key, envelope)` when a sweep's snapshot is installed and `(nil)`
-- when it is withdrawn. Each runs under its own pcall: a listener that raises costs
-- its own call and never the sweep that banked.
local snapshotListeners = {}
function BBB:RegisterScanSnapshotListener(fn)
    if type(fn) ~= "function" then return false end
    snapshotListeners[#snapshotListeners + 1] = fn
    return true
end
local function notifyScanSnapshotChanged(key, envelope)
    if BBB.OnScanSnapshotChanged then pcall(BBB.OnScanSnapshotChanged, BBB) end
    for i = 1, #snapshotListeners do pcall(snapshotListeners[i], key, envelope) end
end

-- ── Export-stored listeners: the screen export's own seam ──
--
-- StoreExport hands these `(key, envelope)` each time it writes a sweep into the UPLOAD
-- store, and never for the standalone store the helper does not read; the two withdrawals
-- (ResetScanIdentity, retractSessionExports) hand them `(nil)`. The screen export
-- (ScreenExport.lua) cannot ride the snapshot seam above: that installs a snapshot only
-- where a sweep priced something, and says `(nil)` after a store that priced nothing, so
-- an envelope written by a sweep with no priced row was never drawn. Each runs under its
-- own pcall, after the write.
local exportStoredListeners = {}
function BBB:RegisterExportStoredListener(fn)
    if type(fn) ~= "function" then return false end
    exportStoredListeners[#exportStoredListeners + 1] = fn
    return true
end

-- Forget this source's session identity: the key memo and the pool memo. Both hold a
-- reading of the WoW Forever RULESET — the key's region half carries the `HC-` prefix
-- and the pool memo caches a `HasPricePool` success answered from it — so a ruleset
-- reading that changes after they were minted would keep the snapshot pricing the
-- market the session first read. Published for Core's `ResetRulesetIdentity`, the one
-- caller; both refill on the next read, and the snapshot then closes itself if the key
-- it was written under is not the key the client now reports.
function BBB:ResetScanIdentity()
    scanKeyMemo = nil
    scanPricePoolEligible = false
    notifyScanSnapshotChanged(nil)
    for i = 1, #exportStoredListeners do pcall(exportStoredListeners[i], nil) end
end

-- Install a snapshot built from `map`, under the envelope `key` names.
--
-- THE MAP IS COPIED, never stored. `map` is the sweep's own `priceMap`, which the
-- resume checkpoint carries by reference and the NEXT visit's banking loop writes
-- into on every page — so storing it made the live snapshot grow rows that had
-- reached no envelope, under the previous envelope's stamp and window, invisibly to
-- the cross-check below. The copy is one pass bounded by the map's own size (at most
-- one entry per distinct item in an already row-capped export), taken once per
-- successful store rather than per row read — the same trade StoreExport's
-- flattening makes for the row array.
--
-- Refusing leaves NO snapshot rather than the previous one, and the direction is
-- the point: this runs only where an envelope was just written, so the incumbent it
-- would preserve has already been replaced on disk. An empty map is refused for the
-- same reason it is refused at rebuild — a snapshot that can price nothing is
-- indistinguishable from no snapshot at every accessor, and admitting one would
-- make "the window is open" and "there is something to draw" two different facts
-- for the surfaces to disagree about.
local function installScanPrices(map, key, envelope)
    scanPriceMap, scanPriceKey, scanPriceAt, scanPriceEnvelope = nil, nil, nil, nil
    if type(map) ~= "table" or next(map) == nil then return end
    if type(key) ~= "string" or type(envelope) ~= "table" then return end
    local owned = {}
    for itemId, unitBuyout in pairs(map) do owned[itemId] = unitBuyout end
    scanPriceMap, scanPriceKey, scanPriceAt = owned, key, envelope.scannedAt
    scanPriceEnvelope = envelope
end

-- ── The STANDALONE store: the player's own prices, never an upload ─────────
--
-- `db.global.localScanPrices`, one envelope per market key, written by StoreExport in
-- place of the upload export when the install runs without the desktop app
-- (`BBB:IsStandalone`, owner 2026-09-29). It exists so a standalone sweep can price the
-- player's own tooltips, bag line and menus through this file's scan-fresh source while
-- the store the helper reads — `exports`, in either shape — receives NOTHING: no rows, no
-- sweep record, nothing a helper installed later could find and upload.
--
-- THE HELPER NEVER SELECTS IT. Its account reader (savedvars.rs `parse_global_cursor`)
-- matches `db.global` keys by name — exports, characters, bmah, workflowReceipts,
-- realms, itemNames, locations, workflowSupport, the policy floor — and skips every
-- other sibling unparsed (`_ => value.skip_value()`), which is where this one falls.
--
-- A SUMMARY, NEVER ROWS. An envelope is the sweep's identity, its stamp, how many
-- listings it banked and `priceSummaryPacked` — the itemId -> lowest unit buyout pairs
-- the scan-fresh source reads, in the packed chunk strings the export's own summary
-- uses (one constant-table slot a chunk) — and none of the listing tuples the upload
-- needs. So the store holds exactly what the in-game price surfaces read and nothing
-- the wire could carry, at a few constants an envelope.
--
-- Bounded at LOCAL_SCAN_KEEP envelopes (StoreExport, oldest first, never the one just
-- written), cleared by a market revocation beside the exports (Core:ApplyCollectionPolicy),
-- and kept when a helper later connects: its rows are the player's own readings and
-- keep pricing under their windows, until a newer sweep for the same market supersedes
-- them (rebuildScanPrices reads the newer of the two stores).
local LOCAL_SCAN_STORE = "localScanPrices"

-- One store of db.global by name, the exports when none is named. Raw so the caller's
-- pcall contains a `db.global` that raises (see currentEnvelope).
local function readExports(store)
    return BBB.db.global[store or "exports"]
end

-- ── The scan-export row store: three shapes on read, two on write ───────────
--
-- An export envelope holds its listings, in the order the sweep banked them, over the
-- positional tuple [itemId, quantity, unitBuyout, minBid, timeLeft], in one of three
-- containers. StoreExport writes the first two; the readers further down are the one
-- place any reader in this file decodes any of them.
--
--   * PACKED (svSchema 3): `auctionsPacked`, an array of chunk strings of
--     EXPORT_PACK_ROWS rows each (the last holds 1..that many), a row being five
--     non-negative decimal integers joined by `,` and rows joined by `;` —
--     "2589,5,12000,11000,3;4306,1,500,400,2" — beside `rowCount`, the listings in the
--     envelope (so a count never walks the text), `packRows`, the chunk size it was
--     cut at, and `rowsDigest`, the tamper tripwire the helper recomputes (rule d1, at
--     the packed writer below). Written whenever the helper advertises a parser that
--     reads it (`BBB:HelperMaxSvSchema() >= BBB.SCAN_SV_SCHEMA_PACKED`).
--   * FLAT (svSchema 2): `auctionsFlat`, a flat array of N*5 integers where
--     auctionsFlat[5*(i-1)+k] is cell k of listing i. Written for a helper that never
--     advertised the packed reader, byte for byte what every build since svSchema 2 wrote.
--   * NESTED: `auctions`, the array of 5-tuples an older addon wrote, still on disk after
--     an upgrade until the next scan overwrites it. Only ever read.
--
-- WHY PACKED, and why only for a helper that reads it: the row-budget header at the top
-- of this file. A chunk string is ONE constant-table slot however many rows and prices
-- it holds, where a flat row spends a slot per distinct number; and a helper that
-- predates the shape skips a packed envelope whole (its MAX_SUPPORTED_SV_SCHEMA is 2),
-- so writing one past it would cost the upload instead of protecting the file.
--
-- The desktop parser (desktop/src-tauri/src/savedvars.rs) reads the same three shapes
-- and builds the same wire rows from each, so nothing on the upload changes with them.
local EXPORT_ROW_STRIDE = 5

-- The COMPACT PRICE SUMMARY: itemId -> lowest per-unit buyout over every row the sweep
-- banked. It is the only thing the in-game surfaces need, and it collapses a 40,000-row
-- market to ~1,300 pairs, so the login rebuild reads a small map instead of walking the
-- whole row array — a cheaper read of the same file, nothing more. The raw rows stay
-- beside it for the desktop upload, which is what they are for. It is stored beside flat
-- rows as the `priceSummary` map and beside packed rows as `priceSummaryPacked`, chunk
-- strings of `id:unit` pairs (the packed writer below); the helper reads neither.
--
-- Admission here is deliberately LOOSER than `recordScanPrice`'s: a positive number is
-- kept, and the read choke applies the NaN and copper-ceiling bounds when the summary
-- is consumed, exactly as it applies them to a row — the summary is a value off disk
-- like any other and the bounds belong at the one read gate, not at every writer.
--
-- `map`, WHEN THE SWEEP HANDS ONE, IS THE SUMMARY: its own map, built incrementally as
-- it banked the rows (noteScanPrice on the legacy lanes, bankRow on the replicate lane)
-- — the same figures the walk below derives, without a second pass over the rows inside
-- the store's one timer turn (measured at 1.2 ms for 40,000 rows on the LuaJIT
-- interpreter and 2.1 ms on PUC, against a 2 ms turn budget). The one difference is a
-- replicate the row cap cut short: its map also prices the listings past the cap, because
-- its rows are a prefix in the client's order and a prefix minimum is not an item's
-- cheapest (ReplicateScan's bankRow). COPIED, never shared: the
-- sweep's map outlives the store (a resume checkpoint carries it into the next visit's
-- crawl, whose banking loop writes into it), and an envelope holding it would change
-- under the rows it describes.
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

-- Flatten the nested row array StoreExport is handed into the flat array it stores. Each
-- row is a five-cell numeric tuple the two producers build (Scanner's getAll/paged
-- extract and ReplicateScan's row builder); a cell that is somehow absent or non-numeric
-- is written as 0 rather than left nil, because a hole would desync the stride
-- `#auctionsFlat` is read by — and no shipped producer emits one.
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
-- Two sizes, file-locals of this block for the local ceiling the row-cap block at the
-- top of this file describes, and never published on BBB: a ceiling on the namespace is
-- one AppData.lua can raise (the rule MAX_WORKFLOW_RECEIPT_ROWS follows), and these two
-- decide what the file holds.
--
--   EXPORT_PACK_ROWS  — rows a chunk. 1,000 keeps the export three orders of magnitude
--                       under the constant ceiling even at the four-sweep aggregate (480
--                       row chunks), makes a chunk ~26 KB (2.5% of the helper's 1 MiB
--                       string bound, and a line a person can still open), and caps what
--                       one corrupt chunk costs at 1,000 rows of a sweep.
--   EXPORT_PACK_PAIRS — `id:unit` pairs a summary chunk: at most 10 chunks at 20,000 items.
--
-- EVERY CELL IS AN EXACT DECIMAL INTEGER. Rows whose cells all fit a signed 32-bit
-- integer use `%d`; wider rows use `%.0f`. PUC 5.1's `%d` casts through a `long`,
-- 32 bits on Windows builds, so it must never see a value above 2147483647.
-- `tostring` is %.14g on PUC 5.1 and LuaJIT and rounds the sixteenth digit
-- (Bridge.lua's note on the collection generation). `%.0f` spells an integral
-- double exactly up to 2^53 on every build, including Forever copper past 2^31.
--
-- THE PER-CELL RULE mirrors flattenExportRows, held to the grammar the readers parse
-- (non-negative decimal integers, no sign): a cell that is not a number is 0, as the
-- flat writer's is, and so is NaN, which has no digits to spell; a negative number is 0
-- and a fraction is floored. A value past 2^53, or an infinity, is spelled as what it
-- is, and every reader then drops that one row as unrepresentable — the helper by its
-- 16-digit grammar, this file by its price bounds — which is what an overflow already
-- is on the wire (a representability drop, never a hole). No shipped producer emits
-- any of these: the extracts refuse malformed cells before a row is banked.
--
-- THE ROWS DIGEST, rule `d1` (docs/superpowers/specs/2026-09-25-scan-tamper-detection.md,
-- "Scan digest"). A packed envelope carries `rowsDigest`, a dual-modulus fold of its
-- chunk strings and its identity header, which the helper recomputes over what it
-- decoded: a mismatch means the file was edited outside the game, and that envelope is
-- not uploaded. It is a TRIPWIRE for a hand-edited file, not a signature — anyone who
-- can edit the file can recompute it, and the server's tamper rules are the boundary.
-- The fold is Bridge.lua's workflowPlanIdentity construction, so both halves stay below
-- 2^31 and every intermediate is exact in a double on the PUC 5.1 client. Only the
-- packed shape carries one: the flat shape is what an old helper reads, and no helper
-- that reads flat checks a digest.
local exportPackingOpen, newExportPacker, packExportEnvelope, packSummaryPairs
do
    local EXPORT_PACK_ROWS = 1000
    local EXPORT_PACK_PAIRS = 2000
    local format, floor, concat, byte = string.format, math.floor, table.concat, string.byte
    local valueType = type
    local ROW_FORMAT = "%.0f,%.0f,%.0f,%.0f,%.0f"
    local INTEGER_ROW_FORMAT = "%d,%d,%d,%d,%d"
    local PAIR_FORMAT = "%.0f:%.0f"

    local function cell(v)
        if valueType(v) ~= "number" or v ~= v or v <= 0 then return 0 end
        return floor(v)
    end

    -- Fold every byte of `text` into rule d1's state and answer the new state. Eight
    -- bytes a `string.byte` call into locals, as workflowPlanIdentity reads them: the
    -- same h1/h2 as one call per byte, at about half the cost (Bridge.lua measured it),
    -- and no table allocated per block.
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

    -- The header rule d1 folds after the chunks, spelled from the envelope's own fields:
    -- a string field as itself or "" when it is absent or not a string, a number `%.0f`
    -- (never `%d` or `tostring`, for the reasons the per-cell rule above gives), and
    -- `complete` as "1" or "0". A number field that is not a number is "" too; StoreExport
    -- never writes one, and the helper refuses such an envelope before any digest.
    local function headerText(envelope)
        local function text(v) return type(v) == "string" and v or "" end
        local function number(v) return type(v) == "number" and format("%.0f", v) or "" end
        return "|" .. text(envelope.region) .. "|" .. text(envelope.realm)
            .. "|" .. text(envelope.faction) .. "|" .. text(envelope.gameVersion)
            .. "|" .. text(envelope.scanType) .. "|" .. number(envelope.scannedAt)
            .. "|" .. (envelope.complete and "1" or "0") .. "|" .. number(envelope.rowCount)
    end

    -- THE GATE: does this install's helper read the packed shape? Asked by StoreExport at
    -- the write and by the replicate lane at the visit (through the seam); the two agree
    -- within a session because AppData.lua is sourced at load only. Feature-detected like
    -- every other cross-file read here, so a build missing either half writes the flat
    -- shape every helper reads.
    exportPackingOpen = function()
        local packedSchema = BBB.SCAN_SV_SCHEMA_PACKED
        if type(packedSchema) ~= "number" or type(BBB.HelperMaxSvSchema) ~= "function" then
            return false
        end
        return BBB:HelperMaxSvSchema() >= packedSchema
    end

    -- A packer formats each row as it is banked and closes a chunk every EXPORT_PACK_ROWS
    -- rows, so a lane that banks incrementally (the replicate lane) spends the packing
    -- inside the bounded turns it already runs and the store takes the finished chunks
    -- without a second pass. ONE SWEEP'S: nothing adds to it after `finish`, which is
    -- idempotent and hands over the very chunks the envelope then holds.
    --
    -- It folds each chunk into rule d1's state AS THE CHUNK CLOSES, so on the replicate
    -- lane the digest's cost lands in the same bounded turn that formats the chunk's last
    -- row rather than in the store's one call. A `;` is folded before every chunk after
    -- the first, which makes the state the fold of the chunks joined by `;` — the same
    -- bytes whatever the chunk size.
    newExportPacker = function()
        local chunks, pending, n, count = {}, {}, 0, 0
        local h1, h2 = 0, 0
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
        function packer:add(itemId, quantity, unitBuyout, minBid, timeLeft)
            itemId, quantity, unitBuyout, minBid, timeLeft = cell(itemId), cell(quantity),
                cell(unitBuyout), cell(minBid), cell(timeLeft)
            local rowFormat = ROW_FORMAT
            if itemId <= 2147483647 and quantity <= 2147483647 and unitBuyout <= 2147483647
                and minBid <= 2147483647 and timeLeft <= 2147483647
            then
                rowFormat = INTEGER_ROW_FORMAT
            end
            n = n + 1
            pending[n] = format(rowFormat, itemId, quantity, unitBuyout, minBid, timeLeft)
            count = count + 1
            if n == EXPORT_PACK_ROWS then close() end
        end
        function packer:count()
            return count
        end
        function packer:finish()
            if n > 0 then close() end
            return chunks, count
        end
        -- Rule d1's state over the chunks `finish` hands over (0, 0 for none). Read it
        -- after `finish`: before it, the pending rows are not folded yet.
        function packer:digestState()
            return h1, h2
        end
        -- The `rowsDigest` of an envelope holding this packer's chunks: the state above,
        -- carried on through `envelope`'s header. The packer's own state is not moved,
        -- so asking twice answers the same.
        function packer:digest(envelope)
            local d1, d2 = foldBytes(h1, h2, headerText(envelope))
            return format("d1:%.0f:%.0f", d1, d2)
        end
        return packer
    end

    -- The rows StoreExport was handed, packed in one pass: the legacy lanes' path (they
    -- bank no packer), and the fallback for a packer that does not mirror its rows. A row
    -- that is not a table is five zeros holding its place, as it is in the flat array.
    -- Answers the FINISHED packer, so the store reads its chunks and its digest from the
    -- one object.
    local function packRows(rows)
        local packer = newExportPacker()
        if type(rows) == "table" then
            for i = 1, #rows do
                local row = rows[i]
                if type(row) == "table" then
                    packer:add(row[1], row[2], row[3], row[4], row[5])
                else
                    packer:add(0, 0, 0, 0, 0)
                end
            end
        end
        packer:finish()
        return packer
    end

    -- buildPriceSummary's map as chunk strings of `id:unit` pairs, in whatever order
    -- `pairs` walks it (the decoder does not care). Only the positive integers the grammar
    -- can spell are written: the map admits any positive number, and the read choke
    -- would refuse the rest anyway.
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
    -- Published to the standalone write (StoreExport), which keeps this summary and
    -- nothing else: one packer for the pairs, so the store the helper never reads is in
    -- the very grammar rebuildScanPrices already decodes.
    packSummaryPairs = packSummary

    -- Give `envelope` the packed shape. A packer the lane handed in `stats.packer` is
    -- TAKEN — its chunks become the envelope's — but only when its count agrees with the
    -- rows it was meant to mirror. The rows are the source of truth (they drive the
    -- keep-better comparison and the report), so a packer that disagrees is a defect made
    -- visible by a test, and the rows are packed here rather than stored short.
    --
    -- The digest comes from the SAME packer whose chunks the envelope stores, so it
    -- describes exactly those bytes, and it is taken LAST: its header reads the
    -- envelope's identity fields, which StoreExport's constructor set before this call,
    -- and `rowCount`, set just above it.
    packExportEnvelope = function(envelope, rows, stats)
        local packer = stats and stats.packer
        local chunks, count
        if type(packer) == "table" and type(packer.finish) == "function"
            and type(packer.digest) == "function"
        then
            chunks, count = packer:finish()
        end
        if type(chunks) ~= "table" or count ~= #rows then
            packer = packRows(rows)
            chunks, count = packer:finish()
        end
        envelope.svSchema = BBB.SCAN_SV_SCHEMA_PACKED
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
-- How many listings an envelope holds, listing i, and every listing in order, over all
-- three shapes. TOTAL BY CONSTRUCTION on every disk shape, because every caller sits on
-- a paint, prune or login path an unwrapped throw would take down.
local exportRowCount, exportRowTuple, exportRows
do
    local floor, ceil, find, byte = math.floor, math.ceil, string.find, string.byte
    local SEMICOLON = byte(";")
    -- The widest chunk a reader accepts. The writer cuts EXPORT_PACK_ROWS; this bounds
    -- what a hand-edited `packRows` can make a positional read walk.
    local PACK_ROWS_READ_MAX = 100000
    -- Five decimal cells from `pos`, and the position after them. Anchored, so a row is
    -- read where it starts or not at all.
    local ROW_PATTERN = "^(%d+),(%d+),(%d+),(%d+),(%d+)()"

    -- The packed arm's geometry, or nil when it cannot be trusted: `packRows` an integer
    -- in 1..PACK_ROWS_READ_MAX and `rowCount` an integer in 0..#chunks * packRows. Every
    -- unknown — a string, a fraction, a negative or non-finite count, a count the chunks
    -- cannot hold — is "no readable row array", never a guess at one.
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

    -- The packed row at `pos` of `chunk`: the position after it, then its five cells — or
    -- the position after it alone when it is not five decimal cells. Rows are
    -- self-delimited, so a corrupt one costs itself and the walk resumes at the next `;`.
    local function packedRowAt(chunk, pos)
        local _, _, a, b, c, d, e, after = find(chunk, ROW_PATTERN, pos)
        if a and (after > #chunk or byte(chunk, after) == SEMICOLON) then
            return after + 1, tonumber(a), tonumber(b), tonumber(c), tonumber(d), tonumber(e)
        end
        local stop = find(chunk, ";", pos, true)
        return stop and stop + 1 or #chunk + 1
    end

    local function noRows() return nil end

    -- How many whole listings an export envelope holds, or nil when it carries no
    -- readable row array (a scalar, a missing field, a non-table envelope, a packed
    -- geometry out of contract). O(1) on EVERY shape — a paint path (GetLastScanRows) and
    -- every prune read it, and counting separators over 3 MB is ten milliseconds nobody
    -- should spend: the packed arm answers the stamped `rowCount`, flat is stride 5 with
    -- a trailing partial group truncated (a corrupt file, never a raise), nested is its
    -- length. A present-but-empty array answers 0, never nil, so GetLastScanRows keeps its
    -- "no export" vs "an export of zero rows" distinction.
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

    -- Listing i as its five positional cells, or nil where i is out of range or the row
    -- is unreadable: `auctionsFlat` addressed by stride, legacy `auctions[i]`, or — for a
    -- packed envelope — chunk ceil(i / packRows) scanned to its row (O(packRows)). No
    -- shipped reader takes a packed envelope by position (they walk it in order through
    -- `exportRows`); the arm is here so this accessor answers every shape truthfully
    -- rather than calling a readable packed row missing.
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
            local _, a, b, c, d, e = packedRowAt(chunk, pos)
            return a, b, c, d, e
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

    -- An iterator over every READABLE listing, in order, as its five cells, walking at most
    -- `limit` row positions (and never past the envelope's own count) — an unreadable row
    -- spends its position and yields nothing. The packed arm walks the chunks in order and
    -- allocates no table per row, ever: the only allocations are the capture strings,
    -- which the string table interns. Only the login rebuild's fallback walks a whole
    -- envelope, and only when its summary is unreadable.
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
                        -- CHUNK k BEGINS AT POSITION (k-1) * packRows + 1, whatever the
                        -- chunks before it yielded: one that was not a string, was empty
                        -- or held fewer rows than the geometry says still spends its
                        -- positions, so the limit can never reach a row past it.
                        local starts = (chunkIndex - 1) * per
                        if walked < starts then walked = starts end
                        chunk = chunks[chunkIndex]
                        if type(chunk) ~= "string" then chunk = "" end
                        pos = 1
                    else
                        walked = walked + 1
                        local nextPos, a, b, c, d, e = packedRowAt(chunk, pos)
                        pos = nextPos
                        if a then return a, b, c, d, e end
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

-- The envelope on disk for `key`, or nil.
--
-- TOTAL BY CONSTRUCTION, and the containment is not decoration: `db.global` is a
-- read that can RAISE. AceDB layers its defaults over whatever the saved file
-- holds, so an account whose `global` section is a hand-edited or partially
-- recovered scalar throws while that section is being EVALUATED — one call before
-- any value exists to type-check. This function is reached from the read choke
-- below, i.e. from a tooltip hook the client dispatches with script errors hidden
-- by default and from the bag line's own frame scripts. The same treatment
-- Tooltip.lua gives its preference read, for the same reason and on the same path.
--
-- `store` names the table: the upload exports when nil, LOCAL_SCAN_STORE for the
-- standalone summaries. Same containment for both — they live in the same section.
local function currentEnvelope(key, store)
    if type(key) ~= "string" or not BBB.db then return nil end
    local ok, exports = pcall(readExports, store)
    if not ok or type(exports) ~= "table" then return nil end
    local envelope = exports[key]
    if type(envelope) ~= "table" then return nil end
    return envelope
end

-- Take the sweep's map as the live source — ONLY where StoreExport actually wrote.
--
-- `stored` is StoreExport's own first return, so every refusal it makes lands here
-- as "change nothing": kept-better, an unresolvable identity, a clockless client.
-- The stamp is read back off the ENVELOPE rather than from a second ServerNow call,
-- so the snapshot's window is measured from the instant the file records, to the
-- second, however long the store path took.
--
-- From the store StoreExport wrote, which is the standalone one exactly when the
-- install runs without the desktop app — the same question, asked in the same call
-- chain, so the two cannot disagree about where the envelope went.
local function adoptScanPrices(holder, stored)
    if not stored then return end
    local key = scanExportKey()
    if not key then return end
    local store = BBB:IsStandalone() and LOCAL_SCAN_STORE or nil
    local envelope = currentEnvelope(key, store)
    installScanPrices(holder and holder.priceMap, key, envelope)
    notifyScanSnapshotChanged(scanPriceMap and key or nil, scanPriceMap and envelope or nil)
end

-- Set when the login rebuild refused because identity had not resolved yet, and
-- consumed by the FIRST read after that. See rebuildScanPrices.
local scanRebuildPending = false

-- Rebuild the snapshot from what is already on disk, ONCE, at OnEnable.
--
-- A /reload is the action the delivered lane asks a player to perform, and it is
-- also what makes an addon-exported sweep readable by the desktop — so a source
-- that evaporated on it would vanish at exactly the moment it is most used. The
-- export survives the reload; this is what puts the map back beside it.
--
-- The cost class is the loading screen's, beside Bridge:SettlePrices's own O(rows)
-- decode, and it is one pass over an array already bounded by SCAN_MAX_ROWS when it
-- was written. The cap is re-applied rather than trusted: this array comes off disk
-- like every other value here, and a hand-edited one is not bound by the writer.
--
-- `armRetry` ARMS A LAZY REBUILD, and only the login call passes it. `OnEnable` runs
-- at PLAYER_LOGIN, which is the first point identity CAN resolve but not the point it
-- always HAS: `Bridge.currentBucket` documents the same "temporarily unresolved
-- region" state and caches around it, and a Classic Pandaren has no faction until
-- they pick one. Without a retry this source stayed dead for the whole session on
-- exactly those clients while the delivered lane recovered on its next read — an
-- asymmetry the mirrored design does not intend.
--
-- IT IS ARMED UNTIL IDENTITY RESOLVES, not for one read, and the difference is what
-- makes it work: a single-shot flag is spent by whatever asks first, which on a real
-- client is a hover inside the same loading screen that has not finished resolving
-- the realm. So the flag clears when `scanExportKey` ANSWERS — whether or not an
-- envelope was there to rebuild from — and never re-arms after that. The cost while
-- it is up is one refused key computation per read, which is precisely the bill
-- `Bridge.dataKey` documents accepting for the identical window ("the refused client
-- is exactly the one whose identity may still resolve"), and the settled client —
-- every real one, seconds later — pays none of it.
local function rebuildScanPrices(armRetry)
    scanPriceMap, scanPriceKey, scanPriceAt, scanPriceEnvelope = nil, nil, nil, nil
    local key = scanExportKey()
    if not key then
        if armRetry then scanRebuildPending = true end
        return
    end
    scanRebuildPending = false
    -- THE NEWER OF THE TWO STORES. A standalone install's sweeps live in the local
    -- store, and an install the desktop app has since connected to keeps them there as
    -- the player's own readings while its new sweeps go to the export — so whichever
    -- reading of this market is newer is the one that prices it. On every other
    -- install the local store holds nothing for the key and this is the export, as it
    -- always was. Stamps through NormalizeStamp, the rule PruneExports orders these
    -- envelopes by, so a corrupt stamp sorts oldest rather than winning.
    local envelope = currentEnvelope(key)
    local held = currentEnvelope(key, LOCAL_SCAN_STORE)
    if held and (not envelope or BBB.NormalizeStamp(held, "scannedAt")
        > BBB.NormalizeStamp(envelope, "scannedAt")) then
        envelope = held
    end
    if not envelope then return end
    -- PREFER THE SUMMARY: ~1,300 pairs to read instead of 40,000 rows to walk, for the
    -- same figures. It is a value off disk like the rows, so it goes through the same
    -- `recordScanPrice` bounds — and if it yields NOTHING the map can hold (a hand-edited
    -- or corrupt summary), the rows below are still the sweep's own reading and are
    -- read instead, rather than a bad summary closing a source the rows could open.
    --
    -- THE PACKED SUMMARY FIRST, pair by pair (`id:unit`, `,`-separated, anchored like the
    -- row reader so a corrupt pair costs itself): 20,000 pairs are a few milliseconds on
    -- the loading screen, and the rows beside it — a whole market's worth of chunk text —
    -- are never decoded at all when it reads. A chunk that yields nothing is simply
    -- followed by the next one.
    --
    -- AN EMPTY SUMMARY IS AN ANSWER, not a corrupt one, on both shapes: the writer
    -- builds it from the sweep's own map, so it is empty only where the sweep priced
    -- nothing — every row bid-only, which the rows cannot price either, or a replicate
    -- read an edge cut short past the cap (ReplicateScan's `tailUnread`), whose rows are
    -- a slice of the market that must not be re-derived into slice minimums here.
    local packedSummary = envelope.priceSummaryPacked
    if type(packedSummary) == "table" then
        if next(packedSummary) == nil then return end
        local fromSummary = {}
        for i = 1, #packedSummary do
            local chunk = packedSummary[i]
            if type(chunk) == "string" then
                local pos, len = 1, #chunk
                while pos <= len do
                    local _, _, id, unit, after = chunk:find("^(%d+):(%d+)()", pos)
                    if id and (after > len or chunk:sub(after, after) == ",") then
                        recordScanPrice(fromSummary, tonumber(id), tonumber(unit))
                        pos = after + 1
                    else
                        local stop = chunk:find(",", pos, true)
                        pos = stop and stop + 1 or len + 1
                    end
                end
            end
        end
        installScanPrices(fromSummary, key, envelope)
        if scanPriceMap then return end
    end
    local summary = envelope.priceSummary
    if type(summary) == "table" then
        if next(summary) == nil then return end
        local fromSummary = {}
        for id, unit in pairs(summary) do recordScanPrice(fromSummary, id, unit) end
        installScanPrices(fromSummary, key, envelope)
        if scanPriceMap then return end
    end
    -- [ itemId, quantity, unitBuyout, minBid, timeLeft ] through the one iterator, so
    -- packed, flat and legacy nested rows decode identically and no row becomes a table;
    -- only itemId (cell 1) and the per-unit buyout (cell 3) price a tooltip. At most
    -- SCAN_MAX_ROWS row positions: the cap is re-applied rather than trusted.
    local prices = {}
    for itemId, _, unitBuyout in exportRows(envelope, scanMaxRows()) do
        recordScanPrice(prices, itemId, unitBuyout)
    end
    installScanPrices(prices, key, envelope)
end

-- THE ONE READ-ELIGIBILITY AND WINDOW CHOKE POINT for this source. Every accessor
-- below reaches the map through here, and Bridge's shared accessors reach it
-- through those — so the pool, identity and window checks belong at the resolution
-- and never at a surface.
--
-- It MIRRORS Bridge.currentBucket rather than sharing it, and the separation is
-- deliberate: that one answers about a file the desktop wrote under a window the
-- SERVER stamped, this one about a reading this device took under a window the
-- addon itself bounds. They fail closed on the same shapes for the same reasons,
-- and a change to either must be argued on its own lane's terms.
--
-- FAIL CLOSED ON EVERY UNKNOWN:
--   * no snapshot at all — nothing was banked, or a revocation cleared it;
--   * a client with no canonical price pool, which no shipped scan-capable client
--     is, and which is checked here anyway because a gate that must never widen
--     does not rest on a TOC listing;
--   * an identity that no longer matches the one the envelope was written under;
--   * a stamp out of contract, held to exactly `validExpiry`'s shape (a positive
--     SAFE integer). `1/0` is the value that matters: it compares fresher than
--     every clock for ever, i.e. a window with no end, written by anyone who can
--     edit the file;
--   * a stamp AHEAD of the clock, which a copied or clock-skewed SavedVariables
--     file produces. The window is measured forward from the reading, so admitting
--     one would hand a file writer a window of any length they chose;
--   * a clock at or below the epoch, or none at all — re-checked here rather than
--     delegated to ServerNow for the reason windowIsOpen re-checks it: this is a
--     gate standing between a file on disk and an in-game price, and a gate that
--     must never widen does not inherit its contract from a producer in another
--     file;
--   * an envelope that is not the SAME TABLE the map was built beside, or whose
--     stamp has moved;
--   * an envelope stamped with a collection generation that is READABLE and
--     DIFFERENT from the one in force — an account transition without a revocation;
--   * a window of zero or less, which is what an explicit `0` means, and one past
--     the ceiling below.
--
-- Returns the map, the reading's stamp and the instant the source stops answering.
-- The map never leaves the accessors below — value in, value out — which is the
-- half `priceIndex`'s own comment calls the invariant rather than the threat model.
local function openScanPrices()
    -- The login rebuild's deferred attempt. It clears itself the moment identity
    -- answers (see rebuildScanPrices), so this is a settling window rather than a
    -- poll — and a client whose identity never opens can never render anyway.
    if scanRebuildPending then rebuildScanPrices() end
    if not scanPriceMap then return nil end
    if not scanPricePoolEligible then
        if not BBB:HasPricePool() then return nil end
        scanPricePoolEligible = true
    end
    if scanExportKey() ~= scanPriceKey then return nil end
    -- THE ENVELOPE IS RE-ASKED FOR, on every read, and it must be the SAME TABLE
    -- this map was built beside, still carrying the same stamp. That is what turns
    -- "the map describes the envelope" from a property maintained by three call
    -- sites into one the reader verifies — and it is how a market revocation closes
    -- this source: it empties `db.global.exports` and the standalone store beside it
    -- (Core:ApplyCollectionPolicy), which no in-memory map can notice by itself, and
    -- the revocation also shuts the very step that would rebuild one. Eviction by
    -- PruneExports and a hand-edited file are closed by the same line, and it costs
    -- one table index per read.
    --
    -- BOTH HALVES, because each closes what the other cannot. The stamp is
    -- second-granular — `scannedAt` is `BBB:ServerNow()` — so a same-second
    -- replacement of the envelope by a writer that does not adopt passes it, and
    -- `BBB:StoreExport` is a public method rather than a private one. Table identity
    -- cannot be forged by any value a file can hold. The stamp check stays beside it
    -- because a MUTATION of the held table (`env.scannedAt = x`) keeps identity while
    -- destroying the description.
    --
    -- THE STANDALONE STORE IS ASKED SECOND, and only when the export is not the table
    -- the snapshot was built beside: a snapshot from a standalone sweep (or rebuilt
    -- from one) describes an envelope in LOCAL_SCAN_STORE, and the same identity rule
    -- holds it there. One more table index on that path and none on the export's.
    local envelope = currentEnvelope(scanPriceKey)
    if not rawequal(envelope, scanPriceEnvelope) then
        envelope = currentEnvelope(scanPriceKey, LOCAL_SCAN_STORE)
    end
    if not envelope then return nil end
    if not rawequal(envelope, scanPriceEnvelope) then return nil end
    local at = scanPriceAt
    if at ~= envelope.scannedAt then return nil end
    if type(at) ~= "number" or at <= 0 or at >= 2 ^ 53 or at ~= math.floor(at) then
        return nil
    end
    -- THE GENERATION, when both sides can state one. `StoreExport` stamps
    -- `collectionGeneration` on every envelope and `PruneExports` evicts by size and
    -- age alone, so an account transition that rotates the generation WITHOUT a
    -- revocation leaves the previous account's export on disk for the login rebuild
    -- to adopt. The rows never leave the device and are this device's own reading, so
    -- no consent lane is crossed — but S1 calls the envelope generation-bound and the
    -- read is where that half is enforced.
    --
    -- BOTH READABLE AND UNEQUAL, deliberately, and this is the one arm here that does
    -- NOT fail closed on an unknown. A missing generation is the ordinary shape of
    -- every envelope written before the field existed and of every client whose
    -- policy has not resolved yet; refusing those would close the source on the
    -- relic population the rebuild exists to serve. Inequality is the only state that
    -- is evidence of anything.
    local stamped = envelope.collectionGeneration
    if stamped ~= nil then
        local current = BBB:CollectionGeneration()
        if current ~= nil and current ~= stamped then return nil end
    end
    local now = BBB:ServerNow()
    -- NaN GETS ITS OWN CLAUSE, because it is the one clock value every later
    -- comparison here silently admits: this choke's window arms are REFUSAL-form
    -- (`at > now`, `now - at >= window`), and every comparison against a NaN is
    -- false, so a NaN clock opened the source FOR EVER where the delivered choke's
    -- admission-form `now < expiresAt` refuses it structurally. BBB:ServerNow
    -- normalizes NaN away itself (usableClock), so this defends the same state the
    -- re-checked clock exists for: a co-resident addon replacing the namespace
    -- field — a gate that must never widen does not inherit its contract.
    if type(now) ~= "number" or now ~= now or now <= 0 then return nil end
    if at > now then return nil end
    -- THE WINDOW IS READ FIRST, on every edition, because its zero is the escape hatch
    -- this source promises (see SCAN_PRICE_WINDOW_SECONDS): an explicit value of zero
    -- or less switches the source off wherever it runs. The Forever arm below used to
    -- answer before this read, so the hatch did nothing on the one edition whose local
    -- source never expires. An unreadable value is the shipped default, never a zero.
    local window = BBB.StoredBound(BBB.SCAN_PRICE_WINDOW_SECONDS, 3 * 60 * 60)
    if type(window) ~= "number" or window ~= window or window <= 0 then return nil end
    -- Forever is a companion-fed live lane. Its own completed snapshot remains a
    -- source until a newer scan replaces it, consent/generation/identity closes it,
    -- or the clock becomes unusable — whatever positive window is set. Require both the
    -- live flavor and the envelope provenance so a copied Classic export cannot acquire
    -- open-ended treatment.
    local continuous = false
    if envelope.gameVersion == "forever" and type(BBB.GetGameVersion) == "function" then
        local ok, version = pcall(BBB.GetGameVersion, BBB)
        continuous = ok and version == "forever"
    end
    if continuous then return scanPriceMap, at, nil, true, true end
    -- AND A CEILING, which StoredBound cannot supply: its job is READABILITY, and a
    -- finite readable value is returned verbatim by contract (that is what makes an
    -- explicit `0` a kill). `AppData.lua` is desktop-written, executed as ordinary
    -- addon Lua and last in every TOC that carries it, so a replaced one can assign
    -- `BBB.SCAN_PRICE_WINDOW_SECONDS = 1e12` and make this source permanent. Every
    -- STAMP in this lane is already bounded for exactly that reason (`validExpiry`'s
    -- `< 2^53`, and the arm above); the window is the other half of the same product.
    -- Seven days is the desktop's own sanity bound on a delivered chunk's stamp, so
    -- the two lanes refuse an absurd horizon at the same distance.
    local ceiling = scanPriceWindowMax()
    if window > ceiling then window = ceiling end
    if now - at >= window then return nil end
    return scanPriceMap, at, at + window, true, false
end

-- The lowest unit buyout this device's own last banked sweep observed for `itemId`,
-- plus that sweep's stamp and the instant this source stops answering — or nil when
-- no source is open.
--
-- THE STAMPS COME BACK WHETHER OR NOT THIS ITEM IS IN THE SWEEP, which is what
-- separates "no reading" from "this item was not listed" without a second
-- resolution — the same distinction, for the same reason, that GetPriceRow's
-- trailing returns draw on the delivered lane. A partial sweep of a large realm is
-- the ordinary case, so that distinction is not an edge.
function BBB:ScanPriceFor(itemId)
    local prices, at, endsAt, open, continuous = openScanPrices()
    if not prices then return nil end
    local value = prices[itemId]
    if type(value) ~= "number" then return nil, at, endsAt, open, continuous end
    return value, at, endsAt, open, continuous
end

-- When this source stops answering (epoch seconds), or nil when none is open.
-- Through the same choke as the figures, so it can never describe a window the
-- accessors have already closed.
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

-- The one read the guild and group share makes of this source (PeerPrices.lua, live
-- lanes § 3): a COPY of the open snapshot's map, its stamp, the key it was written
-- under and the game version its envelope names. With no open snapshot it answers the
-- key alone, because an asker holds none and still has to name its market. A COPY so
-- the snapshot itself never leaves this file, and only through the choke, so nothing
-- is offered that this client's own surfaces would refuse to draw. `stampOnly` skips
-- the copy for a caller that only needs to know whether there is something to offer.
function BBB:ScanSnapshotForPeers(stampOnly)
    local key = scanExportKey()
    local prices, at = openScanPrices()
    if not prices or not key or key ~= scanPriceKey or type(scanPriceEnvelope) ~= "table" then
        return nil, nil, key, nil
    end
    local version = scanPriceEnvelope.gameVersion
    if type(version) ~= "string" then return nil, nil, key, nil end
    if stampOnly then return nil, at, key, version end
    local copy = {}
    for itemId, unitBuyout in pairs(prices) do copy[itemId] = unitBuyout end
    return copy, at, key, version
end

-- THE READERS BELOW ARE StoredBound, NOT StoredBudget, and the difference is the
-- DIRECTION an unreadable value fails in. Falling back to 0 is right for a BUDGET or
-- a COUNTER — spending none of a budget nobody can read is the cautious answer. It
-- INVERTS the meaning of a WINDOW, a FLOOR, a CEILING or a THRESHOLD: zero seconds of
-- politeness is not a shorter courtesy, it is none at all, and the fallback that was
-- supposed to be the safe one becomes the rudest behaviour the client will take.
--
-- Unreadable is a state the SHIPPED addon can be in, not a test-only one. The `X = X
-- or default` lines at the top of this file run at LOAD; `AppData.lua` loads LAST in
-- every TOC and can assign afterwards, and the addon registers with AceAddon, so any
-- other addon can reach this table by name at runtime and assign a string to any of
-- these. The reader is the only place that can decide what an unreadable value means.
--
-- An explicit 0 still resolves to 0 in every reader here: that is what a test (or a
-- knob) asking for "no spacing" means, and only the UNREADABLE case moves.
--
-- StoredBudget by that first rule, because each is a count of a consumable rather
-- than a bound: maxUserYields, SCAN_MAX_RESUMES and SCAN_MAX_RESTARTS. The
-- response TIMEOUT was on that list and did not belong there — the counter in that
-- mechanism is EARLY_WAKE_RETRIES, a file-local, while SCAN_RESPONSE_TIMEOUT is the
-- span of real time it bounds. See responseTimeoutSeconds for what the mistake cost.

-- How many rows ONE page of the legacy auction house can hold. The client publishes
-- it and every legacy client has published 50, which is the fallback when it does
-- not. Read at CALL time like every other client value in this file: a constant taken
-- at load would be read before Blizzard's own auction UI is loaded at all.
--
-- HERE, with the other call-time readers, rather than beside the download lane's
-- page-size invariant where it used to live: the pacing below divides a listing by it
-- to ask how many pages a crawl is facing, and that is the earliest reader.
local function pageRowLimit()
    return tonumber(_G.NUM_AUCTION_ITEMS_PER_PAGE) or 50
end

-- The polite floor the addon keeps on top of the client's own CanSendAuctionQuery
-- throttle (Blizzard's addon guidelines) — a floor pacing may raise and nothing may
-- lower.
local function intervalSeconds()
    return math.max(0, BBB.StoredBound(BBB.SCAN_PAGE_INTERVAL, 1.0))
end

-- How long an unbroken run of client-gate refusals may last before the sweep settles.
-- A WINDOW, so StoredBound: an unreadable value must not collapse the patience to
-- zero, which is the direction that reinstates the count-based give-up this replaced.
local function gatePatienceSeconds()
    return math.max(0, BBB.StoredBound(BBB.SCAN_GATE_PATIENCE_SECONDS, 600))
end

-- Ask the client to serve the browse list sorted by unit price before we query it.
--
-- Blizzard's own signature, expressed from the API rather than from any addon's use of
-- it: `SortAuctionSetSort(type, column, reverse)`, where `type` is the list name
-- ("list", "bidder", "owner"), `column` is a column identifier, and `reverse` is the
-- sort DIRECTION.
--
-- ALL THREE ARGUMENTS, and the third is the correction: on the legacy clients this file
-- runs on `reverse` is not optional, and omitting it leaves the call to interpret a nil
-- where it wants a boolean. `false` is ascending, which is the order a crawl wants —
-- cheapest per unit first — and it is the order the community's own idiom for this
-- column uses.
--
-- NO `SortAuctionApplySort`, deliberately. That function re-sorts the listing ALREADY
-- ON DISPLAY, which is the frame the player may be reading; what this call needs is for
-- the NEXT QueryAuctionItems to carry the criteria, which it does on its own. Applying
-- it as well would turn a pin into a visible re-sort of somebody else's screen, and the
-- live-client caveat under SCAN_PIN_SORT is already the narrower version of that worry.
--
-- Feature-detected and contained through ClientCall, exactly as every other optional
-- client API in this file is: a client without it (or one that raises from it) simply
-- keeps the server's default order, which is the behaviour this addon shipped with.
--
-- See SCAN_PIN_SORT for what this buys and for the live-client caveat that makes it
-- a knob.
local function pinListSort()
    if not BBB.SCAN_PIN_SORT then return end
    BBB.ClientCall(_G.SortAuctionSetSort, "list", "unitprice", false)
end

-- The visit's sprint allowance. A THRESHOLD, so StoredBound: an unreadable value
-- falls back to the shipped 600 rather than to a 0 that would delete the sprint,
-- which is the direction that reintroduces the field failure it exists for. An
-- explicit 0 still means "no sprint", which is what a test asking for the old
-- cadence means.
local function sprintRows()
    return math.max(0, BBB.StoredBound(BBB.SCAN_SPRINT_ROWS, 600))
end

-- The sprint's other allowance, in seconds. A THRESHOLD like the row one, so
-- StoredBound and the same direction on an unreadable value: falling back to 0 would
-- delete the sprint outright, which is the direction that reintroduces the field
-- failure it exists for. An explicit 0 still ends the sprint at its first tick.
local function sprintMaxSeconds()
    return math.max(0, BBB.StoredBound(BBB.SCAN_SPRINT_MAX_SECONDS, 20))
end

-- Is this VISIT still inside its sprint? `visitSprintDone` is the latch every exit
-- from the sprint sets — the allowance being spent, and the download bid that follows
-- it — so a visit that has already handed itself to the polite pace never goes back to
-- the fast one, however its counters then move or how many crawls it builds.
--
-- The crawl is still the argument, because "is this sweep sprinting" is only a question
-- about a sweep that exists: a nil crawl is a getAll traversal or an idle scanner, and
-- neither is sprinting.
-- BOTH allowances, and the time one LATCHES rather than merely answering false. The
-- latch is what makes a sprint that cannot query de-escalate at all: without it the
-- predicate would flip back the moment the clock was read differently, and every
-- exit from the sprint in this file is a latch for the same reason (see
-- visitSprintDone's declaration).
--
-- SPLIT IN TWO on 2026-08-19, and the split is the whole of the fix. One predicate
-- both ANSWERED the question and anchored the clock, and the readers of it are
-- documented read-only views: GetScanProgress, and waitingReason through
-- crawlPageInterval. AuctionTab polls both at 1 Hz for as long as the panel is shown,
-- so a surface could anchor the sprint at panel-refresh time rather than at the
-- crawl's first page — and, once the window was up, latch it done over a crawl that
-- had never taken a turn. A view may not end the thing it is viewing.
--
-- `isSprinting` is the ANSWER, pure, for every reader. `sprintTick` is the answer plus
-- the anchor and the latch, and it is reached only from the three sites that actually
-- pace the crawl: pagedTick's gate arm, pagedTick's governor sample, and
-- bidWholeMarketDownload. The two agree by construction — sprintTick's extra work is
-- exactly what isSprinting reads next time — so crawlPageInterval keeps its promise
-- that the gate, the reschedule and the readout cannot answer differently about one
-- crawl.
--
-- LATCHING is still what makes a sprint that cannot query de-escalate at all: without
-- it the predicate would flip back the moment the clock was read differently, and
-- every exit from the sprint in this file is a latch for the same reason (see
-- visitSprintDone's declaration). It is monotone, it happens at most once a visit, and
-- it only ever makes the addon politer — which is why it is safe to leave in a
-- function three sites share and wrong to leave in one every surface can reach.
--
-- The nil-anchor reading is the same in both: `now - now` is 0, so an explicit
-- SCAN_SPRINT_MAX_SECONDS of 0 answers false before the first tick as well as at it,
-- which is what "no sprint" means on this axis.
local function isSprinting(crawl)
    if not crawl or visitSprintDone then return false end
    if visitRowsRead >= sprintRows() then return false end
    local now = nowSeconds()
    return (now - (visitSprintStartedAt or now)) < sprintMaxSeconds()
end

local function sprintTick(crawl)
    if not crawl or visitSprintDone then return false end
    if visitRowsRead >= sprintRows() then return false end
    -- The FRAME clock, the same one the pacing gates and reschedules on. Anchored on
    -- the first TICK so the window measures time this visit spent sprinting rather
    -- than time the player spent standing at the auctioneer with the crawl parked.
    local now = nowSeconds()
    local startedAt = visitSprintStartedAt or now
    visitSprintStartedAt = startedAt
    if (now - startedAt) >= sprintMaxSeconds() then
        visitSprintDone = true
        return false
    end
    return true
end

-- ── The sprint's clock stops for a step-aside ───────────────────────────────
--
-- The anchor above excludes the time before the crawl's first tick, and the comment on
-- it claims the window measures "time this visit spent sprinting rather than time the
-- player spent standing at the auctioneer with the crawl parked". That was true only
-- of the time BEFORE the anchor. Afterwards a plain wall clock ran, and a crawl parked
-- for a player's search (SCAN_USER_YIELD = 10 s, up to SCAN_MAX_YIELD_DEFERRAL = 30 for
-- a burst of them) was charged every second of it against a twenty-second window — so
-- one ordinary search early in a visit deleted half the sprint, for time in which the
-- crawl deliberately read nothing.
--
-- YIELD-WINDOW TIME ONLY, and never a gate refusal. A sprint that cannot query reads
-- no rows, so its ROW allowance never spends; the elapsed window is the only thing that
-- de-escalates it to the polite floor, and excluding refusal time would leave it
-- polling a shut gate at 4 Hz for the whole visit — which is the failure
-- SCAN_SPRINT_MAX_SECONDS was introduced to fix, and the ordering the gate arm's own
-- budget depends on (see pagedTick).
--
-- AN EXCLUSION, never an extension: the window still ends, at the same twenty seconds
-- of actual sprinting. The park is subtracted from the elapsed reading by pushing the
-- anchor forward, which is the same arithmetic and keeps ONE representation of the
-- clock.
local function noteSprintPark(now)
    -- Only over a sprint that has actually begun and not yet ended. A park before the
    -- first tick is already excluded by the anchor, and a park after the latch has
    -- nothing left to protect.
    if sprintParkedAt or visitSprintDone or not visitSprintStartedAt then return end
    sprintParkedAt = now
end

local function resumeSprintAfterPark(now)
    if not sprintParkedAt then return end
    local parked = now - sprintParkedAt
    sprintParkedAt = nil
    -- Defensive on both halves: a clock that went backwards must not LENGTHEN the
    -- window, and an anchor cleared under us (a new visit) has nothing to push.
    if parked > 0 and visitSprintStartedAt then
        visitSprintStartedAt = visitSprintStartedAt + parked
    end
end

-- ── The gate patience clock stops for a step-aside too ──────────────────────
--
-- The same discipline as the sprint pair above, for the same reason, and it needs its
-- own pair rather than sharing theirs: `noteSprintPark` bails once the sprint has
-- LATCHED, which is exactly when the patience window starts running (the gate arm
-- charges nothing while `stillSprinting`). The two clocks are never live at once.
--
-- WHY A PARK MAY NOT SPEND IT. SCAN_GATE_PATIENCE_SECONDS measures one unbroken run of
-- the client refusing US a slot. While the crawl is parked for a foreign query it does
-- not probe the gate at all — and the foreign query that parked it is itself proof the
-- query slot was OPEN, for somebody. Charging that time to a budget whose whole meaning
-- is "the client would not grant us a slot" ends the sweep for the one condition the
-- patience exists to sit through: a busy auction house. Measured on the harness at
-- shipped-shaped values — six addon-origin step-asides of five seconds turned ten
-- seconds of actual refusal into forty-two, so a window of twenty-five settled a sweep
-- that had been refused for well under half of it.
--
-- AN EXCLUSION, never an extension, exactly as the sprint's is: the window still ends at
-- the same number of seconds of ACTUAL refusal. The park is subtracted by pushing the
-- anchor forward, which is the same arithmetic and keeps ONE representation of the clock.
local function noteGatePark(crawl, now)
    -- Only over a run that has actually begun. A park before the first refusal has no
    -- clock to protect, and the marker must not outlive the run it belongs to.
    if not crawl or crawl.gateParkedAt or not crawl.gateRefusedSince then return end
    crawl.gateParkedAt = now
end

local function resumeGateAfterPark(crawl, now)
    if not crawl or not crawl.gateParkedAt then return end
    local parked = now - crawl.gateParkedAt
    crawl.gateParkedAt = nil
    -- Defensive on both halves, as the sprint twin is: a clock that went backwards must
    -- not LENGTHEN the window, and a run cleared under us (a query that went out) has
    -- nothing to push.
    if parked > 0 and crawl.gateRefusedSince then
        crawl.gateRefusedSince = crawl.gateRefusedSince + parked
    end
end

-- How long the crawl waits for a whole-market download it bid for. A WINDOW, so
-- StoredBound: an unreadable value must not collapse the wait to zero, which would
-- retire the download the instant it was asked for.
local function getAllWaitSeconds()
    return math.max(0, BBB.StoredBound(BBB.SCAN_GETALL_WAIT, 180))
end

-- How long the crawl stands aside for a PLAYER-origin query. Zero here means the
-- player's own auction search never buys them an uninterrupted moment at the frame.
local function yieldSeconds()
    return math.max(0, BBB.StoredBound(BBB.SCAN_USER_YIELD, 10))
end

local function maxUserYields()
    return math.max(0, BBB.StoredBudget(BBB.SCAN_MAX_USER_YIELDS))
end

-- The age bound on the ARTIFACT a resume chain builds — the oldest page it still
-- carries. A function because BOTH places that measure it must answer identically
-- about one checkpoint, and by the rule above an unreadable bound of 0 makes every
-- checkpoint too old the instant it is written: not a tighter feature, no feature.
local function resumeMaxSpan()
    return BBB.StoredBound(BBB.SCAN_RESUME_MAX_SPAN, 1800)
end

-- (The three step-aside readers below are foreignParkDeadline's alone, so they are
-- scoped in a block with it for the local ceiling the row-cap block at the top of this
-- file describes.)
local foreignParkDeadline
do
    -- The livelock CEILING on one step-aside episode. Zero does not merely shorten the
    -- episode: parkDeadline takes the min of the window and `yieldEpisodeStart + ceiling`,
    -- and yieldEpisodeStart is set to `now` by the very query being parked for — so a zero
    -- ceiling collapses that min to `now` and DELETES the first step aside outright, which
    -- is the opposite of what a ceiling is for.
    local function maxYieldDeferral()
        return math.max(0, BBB.StoredBound(BBB.SCAN_MAX_YIELD_DEFERRAL, 30))
    end

    -- The frame-clock deadline a foreign query observed at `now` may park the crawl
    -- until: the ordinary step-aside window, clamped to the ceiling of the episode that
    -- query belongs to. Written once because the deadline pagedTick waits on and the
    -- delay its wake-up timer is armed with must be the SAME number. Armed with a full
    -- SCAN_USER_YIELD against a deadline that had stopped moving, the wake-up would sit
    -- permanently beyond a ceiling the stream had already reached, and the crawl would
    -- never take the turn the clamp exists to hand it.
    local function parkDeadline(now)
        return math.min(now + yieldSeconds(), (yieldEpisodeStart or now) + maxYieldDeferral())
    end

    -- The same window for an ADDON-origin query: shorter than the player's, never zero.
    local function addonYieldSeconds()
        return math.max(0, BBB.StoredBound(BBB.SCAN_ADDON_YIELD, 1.5))
    end

    -- The deadline a foreign query parks the crawl until, by origin. Written once so
    -- the paged arm and the getAll arm cannot drift into two different answers.
    --
    -- The addon arm NEVER MOVES A DEADLINE THAT IS ALREADY LATER. That single line is
    -- what makes the short window bound anything: a window renewed on every arriving
    -- query is unbounded no matter how short each renewal is, which is precisely the
    -- livelock SCAN_MAX_YIELD_DEFERRAL had to be introduced to cap on the player arm.
    -- Here the window simply expires, the crawl takes its turn, and the next query
    -- opens a fresh short one — so two scanners interleave at a rate neither controls
    -- alone, instead of the faster one starving the slower.
    foreignParkDeadline = function(now, byAddon, currentDeadline)
        if not byAddon then return parkDeadline(now) end
        if currentDeadline and currentDeadline > now then return currentDeadline end
        return now + addonYieldSeconds()
    end
end

-- Which side of the shared query slot a foreign call came from.
--
-- WE NEVER NAME AN ADDON. The rule is "is a folder under Interface\AddOns that is
-- neither ours nor Blizzard's own UI present in this call chain", so it answers
-- for an addon nobody has heard of and cannot decay into a compatibility shim for
-- a particular one. This is deliberate: the coupling it exists to handle is
-- Blizzard's — ONE QueryAuctionItems slot and ONE listing frame shared by every
-- consumer — not any specific addon's behaviour.
--
-- FAIL-SAFE BY CONSTRUCTION. Only a confident "another addon asked" returns
-- "addon"; everything else returns nil and the caller does exactly what it did
-- before this function existed. That matters because the stack format is the ONE
-- thing here that cannot be proven outside a running client: a client whose
-- debugstack we cannot parse, or one where the frames have been optimised away,
-- degrades to the shipped 0.7.3 behaviour rather than to a crawl that stops
-- yielding to the player.
--
-- The Blizzard test is why an ambiguous chain resolves to "player". The auction UI
-- lives in Blizzard_AuctionUI and the FrameXML that drives it, and third-party
-- code appears in the same stack whenever it has hooked anything along the path —
-- so "an addon is present" alone would misread a player's own click as a machine's
-- and let the crawl overwrite what they are reading. Both present means we cannot
-- tell, and the player is who we must not get wrong.
-- The capture excludes NEWLINE as well as the separators, and that is load-bearing
-- rather than tidiness. A Lua character class matches \n like any other character,
-- so `[^\\/]+` against a frame whose last path component carries no trailing
-- separator runs past the end of its line and swallows the next frames whole. The
-- merged text equals neither our folder nor a blizzard_ prefix, so it would score
-- as a foreign addon — the one direction this classifier must never guess wrong.
-- (The three patterns are scoped in a block for the local ceiling the row-cap block at
-- the top of this file describes.)
local foreignQueryOrigin
do
    local FOREIGN_ADDON_FOLDER = "[Ii]nterface[\\/]+[Aa]dd[Oo]ns[\\/]+([^\\/\n]+)"
    local FOREIGN_BLIZZARD_UI = "[Ii]nterface[\\/]+[Ff]rame[Xx][Mm][Ll]"
    local OUR_ADDON_FOLDER = "bootybaybroker"

    foreignQueryOrigin = function(stack)
        if type(stack) ~= "string" or stack == "" then return nil end
        local sawForeignAddon = false
        local sawBlizzardUI = stack:find(FOREIGN_BLIZZARD_UI) ~= nil
        for folder in stack:gmatch(FOREIGN_ADDON_FOLDER) do
            local lowered = folder:lower()
            -- Our own frames — the hook and this file — are in EVERY chain by
            -- construction and say nothing about who called.
            if lowered ~= OUR_ADDON_FOLDER then
                if lowered:sub(1, 9) == "blizzard_" then
                    sawBlizzardUI = true
                else
                    sawForeignAddon = true
                end
            end
        end
        if sawForeignAddon and not sawBlizzardUI then return "addon" end
        return nil
    end
end

-- Does this query carry any filter a person could have set? Every one of them,
-- not just the search box: an auction UI lets you search a CATEGORY, a level
-- range, a rarity or "usable by me" without typing a single character, and each of
-- those is somebody sitting there reading the results.
--
-- A sweep is the absence of all of it — the whole listing, page after page. So the
-- test is "unfiltered", never "unnamed". A positive number is a set filter and 0 or
-- nil is not; `filterData` present at all is a category selection.
--
-- Errs toward filtered, like everything else here: an addon crawling within one
-- category reads as a person and keeps the full stand-down, which costs us the fix
-- for that crawl and costs a person nothing.
local function queryIsFiltered(name, minLevel, maxLevel, isUsable, qualityIndex, filterData)
    if type(name) == "string" and name ~= "" then return true end
    if (tonumber(minLevel) or 0) > 0 then return true end
    if (tonumber(maxLevel) or 0) > 0 then return true end
    if isUsable then return true end
    if (tonumber(qualityIndex) or 0) > 0 then return true end
    -- An EMPTY table is not a category selection. Building `filterData` as `{}` and
    -- passing it on an otherwise bare sweep is an ordinary way to write a crawl, and
    -- reading "non-nil" as "filtered" would hand that crawl the ten-second
    -- refreshing player yield plus a unit of the visit budget — the starvation this
    -- whole change removes, restored by an empty table. Anything that is not a
    -- table and not nil is unrecognised rather than empty, so it keeps the
    -- conservative answer.
    if type(filterData) == "table" then
        if next(filterData) ~= nil then return true end
    elseif filterData ~= nil then
        return true
    end
    return false
end

-- The live call chain at the moment of a foreign query, or nil if this client
-- cannot produce one. pcall'd and type-checked because debugstack is a debug
-- facility, not a contract: it has no guaranteed presence, and this runs inside
-- another addon's call frame where a raise is not ours to spend.
local function foreignQueryStack()
    local trace = _G.debugstack
    if type(trace) ~= "function" then return nil end
    -- Skip this helper; twelve frames is past the hook plumbing and into the
    -- caller without paying to format a whole stack on every query.
    local ok, stack = pcall(trace, 2, 12, 0)
    if ok then return stack end
    return nil
end

-- Counts, per session, of foreign queries by how they were classified. Not
-- uploaded and not rendered: the scan payload is a versioned wire contract the
-- server validates strictly, and this is a diagnostic. Readable in game to
-- confirm the classifier fires against a real client's stack format.
local scanYieldStats = { player = 0, addon = 0 }

function BBB:GetScanYieldStats()
    return { player = scanYieldStats.player, addon = scanYieldStats.addon }
end

-- The watchdog budget: a WINDOW of real time, so an unreadable one is the shipped 30
-- and not 0. It was on the `or 0` list as "the response-timeout counter", which named
-- the wrong quantity — the counter here is EARLY_WAKE_RETRIES.
--
-- MEASURED rather than argued from the name, because the two readings are not
-- symmetric. A budget of 0 does not mean "never time out"; it arms the watchdog with
-- a zero delay, so it fires on the next timer hop and finds the query it was armed
-- for still outstanding. Driven against the harness (a paged crawl, six rows, two per
-- page) an unreadable value exported 6 rows when the client answered inside the same
-- hop and 0 rows at any lag above that — i.e. every real client, which answers a page
-- over the network. The shipped 30 exports all six at every lag. An unreadable
-- timeout was not a scanner that gives up late, it was a collector that collects
-- nothing on every visit, silently, for as long as the value stands.
--
-- An explicit 0 keeps meaning "time out immediately", which is the escape hatch and
-- what the max(0, …) below still admits; only the unreadable case moves.
local function responseTimeoutSeconds()
    return math.max(0, BBB.StoredBound(BBB.SCAN_RESPONSE_TIMEOUT, 30))
end

-- The one outward signal this file sends: the scan state just MOVED.
--
-- A surface that renders that state had no way to learn it. The auction-house tab
-- arms its refresh chain from four sites of its own — a tab click, its own Scan-now
-- button, AUCTION_HOUSE_SHOW and a deferred build retry — and refuses to arm unless
-- something is already live, so a sweep beginning at any other moment was observed
-- by nothing. Two such moments are ordinary: the automatic-start retry, which
-- starts a sweep with no player action at all, and `/bbb scan` typed at the
-- auctioneer with our tab closed. Both ran to completion with the header indicator
-- dark — and that indicator is the only surface of this addon most players ever
-- meet, over a crawl this file's own numbers put at 13-20 minutes.
--
-- ONE-DIRECTIONAL and PCALL'D, both deliberate. Nothing here reads a return value,
-- so this cannot become a channel for a surface to push state INTO the scanner; and
-- a raise inside a listener must never abort a sweep, since the call sites are the
-- commit block and the finishers, several of which run inside bare C_Timer closures
-- that nothing reschedules (the wedge scheduleGuarded exists to prevent).
--
-- Feature-detected at the CALL, so a flavor whose TOC loads no such surface — or a
-- load order that has not reached one yet — simply has nothing to tell.
local function notifyScanState()
    if BBB.OnScanStateChanged then pcall(BBB.OnScanStateChanged, BBB) end
end

-- Drop every scrap of sweep state and invalidate all scheduled work. Used by the
-- auction-house close, by the deprecated-script kill switch, by the timer guard
-- below and by StartScan when the client refuses a crawl's first query, so "the
-- sweep is over" is expressed once.
local function abandonScan()
    -- The generation bump discards every scheduled turn: each closure re-checks the
    -- generation it captured and falls through as a no-op.
    scanGeneration = scanGeneration + 1
    scanInProgress = false
    currentScanRegion = nil
    scanWork = nil
    pagedCrawl = nil
    autoStartPending = false
    autoStartRetryYieldUntil = 0
    autoStartTurnOwed = false
    -- No crawl means no episode: the next foreign query must open a fresh one rather
    -- than inherit a ceiling measured against a sweep that no longer exists. The
    -- suspended sprint clock goes with it, on the identical argument — a park belongs
    -- to a crawl, and there is no longer one to hand the turn back to.
    yieldEpisodeStart = nil
    sprintParkedAt = nil
    -- And the sprint's frame watcher, which exists only to give a LIVE crawl its next
    -- turn. It self-checks the generation on every frame, so this is belt-and-braces —
    -- but a per-frame script left installed over a settled sweep is a cost the player
    -- pays for nothing until the client next renders.
    disarmSprintReadyEdge()
    getAllRecheckScheduled = false
    getAllPreBatch, getAllPreTotal = nil, nil
    readinessResume = nil
    -- The retirement's commit describes the traversal this call just discarded.
    retiredCrawl = nil
    -- Drop the recycling pool rather than hold a discarded sweep's rows alive for
    -- the rest of the session; the next sweep allocates fresh.
    getAllRowPool = nil
    -- resumePoint is deliberately NOT cleared here, and the ordering in
    -- OnAuctionHouseClosed is why: it settles the crawl (which saves the
    -- checkpoint) and THEN abandons, so clearing here would discard the cursor
    -- the very moment it was written. This function's job is "the sweep in flight
    -- is over", and the checkpoint is precisely the thing that outlives it. The
    -- kill switch, which really does mean "never again this session", clears it
    -- explicitly through ClearScanResume.
    --
    -- LAST, once every field above is settled, so a listener reading the accessors
    -- from inside this call sees the state this function leaves rather than one
    -- half-way through it.
    notifyScanState()
end

-- THE SCANNER'S SLICE OF THE PROFILE is read through `BBB:ProfileTable("scanner")`
-- at all six sites below, which is the one reader of that section (#300; Bridge.lua
-- carries the argument). Two corruptions reach them and it answers nil for both:
-- AceDB's copyDefaults only fills a MISSING key (`if not rawget(dest, k) then …`),
-- so a truthy non-table scalar left by a hand-edited SavedVariables survives and
-- every `sc.enabled` read on it raises "attempt to index a number value"; and the
-- SECTION above it raises while it is being evaluated, which no guard placed after
-- the read can reach. Answering nil rather than healing in place keeps the decision
-- with each caller: a corrupt preference is UNREADABLE, and "assume the player
-- wanted scanning on" is not a conclusion a background crawl may draw for them.

-- ── Pacing: the player's tier, and the governor that scales it ──────────────
-- Three tiers, each SCALING the tunables above rather than replacing them, so
-- every existing budget stays the thing being tuned and a test that pins
-- SCAN_ROWS_PER_TICK still gets the number it pinned (the row budget floors at 1).
--
--   workScale — the share of SCAN_ROWS_PER_TICK / SCAN_WORK_BUDGET_MS one turn
--               may spend, i.e. how much of a frame the extract/probe pass takes.
--   tickDelay — seconds inserted BETWEEN turns. Unpaced, the worker runs on
--               C_Timer.After(0), which is once per frame; a delay hands whole
--               frames back untouched, which is the only way to give the player a
--               frame the sweep does not appear in at all.
--   pageScale — multiplier on the polite inter-page interval for the paged crawl,
--               whose cost to the player is not CPU but the shared listing frame.
--
-- `fast` reproduces today's behaviour EXACTLY (1.0 / 0 / 1.0), so the tier system is
-- a strict superset of the shipped baseline and "what changed" is one tier step.
--
-- The default is `balanced`, and it carries all THREE knobs. It was first written
-- with workScale alone (0.5 / 0 / 1.0) on the reasoning that halving the per-turn
-- budget halves the frame cost; measurement killed that reasoning. A real 50-row
-- Classic auction page is ~100 GetAuctionItemInfo calls, which is consumed in ONE
-- work turn on EVERY tier — even `background`'s scaled budget of 100 rows is already
-- a whole page — so on the paged crawl, the 800-page 13-minute sweep this work exists
-- for, workScale never binds. With tickDelay 0 and pageScale 1.0 the default was
-- byte-identical to `fast` on exactly the sweep the tiers exist to pace: a player who
-- updated and typed nothing got no change at all.
--
--   tickDelay 0.016 — one whole frame handed back between work turns. It is the only
--     knob that gives the player a frame the sweep does not appear in, however small
--     the per-turn budget gets, and the tier that has none cannot claim to pace
--     anything the budget already fits inside.
--   pageScale 1.5 — the per-page hitch a player actually feels is the client
--     rebuilding its listing on AUCTION_ITEM_LIST_UPDATE, and the only knob that
--     touches that is how often we ask. A third fewer pages per minute.
--
-- Costed deliberately: 1.5x turns a 13-minute realm into ~20, which the resume
-- checkpoint in this same file exists to carry across visits. `background` (2x pages,
-- a fifth of the budget, 50 ms between turns) stays the maximal-gentleness option and
-- `fast` the escape hatch for a player who wants throughput back.
local PACE_TIERS = {
    background = { workScale = 0.2, tickDelay = 0.05,  pageScale = 2.0 },
    balanced   = { workScale = 0.5, tickDelay = 0.016, pageScale = 1.5 },
    fast       = { workScale = 1.0, tickDelay = 0,     pageScale = 1.0 },
}
-- Slowest to fastest. A separate array because `pairs` over PACE_TIERS has no order
-- and the player-facing list must not shuffle between two prints of the same
-- command.
local PACE_ORDER = { "background", "balanced", "fast" }
-- What each tier means to the player, in the two terms they are actually choosing
-- between: how much of their frame the scan takes, and how long it takes to finish.
-- HERE rather than in Core, for the same reason the names are: a description Core
-- kept a copy of would go on describing a tier this file no longer sets, and
-- `/bbb pace` listing three bare names left a player who typed it specifically to
-- see their options having to type a second command to learn what they meant.
--
-- RESOLVED AT CALL TIME, and spelled out one literal pair per tier rather than looked
-- up out of a table. These were three raw English sentences until they had keys, and
-- neither of the suite's locale guards could see that: one reads the (key, fallback)
-- pairs a resolver is handed in the SOURCE, the other the literals a `:Print(`
-- carries, and a table of whole sentences Core renders through `%s` is neither. So
-- the keys and the fallbacks are literals at the resolver, which is what makes both
-- guards able to read them.
--
-- Answers nil for a tier this file added and forgot to describe; the renderer prints
-- the bare name there rather than a dangling dash.
local function paceMeaning(name)
    if name == "background" then
        return BBB.LocaleLabel("CMD_PACE_MEANING_BACKGROUND",
            "least frame time, slowest to finish")
    elseif name == "balanced" then
        return BBB.LocaleLabel("CMD_PACE_MEANING_BALANCED", "half of fast's frame time")
    elseif name == "fast" then
        return BBB.LocaleLabel("CMD_PACE_MEANING_FAST",
            "most frame time, quickest to finish")
    end
    return nil
end

-- (DEFAULT_PACE is paceTier's alone, so the two are scoped in a block for the local
-- ceiling the row-cap block at the top of this file describes.)
local paceTier
do
    -- Never `fast`. An unreadable preference is a preference we do not have, and
    -- "assume the player wanted the scan to take as much of their frame as it likes"
    -- is not a conclusion to draw from a corrupt scalar — the same rule ProfileTable
    -- states for `enabled`.
    local DEFAULT_PACE = "balanced"

    -- The tier in force, and its name. Corrupt-safe on both axes: `scanner` may be a
    -- truthy non-table scalar (ProfileTable answers nil for that) and `pace` may be a
    -- number, a boolean or a string naming a tier that no longer exists.
    paceTier = function()
        local sc = BBB:ProfileTable("scanner")
        local name = sc and sc.pace
        if type(name) == "string" and PACE_TIERS[name] then
            return PACE_TIERS[name], name
        end
        return PACE_TIERS[DEFAULT_PACE], DEFAULT_PACE
    end
end

-- The governor's floor, clamped into (0, 1]. It is a DIVISOR below, so a zero or
-- negative override would produce an infinite delay and an infinite page interval —
-- a sweep that never takes another turn while still holding scanInProgress, i.e.
-- the wedge every bounded chain in this file exists to prevent.
local function paceMinScale()
    local v = tonumber(BBB.SCAN_PACE_MIN_SCALE)
    if not v or v ~= v or v <= 0 then return 0.2 end
    if v > 1 then return 1 end
    return v
end

-- The client's current frame rate, or nil when it cannot be read. Feature-detected
-- and pcall'd in the same style as legacyAuctionClient and isPublicTestClient: this
-- file assumes nothing about which Classic flavor it is on, and GetFramerate is a
-- UI-side API that a stripped or future client need not publish. A non-numeric,
-- non-positive, NaN or infinite answer is UNREADABLE rather than a reading — a
-- governor driven by a corrupted number is worse than no governor.
--
-- type(), not tonumber(). The coercion accepted the STRING "60" while this comment
-- said non-numeric was unreadable, so the stated contract was stricter than the
-- code — and the looser reading is the wrong one to keep here: a client answering a
-- string is a client whose GetFramerate is not the API this governor was reasoned
-- about, and guessing at what it meant is the corrupted-number case, not a rescue
-- from it.
local function readFramerate()
    local f = _G.GetFramerate
    if type(f) ~= "function" then return nil end
    local ok, fps = pcall(f)
    if not ok or type(fps) ~= "number" then return nil end
    if fps ~= fps or fps <= 0 or fps == math.huge then return nil end
    return fps
end

-- (paceDropRatio is samplePace's alone, so the two are scoped in a block for the
-- local ceiling the row-cap block at the top of this file describes.)
local samplePace
do
    -- The share of the pre-sweep baseline below which the governor treats the current
    -- reading as "the sweep is costing this player frames", clamped into [0, 1]. Zero
    -- (and a nil, negative or NaN override) DISABLES the relative rule rather than
    -- arming it, leaving the absolute floor exactly as it was: a corrupt knob may not
    -- invent a back-off, and a value above 1 would demand the client beat its own
    -- baseline to escape one.
    local function paceDropRatio()
        local v = tonumber(BBB.SCAN_PACE_DROP_RATIO)
        if not v or v ~= v or v <= 0 then return 0 end
        if v > 1 then return 1 end
        return v
    end

    -- Move the governor one step, at most, on this turn. Multiplicative down and
    -- additive up on purpose: losing frames is the player's problem NOW and wants a
    -- decisive cut, while recovering is a guess about headroom and wants to be walked
    -- back into carefully. Between the two thresholds nothing moves — see the band
    -- reasoning at SCAN_PACE_MIN_FPS.
    --
    -- An unreadable framerate leaves paceScale exactly where it is, which for a client
    -- that publishes none means it never leaves 1: the governor is INERT there and the
    -- tier alone decides the pace.
    --
    -- TWO reasons to back off, either sufficient. The absolute floor is the politeness
    -- backstop — below MIN_FPS the machine is struggling whoever is to blame, and being
    -- gentle is right regardless. The relative test is the one that answers the
    -- governor's actual question, and it is what makes the governor reachable at all on
    -- a vsync-capped or high-baseline client (see SCAN_PACE_DROP_RATIO). An unreadable
    -- baseline leaves only the first, which is the behaviour that shipped.
    samplePace = function()
        local fps = readFramerate()
        if not fps then return end
        local floorScale = paceMinScale()
        local dropped = paceBaseline and fps < paceBaseline * paceDropRatio()
        -- The shipped floor, not 0: no client ever reports below zero frames, so an
        -- unreadable floor is not a lower one, it is the politeness backstop DELETED.
        if dropped or fps < (BBB.StoredBound(BBB.SCAN_PACE_MIN_FPS, 30)) then
            paceScale = math.max(floorScale, paceScale * 0.5)
        elseif fps > (BBB.StoredBound(BBB.SCAN_PACE_GOOD_FPS, math.huge)) then
            paceScale = math.min(1, paceScale + 0.1)
        end
    end
end

-- The row ceiling and millisecond budget ONE work turn may spend. Read once per
-- turn by processScanWork, which is the granularity the raw tunables were already
-- read at. The row budget floors at 1 so a scaled-down budget still makes progress
-- — a 0-row turn would reschedule itself forever without ever finishing the sweep.
local function paceWorkBudget()
    local tier = paceTier()
    local scale = tier.workScale * paceScale
    -- The shipped 500, not 1. This is the ROW CEILING this function's header
    -- names, and a ceiling falling back to its own minimum does not bound the work —
    -- it deletes the tunable. Measured on a 1,000-row listing: the shipped ceiling
    -- walks it in 24 timer turns, a fallback of 1 needs 2,019, which on a 40,000-row
    -- realm is longer than the auction-house visit lasts. The math.max(1, …) below
    -- keeps an explicit 1 meaning one row a turn; only the unreadable case moved.
    local rows = math.max(1,
        floor(BBB.StoredBound(BBB.SCAN_ROWS_PER_TICK, 500) * scale))
    -- The shipped budget, not 0. processScanWork treats `budgetMs > 0` as the
    -- condition for CHECKING the clock at all, so zero does not mean the smallest
    -- possible turn — it means no wall-clock bound on the turn whatsoever, and the
    -- row ceiling alone decides how long the frame is held.
    local ms = math.max(0, (BBB.StoredBound(BBB.SCAN_WORK_BUDGET_MS, 2)) * scale)
    return rows, ms
end

-- Seconds to wait between work turns. Zero only on `fast`, which is defined to
-- reproduce the shipped C_Timer.After(0) cadence exactly; `balanced` hands back one
-- frame and `background` several, because a per-turn budget cannot pace a loop whose
-- natural unit already fits inside it (see PACE_TIERS).
local function paceTickDelay()
    local base = math.max(0, tonumber(paceTier().tickDelay) or 0)
    if base <= 0 then return 0 end
    -- The shipped ceiling, not 0. This is the outer bound of a math.min, so an
    -- unreadable one does not cap a long wait — it drives EVERY tier's delay to zero
    -- and the gentle tiers stop being gentle.
    local maxDelay = math.max(0, BBB.StoredBound(BBB.SCAN_PACE_MAX_DELAY, 0.25))
    return math.min(maxDelay, base / math.max(paceScale, paceMinScale()))
end

-- (listingOutrunsTheTier and pageIntervalSeconds are crawlPageInterval's alone, so the
-- three are scoped in a block for the local ceiling the row-cap block at the top of
-- this file describes.)
local crawlPageInterval
do
    -- Would walking this crawl's whole listing at `perPage` seconds a page outrun what a
    -- visit plausibly lasts? The one input the pacing never had (#316): `listingsTotal` is
    -- learned by recordListingTotal on the first answered page and sits on the crawl,
    -- while pageIntervalSeconds took no argument at all and so could not see the
    -- difference between a two-page realm and a 2,714-page one.
    --
    -- FAIL-CLOSED, in the sense that costs nothing: an unread total (nil until the first
    -- page is answered), a zero total, a disabled budget or a zero interval all answer
    -- false and leave the tier's stretch exactly as it ships. The relief is only ever
    -- claimed on positive evidence that the listing is too large for it.
    local function listingOutrunsTheTier(crawl, perPage)
        local total = tonumber(crawl and crawl.listingsTotal)
        if not total or total <= 0 then return false end
        if not perPage or perPage <= 0 then return false end
        local budget = math.max(0, BBB.StoredBound(BBB.SCAN_VISIT_PAGE_BUDGET_SECONDS, 600))
        if budget <= 0 then return false end
        -- Pages, not rows: the interval is charged once per page query.
        local pages = math.ceil(total / pageRowLimit())
        return (pages * perPage) > budget
    end

    -- The paced inter-PAGE interval, DISTINCT from intervalSeconds() and reached only
    -- through crawlPageInterval below, at the places one page follows another and in
    -- the readout that describes them. Every other caller of intervalSeconds() is a
    -- recovery chain — the page recheck, the getAll readiness recheck, the
    -- automatic-start retry, the query-refused retry — and slowing one of those is not
    -- pacing, it is a longer wedge: they exist to get an unanswered sweep moving again,
    -- and the player pays for the delay in a scanner that appears stuck.
    --
    -- Only ever SLOWER than SCAN_PAGE_INTERVAL, never faster. That 1.0 s is the polite
    -- floor this file keeps on top of the client's own CanSendAuctionQuery throttle
    -- (Blizzard's addon guidelines), so it is a floor the pacing may raise and nothing
    -- may lower — hence the explicit clamp rather than trust in the arithmetic.
    local function pageIntervalSeconds(crawl)
        local base = intervalSeconds()
        if base <= 0 then return 0 end -- a test (or a knob) that asked for no spacing
        local tierStretch = math.max(1, tonumber(paceTier().pageScale) or 1)
        -- A listing this TIER cannot walk in a plausible visit gives the tier's stretch
        -- up. NEVER THE GOVERNOR'S, which is the whole shape of this relief: the governor
        -- is the client saying the player is losing frames, and a large realm is not a
        -- reason to take a struggling client's frames back. Measured against the tier's
        -- own paced interval (`base * tierStretch`), so the question asked is exactly
        -- "is the STRETCH what makes this unwalkable" rather than "is this realm big".
        if listingOutrunsTheTier(crawl, base * tierStretch) then tierStretch = 1 end
        local stretch = tierStretch / math.max(paceScale, paceMinScale())
        -- The shipped 4, not 1, by the rule paceTickDelay states for SCAN_PACE_MAX_DELAY:
        -- this is the outer bound of a `stretch > cap` clamp, so an unreadable one
        -- does not cap a long interval — it drives EVERY tier's stretch to 1 and the
        -- gentle tiers stop being gentle. Measured on `background` at a 1 s page
        -- interval: the shipped 4 yields 2 s between pages, an unreadable value yielded
        -- 1 s, which is the `fast` cadence under a tier the player set to background and
        -- which `/bbb pace` goes on reporting. The max(1, …) keeps the range clamp, so an
        -- explicit 0 still means "no stretch".
        local cap = math.max(1, BBB.StoredBound(BBB.SCAN_PACE_MAX_PAGE_STRETCH, 4))
        if stretch > cap then stretch = cap end
        if stretch < 1 then stretch = 1 end
        return base * stretch
    end

    -- The spacing THIS crawl owes before its next page query. Inside the sprint there is
    -- none beyond the client's own gate; after it the paced interval, unchanged. ONE
    -- function because the GATE (pagedTick), the RESCHEDULE (finishScan, and
    -- unparkCrawlAfterDownload for the page after a download) and the READOUT
    -- (waitingReason) must answer identically — a gate measured against one value and
    -- rescheduled against another is a gate that can never pass, and a readout measured
    -- against a third would tell the player the sweep is resting when it is querying.
    crawlPageInterval = function(crawl)
        -- The PURE reader, because waitingReason is one of its callers and is a
        -- documented read-only view (see isSprinting). The pacing sites anchor the clock
        -- themselves, so all three still read one answer about one crawl.
        if isSprinting(crawl) then return 0 end
        -- The crawl goes THROUGH, so the size-relief above is asked of the same object all
        -- three readers already share — which is what keeps the gate, the reschedule and
        -- the readout agreeing about a listing large enough to arm it.
        return pageIntervalSeconds(crawl)
    end
end

-- The pace tier in force. A METHOD because Core.lua renders it and must feature-
-- detect the scanner rather than reach into the tier table — a second copy of the
-- tier names in the slash handler is how the two come to disagree about what this
-- client offers.
function BBB:GetScanPace()
    local _, name = paceTier()
    return name
end

-- The tier names, slowest first, as a FRESH array — the same rule GetScanProgress
-- follows: handing out the module's own table would let any caller rewrite what the
-- scanner believes its tiers are.
function BBB:GetScanPaceNames()
    local names = {}
    for i = 1, #PACE_ORDER do names[i] = PACE_ORDER[i] end
    return names
end

-- The same list with each tier's meaning beside it, slowest first, as FRESH tables —
-- `{ name, meaning }` pairs, the shape Core's own generated command list already
-- uses. One call rather than a name lookup and a separate meaning lookup, so a tier
-- can never be rendered without the sentence that says what choosing it does. The
-- second element is nil for a tier this file added and forgot to describe; the
-- renderer prints the bare name there rather than a dangling dash.
function BBB:GetScanPaceOptions()
    local options = {}
    for i = 1, #PACE_ORDER do
        local name = PACE_ORDER[i]
        options[i] = { name, paceMeaning(name) }
    end
    return options
end

-- Answers whether the name was a tier. FALSE is the answer for an
-- unknown name AND for an unreadable preference table, so the slash handler can
-- treat "this is not a pace command" and "this install cannot store one" the same
-- way it treats every other unusable subcommand — by falling through to the command
-- list rather than confirming a change that did not happen.
function BBB:SetScanPace(name)
    if type(name) ~= "string" or not PACE_TIERS[name] then return false end
    local sc = BBB:ProfileTable("scanner")
    if not sc then return false end
    sc.pace = name
    -- The player has just restated how much of their frame the sweep may have, so
    -- the governor's accumulated backoff is a judgement about a pace they no longer
    -- run. Clearing it makes the new tier take effect on the very next turn instead
    -- of arriving multiplied by the old tier's throttling.
    paceScale = 1
    return true
end

-- ── Resume checkpoint: the cursor a parked crawl leaves behind ──────────────
-- The export key this client may write under RIGHT NOW, or nil when it cannot name
-- itself. Built from the same three fail-closed reads StoreExport keys an envelope
-- with — region, realm, faction — so a checkpoint can only ever be matched against
-- the market it was actually taken from. A checkpoint keyed under a fabricated
-- identity is worse than no checkpoint: it would let one realm's pages be stitched
-- onto another's.
local function resumeIdentity()
    local region = BBB:GetUploadRegionKey()
    if not region then return nil end
    if not BBB:GetUploadRealmName() then return nil end
    -- The wire enum is {Alliance, Horde} and Classic auction houses are
    -- faction-split, so a Neutral read is not a faction this cursor can belong to.
    local faction = BBB:GetFactionKey()
    if faction ~= "Alliance" and faction ~= "Horde" then return nil end
    return region .. "/" .. BBB:GetRealmKey()
end

-- The one named door for dropping the checkpoint: the deprecated-script kill switch
-- uses it, and so does anything that needs to say "forget where the crawl was" in
-- one call rather than by reaching at a file local.
function BBB:ClearScanResume()
    resumePoint = nil
end

-- A COMPLETE export for this realm key just landed, so a checkpoint waiting on the
-- same key describes a prefix of a market that has since been walked end to end.
-- Drop it rather than let a later visit stitch that stale prefix onto a fresh
-- snapshot. The one checkpoint that can exist here is the one this visit's retirement
-- parked (a sweep's StartScan consumes any earlier cursor at entry, restored or not,
-- in restoreResumePoint), so the key test only refuses to drop it on an identity that
-- has stopped resolving — never to protect a cursor another faction parked.
local function clearResumeForCompletedKey()
    if not resumePoint then return end
    local key = resumeIdentity()
    if key and resumePoint.key == key then resumePoint = nil end
end

-- The EPOCH a checkpoint is stamped with and must match on the way back in: the
-- consent generation on an install the desktop app has granted, and "standalone" on
-- one running without the app (Bridge.lua `IsStandalone`), whose sweep is its own and
-- has no generation to carry. Nil — no checkpoint — on every other install: one whose
-- grant is revoked or not loaded. The equality test in restoreResumePoint is what stops
-- a cursor crossing a mode change: a cursor parked standalone never resumes under a
-- generation the app then wrote, nor one parked under a generation after it is gone.
local function resumeEpoch()
    local generation = BBB:CollectionGeneration()
    if generation then return generation end
    if BBB.IsStandalone and BBB:IsStandalone() then return "standalone" end
    return nil
end

-- Park the crawl's cursor for the next auction-house visit. Called ONLY from the
-- three finish paths that leave listing genuinely unread — the auction house
-- closing, the per-visit yield budget being spent, and the automatic crawl being
-- switched off — and always AFTER StoreExport has banked what the crawl holds. The
-- two are complementary: the export is the data, this is only the place to carry on
-- from.
--
-- Everything here fails closed. No clock, no identity, no resume epoch (a consent
-- generation, or standalone mode's own: resumeEpoch), no pages walked: no checkpoint. A crawl that hit the row cap is refused too, since
-- resuming it would re-hit the cap on its first banked page and produce the same
-- slice again.
--
-- RETURNS whether a cursor was actually WRITTEN, and that is load-bearing rather
-- than decorative. The finisher's `resumable` is a REQUEST — only the caller knows
-- whether there is anything left to come back for — while the seven guards below
-- decide whether a way back exists at all. A surface keyed on the request would
-- promise a player "it carries on next visit" on precisely the clients where the
-- checkpoint failed closed (no server clock, no resolvable identity, consent
-- revoked mid-sweep). Keying it on the write instead is the difference between a
-- claim the addon can keep and one it cannot.
local function saveResumePoint(crawl)
    if not crawl then return false end
    local rows = crawl.rows
    if type(rows) ~= "table" then return false end
    local pagesSeen = crawl.pagesSeen or 0
    if #rows == 0 and pagesSeen == 0 then return false end -- nothing to carry on from
    -- scanMaxRows(), not a raw read: `or 0` would make this true of EVERY crawl and no
    -- visit would ever park a cursor again. Same function the sweep itself caps on, so
    -- the two cannot answer differently about the same crawl.
    if #rows >= scanMaxRows() then return false end
    local now = BBB:ServerNow()
    if not now then return false end
    local key = resumeIdentity()
    if not key then return false end
    -- The epoch this crawl was captured under (resumeEpoch). It is nil exactly when
    -- the desktop has revoked or never granted market collection on an install it has
    -- written to, and a cursor that outlives its own grant is the one thing a resume
    -- must never do. A standalone install's crawl parks under its own epoch: without
    -- one, every visit to a large realm restarted at page 0 and never finished it.
    local generation = resumeEpoch()
    if not generation then return false end
    resumePoint = {
        key = key,
        gameVersion = BBB:GetGameVersion(),
        collectionGeneration = generation,
        -- The page that had NOT been banked when the crawl stopped, i.e. the one to
        -- ask for first on the way back in.
        page = crawl.page,
        -- And the page the crawl HAS banked, which is the other half of the same
        -- cursor and has to travel with it. `framePage` is a module-local that
        -- outlives any one crawl — only a foreign query or a getAll clears it — so a
        -- resumed crawl can arrive with the shared frame still holding the very page
        -- its checkpoint's rows came from. Without `bankedPage` on this side of the
        -- gap, frameIsBanked answers false over exactly that frame and the retract-on
        -- -repeat guard takes it a second time, appending a duplicate page to rows the
        -- crawl is already carrying. Both fields are in-session values and resumePoint
        -- is never written to SavedVariables, so their lifetimes match: after a
        -- /reload `framePage` is nil, the compare is false, and the guard falls back
        -- to the never-banked reading it already documents.
        bankedPage = crawl.bankedPage,
        seen = crawl.seen or 0,
        -- The crawl's OWN array, taken over rather than copied, because nothing else
        -- holds it by the time this runs. Both callers drop the crawl straight after
        -- (finishPagedSweep has already cleared pagedCrawl; the retirement clears it
        -- next), and the envelope StoreExport banked beside it holds a FLATTENED copy
        -- (`auctionsFlat`, svSchema 2), never this array — so the resumed crawl that
        -- appends to it is its only owner, and its later pages cannot reach the
        -- envelope that was written before they were read. This used to be a copy for
        -- exactly that reason, back when StoreExport stored the array itself as
        -- `auctions`; test_scan_resume's
        -- the_checkpoint_does_not_alias_the_rows_of_the_export_it_parked_beside pins
        -- the invariant either way. The tuples inside were always shared: they are
        -- never mutated once banked (pooledRow refuses to recycle paged rows).
        rows = rows,
        uniqueIds = crawl.uniqueIds,
        uniqueCount = crawl.uniqueCount or 0,
        -- The scan-fresh price map, carried by REFERENCE like `uniqueIds` beside it
        -- and for the identical reason: it is bookkeeping over the rows this
        -- checkpoint is carrying forward, and the resuming visit banks exactly those
        -- rows plus whatever it reads next. Dropping it would leave a resumed sweep
        -- pricing only its own visit's pages while its envelope carried its
        -- predecessors' too — a map that no longer described the export, which is
        -- the one invariant this source has. A restart clears both together.
        priceMap = crawl.priceMap,
        pagesSeen = pagesSeen,
        listingsTotal = crawl.listingsTotal,
        totalMoved = crawl.totalMoved and true or false,
        -- The page size this crawl measured from its first banked page, carried with
        -- the pages it protects: the resuming visit begins holding those pages and
        -- has banked none of its own to measure by, and the oversized-frame bound in
        -- OnPagedListUpdate is armed by the pages a crawl HOLDS — so without this a
        -- resumed crawl would either sit unguarded over its predecessor's prefix or
        -- fall back to the client's global alone and refuse its own first page on a
        -- client whose pages are wider than that.
        pageBatchSeen = crawl.pageBatchSeen,
        -- The two PROVEN-HOLE vetoes travel with the pages that earned them, for the
        -- reason `totalMoved` above does: they are evidence about rows this checkpoint is
        -- carrying forward, and the resuming visit publishes exactly those rows. Since
        -- walkedWholeListing reads them for the RETENTION decision, a checkpoint that
        -- dropped them would let the resumed sweep finish the listing and EVICT a larger,
        -- fresher export on the strength of a walk an earlier visit's spent budget had
        -- already proved had a gap in it. `stitched`, which restoreResumePoint sets
        -- unconditionally, does not cover that: it is the wire label's veto alone,
        -- deliberately (see walkedWholeListing). A restart clears all three together,
        -- because a restart discards the pages all three describe.
        frameTaken = crawl.frameTaken and true or false,
        forced = crawl.forced and true or false,
        restarts = crawl.restarts or 0,
        -- The ORIGINAL capture-window start, carried rather than re-stamped: it is
        -- the consent lower bound the desktop bounds the whole crawl against, and a
        -- resumed sweep that moved it forward would claim its earliest pages were
        -- read after they actually were. Nil only on a client with no server clock,
        -- in which case the export omits the field exactly as it does today.
        scanStartedAt = scanStartedAt,
        savedAt = now,
        resumes = crawl.resumes or 0,
    }
    return true
end

-- Hydrate `crawl` from the checkpoint when it is still the same market, the same
-- client, the same consent grant and recent enough to stitch to. Returns whether it
-- resumed. A checkpoint that fails ANY check is discarded whole rather than applied
-- in part — half a cursor is a sweep that reports pages it never read.
--
-- Restoring listingsTotal was once expected to give honest labelling for free — the
-- first fresh recordListingTotal after the gap sets totalMoved, so a resumed sweep
-- spanning a moved listing would label itself complete = false through the existing
-- sweptWholeListing test, with no second rule needed. That was measured and it does
-- not hold: totalMoved compares COUNTS, and across a gap of up to
-- SCAN_RESUME_MAX_AGE an equal number of sales and postings leaves the count
-- unchanged while the composition is not. The `stitched` flag set below is the second
-- rule, and sweptWholeListing carries the full reasoning.
local function restoreResumePoint(crawl)
    local point = resumePoint
    if type(point) ~= "table" then return false end
    resumePoint = nil -- taken or dropped; either way it is not offered twice
    local key = resumeIdentity()
    if not key or point.key ~= key then return false end
    if point.gameVersion ~= BBB:GetGameVersion() then return false end
    local generation = resumeEpoch()
    if not generation or point.collectionGeneration ~= generation then return false end
    local now = BBB:ServerNow()
    -- THE RECORD FIELDS, and the exception the tunable rule at the top of this file
    -- names. `tonumber(x)` with NO fallback: an unreadable savedAt, scanStartedAt or
    -- page refuses the cursor outright rather than restoring one on a value nobody
    -- could read. They are not in the shared readers' family at all — `resumePoint`
    -- is a module-local (see its declaration), never written to SavedVariables and
    -- never reachable from AppData.lua, so these are this file's own in-session
    -- values rather than stored input. Note the split is per FIELD, not per read:
    -- `tonumber(point.resumes) or 0` below does NOT fail closed — it hands a corrupt
    -- checkpoint a fresh hop budget — and the module-local provenance is exactly what
    -- makes that acceptable where it would not be for a stored tunable.
    local savedAt = tonumber(point.savedAt)
    if not now or not savedAt then return false end
    local age = now - savedAt
    -- A NEGATIVE age is a stamp from the future — a clock-skewed or copied session —
    -- and is nonsense rather than freshness, the same reading Core's ScanAgeText
    -- gives it.
    -- The shipped hop bound, not 0, for the reason resumeMaxSpan states: an age bound
    -- of zero makes every checkpoint too old the instant it is written. The RESUME
    -- BUDGET on the next line is StoredBudget deliberately — a count of a consumable
    -- is the case where spending none of what cannot be read IS the cautious answer,
    -- and an explicit 0 there is the escape hatch a case above already pins.
    if age < 0 or age > BBB.StoredBound(BBB.SCAN_RESUME_MAX_AGE, 900) then
        return false
    end
    if (tonumber(point.resumes) or 0) >= (BBB.StoredBudget(BBB.SCAN_MAX_RESUMES)) then
        return false
    end
    -- The SPAN as well as the hop. savedAt above is re-stamped at every park, so on
    -- its own it admits SCAN_MAX_RESUMES hops of SCAN_RESUME_MAX_AGE each and the two
    -- multiply: measured at a 75-minute capture window stamped with one scannedAt.
    -- This is the check against the ORIGINAL capture-window start, i.e. against the
    -- age of the oldest page the checkpoint is still carrying.
    --
    -- A checkpoint with no readable window start cannot be span-checked at all, and
    -- an unverifiable span is REFUSED rather than assumed fresh — the same fail-closed
    -- reading every clock and identity read in this file gets. Reachable only on a
    -- client whose server clock answered at park time but not at start time, since
    -- saveResumePoint already refuses a checkpoint it cannot stamp.
    local startedAt = tonumber(point.scanStartedAt)
    if not startedAt then return false end
    local span = now - startedAt
    if span < 0 or span > resumeMaxSpan() then return false end
    local rows = point.rows
    if type(rows) ~= "table" then return false end
    local pagesSeen = tonumber(point.pagesSeen) or 0
    if #rows == 0 and pagesSeen == 0 then return false end
    -- The restore half of saveResumePoint's cap guard, and the same reasoning: one
    -- sentence written twice, and either copy reading 0 ends the feature on its own.
    if #rows >= scanMaxRows() then return false end
    local page = tonumber(point.page)
    if not page or page < 0 then return false end

    crawl.page = page
    -- Rehydrated beside the page it is the counterpart of. `tonumber(...)` with no
    -- fallback deliberately: nil is a MEANINGFUL value here — "this crawl has banked
    -- nothing" — and it is the reading frameIsBanked already treats as "do not
    -- retract". An unreadable one therefore degrades to the same conservative answer
    -- the pre-checkpoint code gave, rather than refusing the whole cursor over a
    -- field that only ever suppresses a take.
    crawl.bankedPage = tonumber(point.bankedPage)
    crawl.seen = tonumber(point.seen) or 0
    crawl.rows = rows
    crawl.uniqueIds = point.uniqueIds
    crawl.uniqueCount = tonumber(point.uniqueCount) or 0
    crawl.priceMap = point.priceMap
    crawl.pagesSeen = pagesSeen
    crawl.listingsTotal = point.listingsTotal
    crawl.totalMoved = point.totalMoved and true or false
    crawl.pageBatchSeen = tonumber(point.pageBatchSeen)
    -- Rehydrated with the rows they describe. A spent recheck or readiness budget is
    -- evidence about the pages in this checkpoint, and those pages are what the resumed
    -- crawl goes on to publish — so the hole has to reach walkedWholeListing on this side
    -- of the gap too, or the resume becomes a way of laundering a fragment into an
    -- eviction. pagedTick's restart branch clears both again, with `stitched`, since a
    -- restart discards these pages outright.
    crawl.frameTaken = point.frameTaken and true or false
    crawl.forced = point.forced and true or false
    crawl.restarts = tonumber(point.restarts) or 0
    -- Carried on the crawl so a later park re-saves with the incremented count and
    -- the chain of resumes stays bounded however many visits it spans.
    crawl.resumes = (tonumber(point.resumes) or 0) + 1
    crawl.resumed = true
    -- The BASELINE every "did this visit read anything" question is asked against
    -- from here on. `#crawl.rows > 0` was a correct proxy for "this sweep did work"
    -- only while the row array started empty; hydrating it makes the proxy
    -- permanently true, and a visit that read not one page then re-published its
    -- predecessors' rows under a fresh scannedAt (measured: 73 minutes of drift over
    -- rows nothing had re-read). See finishPagedSweep.
    crawl.resumedPagesSeen = pagesSeen
    -- The row half of that baseline. `#crawl.rows` is the size of the EXPORT the
    -- crawl is carrying, which hydration makes non-zero before this visit has read
    -- anything — so the outcome record measured against it said "2 listings
    -- captured" over rows an earlier visit read minutes ago.
    crawl.resumedRows = #rows
    -- The RAW-COUNT third of that baseline, and the one a player-facing sentence reads
    -- most directly. `seen` counts listings walked out of the frame, hydration makes it
    -- non-zero before this visit has read anything, and the counted sentence built on
    -- it exists precisely to tell a sweep that READ a realm from one that never did —
    -- so without this a visit that opened the auction house and closed it reported its
    -- predecessor's count as its own reading. GetScanProgress keeps the CUMULATIVE
    -- value: the progress bar measures the whole crawl against the listing total, and a
    -- visit-local count there would send the percentage backwards on every resume.
    crawl.resumedSeen = crawl.seen
    -- These pages were read either side of a gap the market was free to move across,
    -- and no signal in this file can see across it — so the sweep may cover the whole
    -- listing but may never claim to be one snapshot of it (see sweptWholeListing).
    crawl.stitched = true
    scanStartedAt = startedAt
    return true
end

-- A pending page-recheck timer is now stale (its generation was bumped, or the
-- page moved). Free the single-chain guard AND retire the sequence, so the stale
-- timer cannot later free a guard a newer chain owns.
local function releasePageRecheck(crawl)
    if not crawl then return end
    crawl.recheckSeq = (crawl.recheckSeq or 0) + 1
    crawl.recheckScheduled = false
end

-- Record the listing total the client just advertised and remember whether it has
-- MOVED during this sweep. Server-side pages are positional slices of ONE listing:
-- a buyout mid-crawl shifts every later row up a slot (one listing is skipped), a
-- new posting shifts them down (one listing is read twice), and the legacy API
-- exposes no auction id, so neither is detectable after the fact. A total that did
-- not hold still is the only honest signal that the pages we stitched together no
-- longer describe one listing. A nil total is UNREADABLE, not zero: keep the last
-- value that could actually be read rather than fabricating one.
local function recordListingTotal(crawl, total)
    total = tonumber(total)
    if not total then return end
    if crawl.listingsTotal and total ~= crawl.listingsTotal then
        crawl.totalMoved = true
    end
    crawl.listingsTotal = total
    -- The diagnostic copy. Same rule, same value: the LAST readable total, never a
    -- fabricated 0 — a record saying a realm advertised nothing is a claim, and an
    -- unreadable frame is not evidence for it.
    if crawl.listingsTotal then noteVisit("listingsTotal", crawl.listingsTotal) end
end

-- Did the raw row count reach a usable advertised total? The arithmetic on its own, with
-- none of the vetoes applied. "seen >= total" is vacuously true for total 0, so an
-- unreadable or emptied frame would otherwise certify any fragment — hence the
-- empty-listing case is granted only to a sweep that captured nothing.
local function reachedListingEnd(crawl)
    local total = crawl.listingsTotal
    if not total then return false end
    if total == 0 then return #crawl.rows == 0 end
    return crawl.seen >= total
end

-- Did this sweep REACH THE END of the listing? The arithmetic above, and no proven hole.
--
-- This is the RETENTION question — whether an export is a whole-market observation or
-- a fragment of one (StoreExport's keep-better guard) — and it is deliberately blind to
-- DRIFT. A total that moved, or pages read either side of a resume gap, still COVER the
-- market however incoherent they are as one snapshot, and vetoing those here would send
-- the paged lane back to re-publishing a stale larger export for SCAN_KEEP_BETTER_SECONDS
-- on any populated realm. `totalMoved` and `stitched` stay the wire label's alone for it.
--
-- It is NOT blind to a PROVEN HOLE, and that distinction is what the split first missed.
-- `frameTaken` and `forced` are not drift: each is this file's own record that a bounded
-- budget was spent and the sweep read LESS of the listing than `seen` counted — a
-- duplicate batch banked in place of a page that never arrived, or an extract pass that
-- skipped rows the client had not resolved. Both leave `seen >= listingsTotal` reachable
-- a page EARLY, so reachedListingEnd certifies a walk over a listing with a gap in it.
-- The rationale for splitting the two signals reasoned about the ROWS and about the WIRE
-- LABEL and never named EVICTION as the third consumer, so the keep-better guard — whose
-- whole job is "a fragment may not replace a materially larger, still-fresh observation"
-- — was the one that never heard about the hole. Measured: a 40-row export banked minutes
-- earlier, evicted in memory by the 32-row sweep that took a frame the correlation guard
-- was still contradicting, and never flushed to disk at all.
--
-- The frequency argument the split rests on does not transfer to these two — and they do
-- not share a frequency with each other either, so each one's trigger cost is stated here
-- rather than left to one sentence about "a spent budget". `totalMoved` fires on
-- essentially every populated realm, which is why vetoing retention on it is a permanent
-- tax. `forced` needs SCAN_MAX_EVENTS list-updates or SCAN_MAX_RESOLUTION_RECHECKS
-- stalled re-reads on a SINGLE page and is rare by construction. A TAKE needs
-- SCAN_FRAME_RECHECKS re-reads of a fingerprint that hashes only the batch size, the
-- total and the first and last row of the batch, and
-- frameFingerprint records that a mass-posted run spanning a page boundary defeats it —
-- so on a realm carrying such a run the take is not rare at all, it is every sweep.
--
-- The veto still applies to it, because nothing in this file can tell a true take from a
-- false one and the loss on the wrong guess is one-sided: banking the rows costs nothing,
-- and eviction is refused only where this sweep is strictly SMALLER than a prior export
-- that is still protected. What the take does NOT get is the full protection window; see
-- takenFrameAlone below and SCAN_TAKEN_FRAME_KEEP_BETTER_SECONDS, which prices the
-- refusal against how long the hazard it guards actually lasts.
--
-- The arithmetic itself lives in reachedListingEnd, above, because takenFrameAlone needs
-- that same answer for a crawl this predicate has already refused — and a second copy of
-- the rule is the shape of the defect this whole split produced the first time.
local function walkedWholeListing(crawl)
    if crawl.frameTaken then return false end
    if crawl.forced then return false end
    return reachedListingEnd(crawl)
end

-- Is a TAKEN FRAME the only thing between this sweep and a walk? Never true at the same
-- time as walkedWholeListing, and it decides exactly one thing: which keep-better window
-- StoreExport protects the incumbent with. `forced` disqualifies it because that hole is
-- counted rather than inferred and deserves the full window, and a sweep whose arithmetic
-- never reached the end of the listing is a fragment for reasons that have nothing to do
-- with the take.
--
-- DECLARED by the caller, for the same reason `complete` and `walked` are: only the
-- caller knows whether this finish is the end of the listing or a give-up, and a give-up
-- may not borrow a shorter window from a predicate that happens to answer true. Every
-- other finish in this file omits it and is treated as cut short at the full window,
-- which is what it was before this signal existed.
--
-- Which of the four conjuncts is INDEPENDENTLY observable, measured rather than assumed,
-- so a later reader does not have to re-derive it and does not read "redundant" as
-- "dead". `frameTaken` and `forced` each decide the window on their own and each has a
-- test (a_taken_frame_stops_holding_the_incumbent_once_its_window_is_spent,
-- a_sweep_that_took_a_frame_and_forced_a_page_keeps_the_full_window). Of the two
-- END tests — this one and the caller's — only the ROW CAP half of the caller's is
-- independently observable (a_row_capped_sweep_may_not_borrow_the_taken_frames_shorter_window);
-- `reachedListingEnd` here and the `reachedEnd` conjunctions at the recheck and
-- list-update finishes are a REDUNDANT PAIR, each excluding the state the other would
-- catch. Instrumented across the whole suite, `reachedListingEnd` answered true at every
-- one of takenFrameAlone's calls, and removing the pair together still leaves the suite
-- green. Both halves stay: this one is what lets the predicate be read on its own, the
-- caller's is what stops a NEW finish site inheriting a shorter window by omission, and
-- neither can be pinned by a test as long as the other holds.
local function takenFrameAlone(crawl)
    if not crawl.frameTaken then return false end
    if crawl.forced then return false end
    return reachedListingEnd(crawl)
end

-- May this sweep claim it walked ONE WHOLE listing? The wire question, and stricter:
-- a total that did not hold still means the pages were stitched across a listing that
-- moved, so they do not describe one snapshot however completely they cover it. An
-- observed EMPTY market is exempt — there is nothing there to have shifted under us.
--
-- A RESUMED sweep is refused outright, before either of those tests. The resume was
-- designed on the argument that honest labelling would fall out of restoring
-- listingsTotal for free, because the first fresh recordListingTotal after the gap
-- would set totalMoved — and that argument is wrong. totalMoved is a COUNT-equality
-- detector: a fair proxy for composition at the ~1 s sampling interval it was
-- designed for, and useless across a gap of up to SCAN_RESUME_MAX_AGE, where any
-- equal number of sales and postings is invisible to it. Measured: a resumed sweep
-- labelled complete = true while carrying two listings that had sold fourteen minutes
-- earlier and having never read two that were live, because the advertised total came
-- back to the same six.
--
-- So this is a second coherence rule, deliberately, and it is the WIRE label's alone.
-- walkedWholeListing is not vetoed on it: retention asks "did we cover this market",
-- which a stitched capture genuinely did, while the wire label asks "is this ONE
-- coherent snapshot", which it did not. Vetoing both on DRIFT would send the paged lane
-- back to re-publishing a stale larger export for SCAN_KEEP_BETTER_SECONDS, which is the
-- hazard the two signals were split apart to avoid (see StoreExport).
--
-- A TAKEN FRAME is the third rule, and it is NOT drift — which is why it is no longer
-- stated here. SCAN_FRAME_RECHECKS bounds how long the crawl may refuse a frame it cannot
-- tell apart from the one that was there before it asked, and past the bound the frame is
-- consumed anyway — because a mass-poster's homogeneous run defeats the fingerprint and
-- refusing forever truncated real sweeps. That remains the right call for the ROWS. It is
-- not evidence about the sweep: at the instant the budget released it, the guard was still
-- saying "this is not your answer". When the guard was right about that, the page that
-- never arrived is never read while `seen` counts the batch anyway — so the crawl reaches
-- the advertised total a page early. Measured: itemIds 1,2,2,2,2,2 exported as
-- complete = true over a six-listing realm. The duplicate ROWS are gone since #327a (see
-- finishScan's retract-on-repeat), but the counter half is unchanged and is exactly what
-- this veto is here for: the sweep still reaches the total having read less of the listing
-- than it counted.
--
-- A FORCED page is the fourth, and the getAll lane has always had it. When a page's
-- readiness budget runs out, beginPageWork re-enters with force = true, the probe pass
-- stops waiting on rows the client has not resolved, and the extract pass skips them —
-- while `seen` still counts the whole batch, so the sweep reaches the advertised total
-- having exported fewer rows than it read. finishGetAllScan spells that out as
-- `work.complete and not work.force and not work.truncated`; the paged finish simply
-- never read the same flag, so two lanes disagreed about what force meant on identical
-- evidence. Measured: itemIds 1,2,4 exported as complete = true over a four-listing realm.
--
-- Both of those live in walkedWholeListing now and are INHERITED through the call below,
-- rather than being restated here. A hole is a hole for every consumer: the label was the
-- only one they were ever wired to, and the EVICTION decision — a fragment replacing a
-- materially larger, still-fresh export — was resting on the same rows-only argument. One
-- statement of each rule, in the predicate that owns it, so the two can never diverge.
--
-- Deliberately as blunt as the getAll rule, and not one row cleverer. A forced page whose
-- rows all happened to resolve before the extract pass reached them drops nothing, and
-- neither lane can see that — sharpening the rule on ONE side is how the asymmetry this
-- closes came about in the first place.
local function sweptWholeListing(crawl)
    if crawl.stitched then return false end
    if not walkedWholeListing(crawl) then return false end
    if crawl.listingsTotal == 0 then return true end
    return not crawl.totalMoved
end

-- (rowIdentity is frameFingerprint's alone, so the two are scoped in a block for the
-- local ceiling the row-cap block at the top of this file describes.)
local frameFingerprint
do
    -- Cheap identity of one browse row, from the single tuple call the extract pass
    -- already makes. Enough to tell two adjacent pages apart without reading the whole
    -- batch.
    --
    -- IMMUTABLE cells only. bidAmount and the time-left band move on rows that are
    -- merely SITTING in the frame — a bid, or a band ticking over — and the snapshot's
    -- whole job is to answer "has this frame been replaced?". Sampling a mutable cell
    -- answers "has anything about this frame changed?" instead, so a status-change
    -- re-fire over the previous page stopped matching the armed snapshot and that page
    -- was consumed as the outstanding query's answer: banked twice, the real page never
    -- read, and stamped complete.
    local function rowIdentity(i)
        local _, _, count, _, _, _, _, minBid, _, buyout, _, _, _, _, _, _, itemId =
            GetAuctionItemInfo("list", i)
        return table.concat({ tostring(itemId), tostring(count), tostring(minBid),
            tostring(buyout) }, "|")
    end

    -- What the shared browse frame reads like right now: the (batch, total) pair plus
    -- the FIRST and LAST row of the batch. The pair alone is not enough — two adjacent
    -- pages of a large listing report the same one — and a single row is thin against
    -- the homogeneous runs mass-posting produces. It is still not proof against a run
    -- that spans a page boundary, which is why the refusal it drives is bounded (see
    -- SCAN_FRAME_RECHECKS). Nil when the frame is empty, since an empty frame correlates
    -- nothing (the same rule getAllPreBatch follows). Costs three C calls per check — one
    -- count and two row tuples — against the ~50 the readiness probe already spends.
    frameFingerprint = function()
        local batch, total = auctionItemCounts("list")
        batch = tonumber(batch) or 0
        if batch <= 0 then return nil end
        return table.concat({ tostring(batch), tostring(total),
            rowIdentity(1), rowIdentity(batch) }, "#")
    end
end

-- The frame still reads EXACTLY as it did the instant we issued this page's query,
-- so it is not our answer: a status change or a late item-info resolution re-fired
-- the global event over the page that was already there.
local function frameIsPreQuery(crawl)
    return crawl.preFrame ~= nil and frameFingerprint() == crawl.preFrame
end

-- Is the frame the crawl is about to TAKE the very page it already banked? Asked only
-- at the two take doors, and only over a frame frameIsPreQuery has just matched — so
-- the question is not "has the frame changed" (it has not) but "is the thing it never
-- stopped holding OURS".
--
-- Answered from the two things the crawl already tracks, so it costs no client call:
-- `framePage` is which of OUR page queries the shared frame currently holds the answer
-- to, and `bankedPage` is the last page finishScan actually banked. Equal means the
-- frame never moved off the page we have. A crawl that has banked nothing has no
-- `bankedPage` and answers false: page 0 against a leftover foreign browse is a
-- different hazard with a different guard (armPreFrame plus the bounded refusal), and
-- retracting there would drop rows the crawl has never seen rather than rows it has.
--
-- WHAT IT CANNOT TELL APART, stated because the trade turns on it. A mass-posted run
-- spanning a page boundary hands page N rows whose immutable cells are identical to
-- page N-1's, so the two hash the same and this answers true over a frame that really
-- did move. There is no observation that separates them — the rows ARE identical — and
-- the direction to be wrong in is settled by the guard one function away, which refuses
-- an oversized frame outright rather than risk "a duplicated listing being a supply
-- figure the ingest service cannot tell from a real one". Under-reporting a run of
-- identical listings is a smaller error than fabricating one, and the row count is what
-- the server's partial-grant floor is measured against.
local function frameIsBanked(crawl)
    return crawl.bankedPage ~= nil and framePage == crawl.bankedPage
end

-- Is the frame still the very one a take door already decided to RETRACT, for the very
-- page that decision was made about?
--
-- WHY THE DECISION HAS TO BE RE-ASKED AT ALL. `retractOnRepeat` used to live only on
-- the per-page work table, and every recovery path in this file DESTROYS that table and
-- rebuilds it from the take door's inputs: the readiness probe meeting a row the client
-- never resolved calls waitForAnotherListUpdate, which drops `scanWork` and arms a
-- recheck. The rebuild could not re-derive the flag, because the take door had already
-- consumed and nil'd `crawl.preFrame`, so `frameIsPreQuery` answered false and
-- `repeatFrame` restarted at false — and finishScan appended the banked page's rows a
-- SECOND time. Force-banked pages carrying cold rows are a state this file is built for
-- (noteColdRow), so the stall is ordinary, and past it the duplicate is deterministic.
--
-- AND WHY frameIsBanked ALONE CANNOT ANSWER IT. `framePage` is deliberately left naming
-- the page the frame really holds when a take retracts, so `frameIsBanked` still answers
-- true afterwards — but it answers true for the whole window BEFORE the real answer
-- arrives too, since `framePage` only advances when a frame is taken. Consulting it
-- bare at the recovery door would retract the genuine page the moment the server
-- delivered it: rows LOST, the opposite failure and the worse one.
--
-- So the carry is the frame's own FINGERPRINT, which separates the two: unchanged means
-- the probe is re-reading the same duplicate and the retract still stands; changed means
-- the answer arrived and this page is real. Nothing is spent taking the snapshot —
-- `crawl.preFrame` is that fingerprint, already computed and matched by the take door
-- one line earlier.
--
-- Keyed by page as well as by frame, and cleared wherever a new round trip is armed
-- (armPreFrame) and by the restart branch, so a decision can never outlive the page it
-- was made about.
local function frameIsRetracted(crawl)
    return crawl.retractFrame ~= nil
        and crawl.retractPage == crawl.page
        and frameFingerprint() == crawl.retractFrame
end

local function frameRechecks()
    return BBB.StoredBound(BBB.SCAN_FRAME_RECHECKS, 3)
end

-- Is the shared browse frame holding more rows than a PAGE can hold? Then it is not a
-- page's answer: it is the whole-market download this visit stopped waiting for,
-- landing late (see unparkCrawlAfterDownload, which hands the listing back on a wait
-- that ran out). Taken as a page it is APPENDED to the pages already banked and its
-- whole batch added to `seen`, which then trips the advertised total and finishes the
-- sweep as a walk: measured at 400 rows exported over a 300-row listing, 100 of them
-- duplicates, stamped complete and stored — a duplicated listing being a supply figure
-- the ingest service cannot tell from a real one.
--
-- A NAMED PREDICATE BECAUSE THE ROUND TRIP HAS TWO DOORS, and the rule is a property of
-- the FRAME rather than of whichever one happens to read it. It sat inline in
-- OnPagedListUpdate alone until 2026-08-24 while pagedPageRecheck — the timer that
-- reads the SAME frame for the SAME purpose ~intervalSeconds() later — reached
-- beginPageWork with no width test at all. The event door's refusal deliberately
-- disarms nothing, so a recheck chain already pending when the download landed fired
-- straight into the frame the event door had just refused, and consumed it. That is the
-- same mistake in a new coordinate — scoping an integrity rule to a door instead of to
-- the property it protects — as the one OnAuctionListUpdate's page-bound arm records
-- ("SCOPED BY THE PROPERTY IT PROTECTS").
--
-- The bound is what a page can HOLD — the client's own page size, or the widest page
-- this crawl has actually been handed, whichever is larger. The second half is what
-- keeps the guard honest on a client this file has not met: page 0 is a full page on
-- any listing longer than one, so the first banked page measures the real page size,
-- and a client whose pages are wider than the global claims can never be refused its
-- own answers.
--
-- A listing shorter than one page cannot be told apart this way, and does not need to
-- be: there the download and page 0 are the same rows.
--
-- And ONLY once a page has been banked to measure by. Before that the bound is the
-- client's global alone, and on a client that does not publish one it is the 50 a TBC
-- client happens to use — so a client whose pages hold more would have its very FIRST
-- answer refused, measure nothing, and read nothing at all: the crawl refusing its own
-- answers, which is the failure this guard exists to prevent. Nothing is lost by
-- standing the guard down for the first page: the harm it prevents is a whole-market
-- frame APPENDED to pages already banked, and with none banked a download taken as page
-- 0 is the listing, once, and the walk finishes on it. `pageBatchSeen` is set by the
-- first banked page (finishScan), so the guard arms itself with the client's real page
-- size the moment there is something to protect.
--
-- "Something to protect" is the pages the crawl HOLDS, not the pages this visit banked.
-- A crawl picked up from a checkpoint begins holding its predecessor's pages
-- (restoreResumePoint), and until it banks one of its own it has measured nothing — a
-- bound keyed on this visit's own measurement would sit disarmed over exactly the prefix
-- a late whole-market frame would be appended to. So the checkpoint carries the page
-- size the earlier visit measured, and the guard stands whenever the crawl carries
-- pages, on the best bound it has.
--
-- Both callers ask ONLY where the frame would be taken as a page (no scanWork).
-- Mid-traversal the same frame is the listing moving under an extraction already reading
-- rows out of it, and the interruption bound answers that on a budget of its own:
-- discard the half-read page and ask for it again.
local function frameIsWiderThanAPage(crawl, batch)
    if not (crawl.pageBatchSeen or (crawl.pagesSeen or 0) > 0) then return false end
    return (tonumber(batch) or 0) > math.max(crawl.pageBatchSeen or 0, pageRowLimit())
end

-- RECORDED, because this is one of the two answers to the question the visit record
-- exists for. A whole-market frame arriving at either door is a download that DID come
-- back — after this visit stopped waiting for it — which is a different fact from one
-- that never came, and the difference is what says whether SCAN_GETALL_WAIT is sized
-- correctly for this realm.
--
-- ITS OWN FIELDS, and gated on the visit having actually BID. Until 2026-08-19 this
-- overwrote `getAllOutcome` with "late-refused" under the guard `visitSprintDone`, and
-- all three parts of that were wrong. The overwrite destroyed the terminal outcome — the
-- record could say how the wait ended OR that a frame came late, never both. It stamped
-- no time, so `lateArrival - getAllIssuedAt`, the whole of what #292 has to decide on,
-- was not expressible. And `visitSprintDone` does not mean "we asked for a download":
-- bidWholeMarketDownload latches it ahead of the preference and sanction checks, and the
-- sprint's own time bound latches it too — so a second auction-house addon's getAll
-- landing on a visit that never bid was filed as evidence about ours.
--
-- `downloadSpent` plus a recorded `getAllIssuedAt` is what "we asked and stopped
-- waiting" actually reads as, and both are already on hand.
local function noteLateWholeMarketFrame(batch)
    local record = visitLog()
    if downloadSpent and record and record.getAllIssuedAt then
        noteVisit("getAllLateAt", BBB:ServerNow())
        noteVisit("getAllLateBatch", tonumber(batch) or 0)
    end
end

-- Arm the correlation snapshot for the page we are ABOUT to ask for. Called by BOTH
-- query sites — StartScan's page-0 query and pagedTick's every-page query — because a
-- snapshot armed at only one of them leaves the other's round trip unguarded, and
-- page 0 is precisely where a leftover browse lives: the player filters, we ask for
-- page 0, a re-fire over their results arrives before the server answers, and their
-- filtered search is exported as the market's first page.
--
-- Armed only when the frame holds a page OTHER than the one we are about to ask for.
-- Re-asking for the page already displayed — a restart, or a rescan of a market that
-- did not move — must still accept an identical answer.
--
-- frameChecks bounds the PRE-ANSWER refusals alone: the two frameIsPreQuery arms
-- (here in OnPagedListUpdate and in pagedPageRecheck) that read a frame still
-- holding the previous page. The mid-extraction interruption loop carries its own
-- budget in midPageChecks, so nothing about this reset site may be reasoned about
-- as that loop's bound.
--
-- Reset only where a snapshot is actually armed, which is where this budget
-- genuinely begins: frameChecks can only ever be spent while a preFrame armed here
-- is live, and a same-page re-arm leaves preFrame nil, so an inherited count is
-- unspendable until the next DIFFERENT page arms a snapshot of its own and
-- refreshes it. The restart branch zeroes it explicitly for the one case this
-- cannot reach — a restart re-asks for page 0 against a frame that may already hold
-- it, so no arm fires and no refresh would happen.
local function armPreFrame(crawl)
    crawl.preFrame = nil
    -- A query is going out, so no earlier take's retract decision can describe what
    -- comes back. Cleared here rather than at the take doors because the decision has
    -- to outlive the work table it was made for (frameIsRetracted) and a round trip is
    -- the exact boundary past which it stops being true.
    crawl.retractPage, crawl.retractFrame = nil, nil
    if framePage ~= crawl.page then
        crawl.frameChecks = 0
        crawl.preFrame = frameFingerprint()
    end
end

-- Which auction house is this realm actually running? Blizzard's own Classic
-- UIParent picks the stack at RUNTIME — AuctionFrame_LoadUI loads
-- Blizzard_AuctionUI (the legacy QueryAuctionItems / AUCTION_ITEM_LIST_UPDATE
-- pair this file speaks) when IsUsingLegacyAuctionClient() is true and
-- Blizzard_AuctionHouseUI (C_AuctionHouse) otherwise. The legacy globals stay
-- EXPORTED on a client running the modern house, so symbol presence answers "does
-- this build export it", never "is this system live here": without the predicate
-- the scanner queried into a void, no list-update ever followed, the budgets
-- drained in silence, and the client answered the deprecated call with a modal the
-- player had to dismiss by hand on every single visit. An absent predicate means a
-- client old enough that legacy is the only auction house there is.

-- WoW: Forever, and the ONE question this file asks about it. Everything the
-- stand-down below does hangs off this and off nothing else — never BBB.IS_RETAIL,
-- never BBB.IS_CLASSIC — because Forever runs the MODERN engine with Classic
-- content: its binary is the retail beta's, it compiles in the modern UI systems,
-- and its WOW_PROJECT_ID may therefore read MAINLINE on a client whose interface
-- number is 16001. The project-id flags cannot separate it from Retail and the
-- version slug can, so the slug is what this file reads.
--
-- pcall'd and type-guarded like every other cross-file accessor read here: this is
-- consulted from `/bbb scan`, the one handler AceConsole does not wrap.
local function foreverClient()
    local f = BBB.GetGameVersion
    if type(f) ~= "function" then return false end
    local ok, version = pcall(f, BBB)
    return ok and version == "forever"
end

-- Whether this client's scan lane is the REPLICATE lane, asked of that lane: its
-- `replicateLaneSupported` is the one place the question is decided, so a client that
-- gains the lane reaches it here without a change to this file. Where the lane is not
-- loaded (the Vanilla and TBC TOCs) the answer is the Forever reading above, which is what
-- this file asked before the lane published one — so no client's answer moves.
local function replicateLane()
    local f = BBB.ReplicateLaneSupported
    if type(f) ~= "function" then return foreverClient() end
    local ok, supported = pcall(f, BBB)
    return ok and supported == true
end

-- Whether the LEGACY auction house is the house this client has. The crawl, the
-- whole-market download and every query in this file need it, and `StartScan` /
-- `OnAuctionHouseShow` refuse outright without it.
--
-- FOREVER IS REFUSED FIRST, and it is the one case the reading below gets BACKWARDS.
-- An absent `IsUsingLegacyAuctionClient` has always meant "a client old enough that
-- legacy is the only auction house there is" — the right call for a 2019 Classic
-- build, which shipped the legacy house and no discriminator for it. Forever is the
-- opposite client presenting the identical shape: it ships `Blizzard_AuctionHouseUI`
-- and NOTHING ELSE — no `QueryAuctionItems`, no `Blizzard_AuctionUI`, no
-- discriminator to publish because there is nothing for one to discriminate — so the
-- absence that means "legacy only" on an old client means "modern only" on this one.
-- Left alone, every entry point here would answer true, issue a query against a
-- global that is nil, and take the raise; `ReplicateScan.lua` owns the lane instead
-- (decision D7).
--
-- The version check is the WHOLE of the change: no other client's answer moves, and
-- the absent-predicate reading stays exactly what it was for the five Classic
-- flavors this file has always run on.
local function legacyAuctionClient()
    if foreverClient() then return false end
    if auctionScriptDeprecated then return false end
    local f = _G.IsUsingLegacyAuctionClient
    if type(f) ~= "function" then return true end
    local ok, legacy = pcall(f)
    if not ok then return true end
    return legacy and true or false
end

-- Core's /bbb status asks this before printing a last-scan segment: on a
-- modern-auction-house realm no scan lane exists, and "last scan: never" would
-- imply the scanner ran. Method (not the local) because Core must also work on
-- TOCs that do not load this file and feature-detects it.
--
-- IT ASKS "IS THERE A SCAN LANE", NOT "IS THE LEGACY HOUSE HERE", and on Forever
-- those two answers part company for the first time. Every consumer of this
-- predicate renders a REFUSAL from a false answer — Collectors prints the
-- modern-auction-house cue on the visit, `/bbb status` and the panel's verdict
-- render `NotScannableText`, AHSearch withholds its shape proof — and on Forever
-- all of that would be false: the client has a whole-market lane, it is simply not
-- this file's. So the disjunction is not a widening, it is what stops the stand-down
-- announcing itself as a dead client on every auction-house visit.
function BBB:IsAuctionHouseScannable()
    return legacyAuctionClient() or replicateLane()
end

-- ── A neutral house is a market of its own ──────────────────────────────────
--
-- Booty Bay, Gadgetzan and Everlook each run one cross-faction auction house, separate
-- from both faction houses and much smaller than either. Everything this file writes is
-- keyed `<Realm>-<playerFaction>`, so a sweep there was stored, uploaded and priced as
-- the player's FACTION market: a complete walk of a few hundred neutral listings
-- replaced that realm's faction export, fed its scan-fresh tooltip prices, and could
-- earn its three-hour window; and a cursor parked at a capital auctioneer was picked up
-- at a neutral one, stitching the two listings into one envelope. The wire faction enum
-- is {Alliance, Horde}, so there is no key a neutral market could honestly be stored
-- under either — the lane stands down for the visit instead.
--
-- THE READING. The legacy clients export `GetAuctionHouseDepositRate()`, the deposit
-- rate of the OPEN house (runtime dumps of Era 1.15.9 and Anniversary 2.5.6; absent on
-- Retail). The faction houses answer 5, and a neutral house charges five times the
-- faction deposit — 25 — which is the value community auction addons branch on for
-- exactly this question. `UnitFactionGroup("npc")` is the auctioneer (Blizzard's own
-- legacy auction frame reads the "npc" unit for its portrait on show); a goblin
-- auctioneer's faction has no faction group and answers nil.
--
-- FAIL-SAFE, which is the whole design. Only a POSITIVE neutral reading stands the lane
-- down: the rate is exactly the neutral one AND the auctioneer is not positively of the
-- player's own faction (the NPC reading can veto a neutral rate, never promote an
-- unreadable one). No API, a raise, a non-number, any other value: "cannot tell", and
-- the lane behaves exactly as it did before this reading existed, because standing a
-- faction house down would cost the realm its only local reading. Both values are
-- worth confirming in a live client; see the rate constants.
--
-- Scoped in a block: this file's main chunk runs close to Lua's 200-local ceiling (the
-- row-cap block at the top of this file), so the two rate constants cost it nothing and
-- only the reader does.
local readAuctionHouseKind
do
    local FACTION_HOUSE_DEPOSIT_RATE = 5
    local NEUTRAL_HOUSE_DEPOSIT_RATE = 25
    readAuctionHouseKind = function()
        local ok, rate = BBB.ClientCallAll(_G.GetAuctionHouseDepositRate)
        if not ok or type(rate) ~= "number" then return nil end
        if rate == FACTION_HOUSE_DEPOSIT_RATE then return "faction" end
        if rate ~= NEUTRAL_HOUSE_DEPOSIT_RATE then return nil end
        local mine = BBB.ClientCall(_G.UnitFactionGroup, "player")
        if (mine == "Alliance" or mine == "Horde")
            and BBB.ClientCall(_G.UnitFactionGroup, "npc") == mine
        then
            return nil
        end
        return "neutral"
    end
end

-- Whether the auction house open in front of the player is a NEUTRAL one, by the
-- positive reading above; false when it is a faction house, when the client cannot
-- say, and when no house is open. For the surfaces that explain why no scan runs.
function BBB:IsNeutralAuctionHouse()
    return ahOpen == true and auctionHouseKind == "neutral"
end

-- The ONE fact this file owns that the shared generation ladder cannot see, split
-- out from the predicate above so the ladder can read it WITHOUT inheriting the
-- crawl's fallbacks. AUCTION_HOUSE_SCRIPT_DEPRECATED is the client telling us the
-- legacy auction script is gone on this realm, which is a positive answer about the
-- HOUSE and not about this file's ability to crawl it; everything else
-- legacyAuctionClient decides ("no discriminator means an old client, so legacy")
-- is a crawl decision and stays there. Constants.lua's rung 1 reads this and only
-- this, so an absent or raising discriminator now falls through to the rungs that
-- were written for it instead of being answered by the crawl's own default.
function BBB:AuctionScriptDeprecated()
    return auctionScriptDeprecated
end

-- Every scheduled turn runs inside a bare C_Timer.After closure. Unlike the
-- AceEvent handlers (safecalled) and the Collectors fan-out (pcalled), a Lua error
-- in one of these aborts the turn, the global error handler eats it, and NOTHING
-- reschedules — scanInProgress stays true with an empty timer queue, i.e. the same
-- wedge SCAN_RESPONSE_TIMEOUT exists to prevent. Degrade the visit to "no export"
-- rather than "scanner dead and /bbb scan refusing".
-- The containment itself, split out from the SCHEDULING of it (2026-08-22). Every turn
-- of this state machine used to reach it through a timer, and the split is what lets a
-- turn driven by something else — the sprint's OnUpdate ready edge, which is not a
-- timer — carry exactly the same recovery. An unprotected raise inside an OnUpdate
-- script propagates into the client's own frame dispatch, which is the one place this
-- file must never let one go.
local function runGuarded(fn)
    local wasManual = scanIsManual
    -- The verdict below belongs to a sweep that DIED, so only a turn that had one
    -- in flight may write it. Not every guarded turn does: the automatic-start
    -- retry chain runs precisely BECAUSE no scan is running (the throttle was busy
    -- at the open instant), and the StartScan it routes through reads the client's
    -- CanSendAuctionQuery unprotected — so a client that throws from the gate
    -- raises here having queried nothing and begun nothing. "scan stopped — no
    -- listings were read" over a visit that never issued a query describes a sweep
    -- that does not exist, where the panel's pre-scan sentence is simply true.
    --
    -- Read BEFORE the turn, because abandonScan below clears the flag; the
    -- finishers clear it too, but they do so BEFORE the work that can raise
    -- (StoreExport, the store report), so a getAll that throws on its way to disk
    -- is still a sweep that was in flight and still owes the surfaces a verdict.
    local wasRunning = scanInProgress
    if pcall(fn) then return end
    -- The sweep DIED; it did not read an empty auction house. Run before
    -- abandonScan below, which drops the very rows the salvage banks — the same
    -- ordering OnAuctionHouseClosed keeps, and for the same reason.
    local salvaged = wasRunning and salvageFailedSweep()
    abandonScan()
    -- BOTH conditions, and `wasRunning` is the one that was missing. `scanIsManual`
    -- is SWEEP-scoped state that no finish clears, so after any /bbb scan it stays
    -- true until the next sweep's commit block overwrites it — and the retry chain
    -- runs in exactly that gap, having begun nothing. A turn that raised there was
    -- therefore told the player "scan failed, so nothing was saved" about a sweep
    -- that did not exist, on the AUTOMATIC path, which reports nothing but a stored
    -- capture. The record two lines up already asks this question; the sentence
    -- beside it is a claim about the same sweep and gets the same answer.
    --
    -- AND A THIRD CONDITION since the salvage landed (#291): "nothing was saved"
    -- was true BY CONSTRUCTION while the guard discarded whatever the sweep held,
    -- and a salvaged sweep makes it false. Worse than false — the salvage's own
    -- store report has just printed "N listings captured" one line above, so a
    -- manual sweep read both claims in the same second. The player is left with
    -- the capture line, which names what reached disk and the sync it still owes;
    -- the panel names the ending (Core's ScanOutcomeText), and the visit record
    -- and the envelope both carry "sweep-failed" for a diagnosis later.
    if wasRunning and wasManual and not salvaged then
        BBB:Print(BBB.LocaleLabel("SCANMSG_SCAN_FAILED",
            "Scan failed, so nothing was saved. /bbb scan to retry."))
    end
end

-- The timer half, and the one place this file schedules anything.
--
-- C_Timer was the fourth bare read (see the contained readers at the top of the
-- file): absent it raised, and every hostile shape a co-resident addon can leave —
-- a table with no `After`, a scalar, a function, a callable table — raised too, out
-- of an ordinary auction-house visit.
--
-- The degradation is to run the turn INLINE, which is the one runGuarded's
-- containment already expects, but NOT recursively. A turn typically schedules the
-- next one, so a plain inline call nests one C frame per turn and a 40,000-row sweep
-- would hit the interpreter's C-call ceiling — the raise MOVED rather than removed.
-- The queue below is a trampoline: a re-entrant schedule appends and returns, and the
-- outermost call drains in a loop at constant depth. Order is preserved (FIFO), which
-- is as close to the timer's own ordering as a client with no timer can get; DELAYS
-- are not, because there is nothing left to wait on — a watchdog therefore fires at
-- once and ends the visit, which is the correct ending for a client this broken.
--
-- ONE TURN, ONE RUN, whichever copy arrives first. A raise out of `After` does not
-- prove the turn was never queued: a co-resident addon's hook can queue the callback
-- and THEN raise, and running the turn inline as well left two live copies of it —
-- measured, a ten-listing crawl queried pages 0,1,1,2,3,4,5,5,6,6,7,7,8,8,9 and
-- exported five of its ten rows while its counters said it had walked the listing.
-- So both copies share a one-shot latch. The inline copy runs first and wins it; the
-- queued one, if the hook did queue it, finds it spent and does nothing. What the
-- latch cannot give back is the DELAY the inline copy ignores: on a client whose hook
-- always raises, a paced wait spins the inline drain to SCAN_INLINE_TURN_MAX and the
-- sweep ends visibly through runGuarded with its rows salvaged, where the double run
-- lost them silently.
--
-- (The drain's state is scoped in a block for the local ceiling the row-cap block at
-- the top of this file describes.)
local scheduleGuarded
do
    -- How many turns one inline drain will run before the sweep gives up. Not a
    -- tunable and deliberately not readable from AppData.lua: it bounds a degraded
    -- mode nobody configures, and the only thing a lever here could do is lengthen a
    -- livelock.
    local SCAN_INLINE_TURN_MAX = 5000
    local inlineTurns, inlineDraining = {}, false

    scheduleGuarded = function(delay, fn)
        local spent = false
        local function once()
            if spent then return end
            spent = true
            fn()
        end
        local timer = rawget(_G, "C_Timer")
        local after = type(timer) == "table" and timer.After or nil
        if type(after) == "function"
            and pcall(after, delay or 0, function() runGuarded(once) end) then
            return
        end
        inlineTurns[#inlineTurns + 1] = once
        if inlineDraining then return end
        inlineDraining = true
        local drained = 0
        while #inlineTurns > 0 and drained < SCAN_INLINE_TURN_MAX do
            local turn = table.remove(inlineTurns, 1)
            drained = drained + 1
            runGuarded(turn)
        end
        -- The cap was reached, so this is a chain that re-arms without progressing.
        -- Drop what is queued and end the sweep the way every other unrecoverable turn
        -- ends here, rather than spinning the client's frame.
        --
        -- DROPPING THE QUEUE IS ONLY HALF THE ANSWER, and it was the half this had. A
        -- cleared queue leaves `scanInProgress` true with nothing left that could ever
        -- re-arm — the SILENT wedge this file's whole recovery apparatus exists to
        -- prevent, arrived at from the one direction that produces no error to catch.
        -- So the ending goes through `runGuarded`, which is the file's ONE ending for
        -- a turn that cannot be recovered: it salvages whatever the sweep banked,
        -- abandons the crawl, notifies the surfaces, and tells a MANUAL sweep what
        -- happened. A raise is how a caller asks for that ending, so this asks with
        -- one.
        --
        -- The flag comes down and the queue empties BEFORE it runs: the ending may
        -- schedule (the salvage's store report does), and a schedule made while the
        -- drain still believes it is running would be appended to a queue nothing is
        -- draining any more.
        local capped = #inlineTurns > 0
        for i = #inlineTurns, 1, -1 do inlineTurns[i] = nil end
        inlineDraining = false
        if capped then
            runGuarded(function()
                error("inline turn budget spent: a scan turn re-armed "
                    .. SCAN_INLINE_TURN_MAX .. " times without progressing", 0)
            end)
        end
    end
end

-- Every AH query WE issue goes through here so the foreign-query hook can ignore
-- our own calls. The flag is cleared synchronously — hooksecurefunc runs the hook
-- before this returns, while the flag is still set — and under a PROTECTED call,
-- because a post-hook does NOT run when the hooked function raises: an unprotected
-- raise would latch the flag true for the rest of the session and every later
-- PLAYER query would then be classified as ours, feeding a filtered browse into
-- the scan state machine. Returns whether the query actually went out; a raise
-- means it did not, and the caller must not wait for a response to it.
local function selfQuery(...)
    if not _G.QueryAuctionItems then return false end
    selfQueryInFlight = true
    -- D-F.2's self-query marker, raised alongside the latch above and lowered in the
    -- SAME protected span. The latch is this file's own "not the player"; the depth
    -- is the ADDON-WIDE one, read by AHCoordinator.lua's mirror hook so a crawl page
    -- never parks the coordinator and a coordinator search is never charged to this
    -- file's player bucket. Declared in AHCoordinator.lua, which ships on every
    -- flavor; read defensively here so this file still works on a build whose
    -- coordinator failed to load.
    BBB.AH_SELF_QUERY_DEPTH = (tonumber(BBB.AH_SELF_QUERY_DEPTH) or 0) + 1
    local issued = pcall(QueryAuctionItems, ...)
    BBB.AH_SELF_QUERY_DEPTH = math.max(0, (tonumber(BBB.AH_SELF_QUERY_DEPTH) or 1) - 1)
    selfQueryInFlight = false
    -- The crawl has had its turn. Cleared HERE, at the only place a query of ours
    -- actually leaves, rather than where one is scheduled: the debt this settles is
    -- "a query went out", and a tick that ran but re-parked for pacing settles
    -- nothing. See turnOwed in OnForeignAuctionQuery.
    if issued then
        if pagedCrawl then pagedCrawl.turnOwed = false end
        autoStartTurnOwed = false
    end
    return issued
end

-- Forward declarations (mutually referenced below).
local processScanWork
local finishPagedSweep
-- Forward-declared for the same reason finishPagedSweep is: the two teardown handlers
-- (OnAuctionHouseClosed and OnPlayerLogout) are defined above it and each has to be
-- able to settle a landed download's traversal, which is the second lane that can hold
-- unwritten rows.
local finishGetAllScan
-- And the settle that fans out to both of them, for the THIRD teardown: the
-- deprecated-script kill switch is defined above it too, and skipping the settle was
-- the one place a sweep's rows were dropped rather than banked (D-07).
local settleUnwrittenRows
local schedulePagedTick
local pagedTick
local schedulePagedPageRecheck
local pagedPageRecheck
local scheduleStartRetry
local autoStartRetry
local scheduleResponseTimeout
-- The store report and the retirement's settle, both reached from handlers defined
-- above them (OnForeignAuctionQuery and the failed-turn salvage).
local reportStoreOutcome
local settleOnRetiredCrawl

-- The download this crawl bid for is INVALIDATED — a foreign query filled the very
-- frame its answer would have arrived in, so whatever comes back is not ours. Clears
-- the wait and leaves the crawl to whichever caller is already deciding what happens
-- to it; unlike unparkCrawlAfterDownload below, this schedules nothing and says
-- nothing, because the caller owns both.
local function abandonDownloadWait(crawl, outcome)
    if not crawl or not crawl.awaitingDownload then return false end
    crawl.awaitingDownload = nil
    visitSprintDone = true
    noteVisit("getAllOutcome", outcome)
    noteVisit("getAllEndedAt", BBB:ServerNow())
    getAllPreBatch, getAllPreTotal = nil, nil
    scanEventCount = 0
    getAllFrameChecks = 0
    readinessResume = nil
    getAllRowPool = nil
    -- The poll chain's single-chain guard, retired with the chain it belongs to. Safe
    -- today only because this function's one caller bumps the generation first, which
    -- is exactly the kind of "safe because of what the caller happens to do" that a
    -- second caller inherits as a stuck guard — and a stuck guard means every re-arm
    -- site is refused for the rest of the sweep.
    getAllRecheckScheduled = false
    -- The sweep is a crawl again, and the envelope it eventually writes must say so.
    currentScanType = "partial"
    return true
end

-- The whole-market download this crawl bid for did not arrive. HAND THE LISTING BACK
-- to the crawl that was parked waiting for it, at the cursor it parked on, at the
-- polite pace, for the rest of the visit. Returns whether an unpark actually
-- happened.
--
-- WHAT THIS REPLACED, and why the replacement is smaller. Until 2026-08-18 the
-- download was the FIRST thing a visit did, so a download that read nothing left the
-- visit holding nothing at all — and the recovery had to CONSTRUCT a crawl, from page
-- 0, on a guess about whether an auction house was even open. Every fail-closed guard
-- that function carried (ahOpen, legacyAuctionClient, a re-derived region) existed to
-- make that guess safe. There is no guess left: the crawl pre-exists, it has already
-- read six hundred rows through this very auction house, and its cursor, region and
-- rows are all sitting on the table this function unparks.
--
-- ONE unpark per visit, because there is one bid per visit (see downloadSpent): the
-- crawl never bids again, so `sprintDone` is latched here rather than re-derived. That
-- is deliberate and is the polite half of the sprint's bargain — a visit gets its fast
-- opening once, and what follows a download that did not come is the ordinary crawl at
-- the ordinary floor.
--
-- The DOWNLOAD's state is retired here rather than left to expire: the sweep is a
-- crawl again, and nothing about the query that failed may reach it. The generation is
-- deliberately NOT bumped — the crawl's own pending work (a page recheck chain, its
-- response watchdog) was already quiesced when it parked, and bumping would cancel the
-- tick this function schedules.
local function unparkCrawlAfterDownload(outcome)
    local crawl = pagedCrawl
    if not crawl or not crawl.awaitingDownload then return false end
    crawl.awaitingDownload = nil
    -- The sprint is over for this visit whatever happens next; see above.
    visitSprintDone = true
    noteVisit("getAllOutcome", outcome)
    noteVisit("getAllEndedAt", BBB:ServerNow())
    -- The sweep is a CRAWL again, and both of these say so. `currentScanType` is what
    -- StoreExport stamps the envelope with, so a crawl left labelled "getAll" by the
    -- bid would put a stitched page walk on the wire as a whole-market download — the
    -- one thing the enum exists to tell apart. `scanInProgress` is restored because
    -- finishGetAllScan clears it on its way in, and one of this function's two callers
    -- is that finisher.
    currentScanType = "partial"
    scanInProgress = true
    currentScanRegion = currentScanRegion or crawl.region
    scanWork = nil
    scanEventCount = 0
    getAllFrameChecks = 0
    getAllPreBatch, getAllPreTotal = nil, nil
    getAllRecheckScheduled = false
    readinessResume = nil
    getAllRowPool = nil
    -- The download's query is the last one this visit actually sent, so the crawl's
    -- next page waits the polite interval like any other.
    crawl.lastQueryAt = nowSeconds()
    -- Nothing is ours until that query goes out; pagedTick clears this immediately
    -- before it arms the correlation snapshot and queries.
    crawl.parked = true
    releasePageRecheck(crawl)
    schedulePagedTick(scanGeneration, crawlPageInterval(crawl))
    -- Manual only, like every other mid-sweep line: the automatic trigger announces a
    -- stored capture and nothing else.
    if scanIsManual then
        BBB:Print(BBB.LocaleLabel("SCANMSG_GETALL_FALLBACK",
            "The full download read nothing; reading the auction house page by page instead."))
    end
    notifyScanState()
    return true
end

function BBB:InitScanner()
    -- THE FOREVER LANE IS WIRED FIRST, before anything below can raise.
    --
    -- On that client this file is the stood-down one and `ReplicateScan.lua` is the
    -- ONLY scan lane there is, so it may not be hostage to the legacy wiring's
    -- survival: every registration below reads a client global or an event name that
    -- a modern-only build is not obliged to publish, and `RegisterEvent` RAISES on an
    -- unknown event. InitScanner runs inside Core's step() pcall, so such a raise is
    -- swallowed — and the observable result would be a Forever client that quietly
    -- never scans.
    --
    -- It rides THIS step rather than a wiring step of its own because the gate is
    -- exactly the same one: Core reaches InitScanner only under ScanSweepAllowed
    -- (Bridge.lua: the consent a revocation withdraws, which also clears
    -- db.global.exports, or an install running without the desktop app), and the
    -- replicate lane writes through the same StoreExport into the same tables. One
    -- gate, one entry, and the two lanes open and close together.
    --
    -- pcall'd rather than trusted, on the rule this file applies to every other
    -- cross-file call: a raise in the Forever lane must not cost the legacy wiring
    -- either, and on the five Classic flavors the method is simply nil.
    if type(self.InitReplicateScan) == "function" then
        pcall(self.InitReplicateScan, self)
    end
    -- Observe queries we did NOT issue so the crawl can step aside for the player.
    -- hooksecurefunc is post-hook only (it cannot block or alter the call), so it
    -- never interferes with the game's own auction UI. The real hooksecurefunc
    -- ASSERTS its target is a function, so a client without the legacy API would
    -- throw here. Blizzard removed this exact API once already (Retail 8.3.0);
    -- check for it rather than assume it.
    --
    -- FIRST, ahead of every registration below, and the flag is set only once the
    -- hook is actually installed. InitScanner runs inside Core's step() pcall, so a
    -- raise anywhere in this function is swallowed — and a raise in a RegisterEvent
    -- call ordered BEFORE the hook left the worst possible state: fully event-wired
    -- and scanning on AUCTION_HOUSE_SHOW with the one defence that keeps a player's
    -- filtered browse out of the getAll state machine never installed. Ordering the
    -- hook first makes that state unreachable; latching the flag after the call
    -- means a later re-init can still repair a failed install.
    if not scannerHookInstalled and _G.hooksecurefunc
        and type(_G.QueryAuctionItems) == "function" then
        -- pcall the body: this is the one cross-addon boundary the scanner owns, and
        -- an error raised here would propagate into Blizzard's (or another addon's)
        -- QueryAuctionItems call frame. Collectors.DispatchEvent pcalls every
        -- listener for the same reason.
        --
        -- THE FILTERS are forwarded (they were not, before). A hooksecurefunc
        -- post-hook receives the original call's arguments, and they carry the one
        -- signal that separates a person's search from a machine's sweep — see
        -- queryIsFiltered. Every filter is passed, not just the name: a player can
        -- search by category, level range, rarity or usability without typing
        -- anything, and reading the name alone would call those a crawl.
        --
        -- `page`, `getAll` and `exactMatch` are deliberately NOT passed. Paging is
        -- what a sweep and a browse have in common rather than what tells them
        -- apart, exactMatch qualifies a name we already read, and an unread
        -- parameter is an invitation to start depending on one. Positions are this
        -- file's own QueryAuctionItems signature (see selfQuery's call sites).
        hooksecurefunc("QueryAuctionItems", function(
            queryName, minLevel, maxLevel, _page, isUsable, qualityIndex,
            _getAll, _exactMatch, filterData)
            pcall(BBB.OnForeignAuctionQuery, BBB,
                queryName, minLevel, maxLevel, isUsable, qualityIndex, filterData)
        end)
        scannerHookInstalled = true
    end
    -- Repair oversized legacy stores before the next SavedVariables flush.
    self:PruneExports()
    -- AND THEN PRICE FROM WHAT SURVIVED IT. AceAddon runs OnEnable at PLAYER_LOGIN,
    -- which is both the first point this client can name its own realm and the
    -- first point after a /reload — so this is where the scan-fresh source comes
    -- back beside the export it describes. AFTER the prune, deliberately: a
    -- snapshot rebuilt from an envelope the prune then evicted would price a market
    -- off a file that no longer holds it.
    --
    -- It rides InitScanner rather than Core's own step list because this source is
    -- Scanner.lua's, whole: the file does not load on Retail, which cannot
    -- scan, and Core reaches InitScanner only under ScanSweepAllowed — the consent a
    -- revocation withdraws (clearing db.global.exports and the standalone store with
    -- it), or a standalone install's own lane. So the source and the data it describes
    -- open and close together without a second gate to keep in step.
    --
    -- THE KEY MEMO IS DROPPED FIRST, on the rule Bridge applies to its own: a memo is
    -- valid for one addon load, because faction and realm are fixed for a character
    -- session and switching either means a fresh load. `OnEnable` can nevertheless run
    -- again within one load (a disable/enable), and that is the one moment identity
    -- may legitimately differ from what a previous enable memoized — so the memo is
    -- re-minted here rather than trusted across it.
    scanKeyMemo = nil
    rebuildScanPrices(true)
    -- AUCTION_HOUSE_SHOW is fanned out via Collectors (OwnedAuctions listens too).
    self:AddEventListener("AUCTION_HOUSE_SHOW", "OnAuctionHouseShow")
    self:RegisterEvent("AUCTION_HOUSE_CLOSED", "OnAuctionHouseClosed")
    -- OUR OWN FRAME for the one event the whole sweep depends on, rather than
    -- AceEvent's shared dispatch frame (2026-08-22).
    --
    -- AceEvent multiplexes every consumer in the session onto ONE frame, and
    -- `GetFramesRegisteredForEvent("AUCTION_ITEM_LIST_UPDATE")` hands that frame to
    -- anybody who asks — including addons that unregister the event on every frame in
    -- the UI for the duration of their own full scan, which is a real shipped pattern
    -- (cited in docs/addon-design.md, never named here). Registering here changes
    -- nothing about whether that can happen to us; what it changes is that it happens
    -- to US ALONE rather than to every AceEvent consumer in the session at once, and
    -- that the condition becomes cleanly detectable — see the contention check in the
    -- response watchdog, which counts what reaches THIS frame.
    --
    -- We deliberately do NOT defend by re-registering on a timer. That is an arms race
    -- over a shared resource and would fight the other addon's own restore; every
    -- politeness rule in this file exists to refuse exactly that trade. And we never
    -- touch another frame's registrations, whatever is done to ours.
    --
    -- UNNAMED, idempotent, and created lazily: re-running InitScanner reuses the frame
    -- rather than leaving a second one registered.
    if not listUpdateFrame and type(_G.CreateFrame) == "function" then
        local ok, frame = pcall(_G.CreateFrame, "Frame")
        if ok and type(frame) == "table" and type(frame.RegisterEvent) == "function"
            and type(frame.SetScript) == "function"
        then
            -- THROUGH runGuarded, and that is not optional. Moving this event off
            -- AceEvent took its PROTECTED dispatch with it: a raw OnEvent script runs
            -- inside the client's own frame loop, so an unprotected raise anywhere in
            -- the list-update path — the crawl's, the download traversal's, ours —
            -- would propagate out of this addon entirely. Every other turn of this
            -- state machine already runs inside that containment; owning the frame
            -- means owning this too.
            frame:SetScript("OnEvent", function()
                runGuarded(function()
                    BBB:OnAuctionListUpdate("AUCTION_ITEM_LIST_UPDATE")
                end)
            end)
            -- PROTECTED, and the event name is why: `RegisterEvent` RAISES on one the
            -- client does not publish, and this function does not return after wiring
            -- the Forever lane above — so on a modern-only build (Forever ships
            -- `Blizzard_AuctionHouseUI` alone, and `AUCTION_ITEM_LIST_UPDATE` appears
            -- nowhere in that client's UI source) a bare call here would abandon
            -- InitScanner inside Core's step() pcall and silently cost the three
            -- registrations BELOW it. The handle is taken only on success, so a refusal
            -- falls through to the fallback exactly as a client with no `CreateFrame`
            -- does.
            if pcall(frame.RegisterEvent, frame, "AUCTION_ITEM_LIST_UPDATE") then
                listUpdateFrame = frame
            end
        end
    end
    -- The fallback, for a client (or a fixture) with no usable CreateFrame: the
    -- addon-level registration this replaced. Never both — a frame that took the
    -- registration is the one delivery path.
    --
    -- Protected for the reason the frame's own registration is: this is the SAME event
    -- name, so a client that refused it above refuses it here, and an unprotected
    -- second attempt would re-open the hole the first one just closed. A client that
    -- takes neither has no legacy list-update delivery — which is the correct state for
    -- one that publishes no legacy auction house, and the registrations below still
    -- happen.
    if not listUpdateFrame then
        pcall(self.RegisterEvent, self,
            "AUCTION_ITEM_LIST_UPDATE", "OnAuctionListUpdate")
    end
    -- Through the FAN-OUT, never RegisterEvent: AceEvent binds one handler per
    -- (addon, event) and Gold and Inventory already own logout flushes of their own, so
    -- a direct registration here would silently replace whichever collector Core wired
    -- first. The same rule AUCTION_HOUSE_SHOW above follows, and the one
    -- test_logout_flush's shared-event case exists to pin.
    self:AddEventListener("PLAYER_LOGOUT", "OnPlayerLogout")
    -- The client's own signal that the legacy auction script is not what this realm
    -- runs. All five Classic UIParent variants register it themselves, and so does
    -- Forever's (Blizzard_Game's EventRouting), the one other client this file loads on
    -- — so the name exists wherever we ask for it.
    self:RegisterEvent("AUCTION_HOUSE_SCRIPT_DEPRECATED", "OnAuctionHouseScriptDeprecated")
end

-- The client answered a legacy auction call by telling us it is deprecated here.
-- Belt and braces behind legacyAuctionClient: stop the sweep and never re-arm for
-- the rest of the session, so one modal cannot become one modal per visit.
function BBB:OnAuctionHouseScriptDeprecated()
    auctionScriptDeprecated = true
    -- BANK WHAT THE SWEEP WAS HOLDING FIRST, on the ordering OnAuctionHouseClosed
    -- already states: abandonScan nils pagedCrawl, and finishPagedSweep returns
    -- immediately without one — so a settle after it settles nothing. This was the one
    -- teardown that skipped it, against the header's own invariant that every lane
    -- holding unwritten rows is settled from one place, and it dropped whatever the
    -- visit had read. Safe by the close's argument too: the settle reads only cached
    -- crawl state and calls no auction API, which is precisely what a client that has
    -- just declared its auction script deprecated must not be asked for.
    --
    -- NOT RESUMABLE, unlike the close, for the reason the next comment gives: this
    -- ending is permanent for the session, so there is no visit for a cursor to serve.
    settleUnwrittenRows("script-deprecated", false)
    abandonScan()
    -- Unlike every other way a sweep ends, this one is permanent for the session:
    -- there is no next visit to resume into, so a parked cursor could only sit there
    -- holding a discarded crawl's rows alive.
    self:ClearScanResume()
end

-- Every envelope StoreExport has written THIS SESSION, by key, held by table identity.
-- WoW flushes SavedVariables only on /reload, logout and quit, so an envelope in this
-- table has never reached disk and the desktop has never been able to read it, while
-- every other envelope in `db.global.exports` was loaded from disk at login. Identity
-- rather than key presence, so an envelope replaced since (a revocation clears the
-- table, a later write replaces it) is judged by what it actually is. In memory, and
-- empty again after the next flush, which is the whole of its meaning. WEAK-VALUED, so
-- an envelope the exports table has let go of is not kept alive by this bookkeeping.
local sessionWrites = setmetatable({}, { __mode = "v" })

-- Withdraw the scan exports this session wrote under a NORMAL WoW Forever key, once
-- the client positively reports Hardcore (Constants.lua `ForeverRulesetHardcore`).
-- The ruleset reset stops every later write; this is the half for the ones before it.
-- A visit that opened AND settled while the client still read a normal ruleset banked
-- Hardcore listings under the normal key, and normal Forever's scans are its
-- canonical feed, so the envelope must not reach the next flush.
--
-- REMOVED, not restored. `sessionWrites` names exactly the envelopes this session
-- wrote and the file has never held, so removing one withdraws nothing the desktop
-- could have read. The envelope it REPLACED — the realm's export from an earlier
-- session, if there was one — is not kept to put back, and leaves the file with it:
-- holding it would double the largest table in the file for every session to cover
-- the rare one that re-keys, and that export is already on disk for the desktop to
-- have read. A Hardcore key is never withdrawn — no lane reads one. The scan-fresh
-- snapshot built beside a withdrawn envelope goes with it, and the last verdict stops
-- claiming it.
--
-- THE STANDALONE STORE TOO. Nothing there is uploaded, but a summary keyed to the
-- normal market would price that market's tooltips from Hardcore listings on the next
-- normal session, so an envelope this session wrote there under a normal key goes the
-- same way. `sessionWrites` holds whichever store's envelope the session wrote, and the
-- identity test below finds it in the one that holds it.
local function retractSessionExports(self)
    local g = self.db and self.db.global
    local exports = type(g) == "table" and g.exports or nil
    if type(exports) ~= "table" then exports = nil end
    local held = type(g) == "table" and g[LOCAL_SCAN_STORE] or nil
    if type(held) ~= "table" then held = nil end
    if not exports and not held then return end
    -- The saved visit record (`scanner.lastVisit`, which `/bbb status` reads) names the
    -- key its visit wrote; one naming a withdrawn key ends as a "ruleset" visit rather
    -- than keeping the read's own verdict over an export that no longer exists.
    local scanner = type(g.scanner) == "table" and g.scanner or nil
    local lastVisit = scanner and type(scanner.lastVisit) == "table" and scanner.lastVisit
        or nil
    local withdrawn = false
    for key, envelope in pairs(sessionWrites) do
        local store = (exports and rawequal(exports[key], envelope) and exports)
            or (held and rawequal(held[key], envelope) and held) or nil
        if type(key) == "string" and not key:find("^HC%-") and store then
            store[key] = nil
            sessionWrites[key] = nil
            if scanPriceKey == key then installScanPrices(nil) end
            if lastVisit and lastVisit.key == key then lastVisit.stopReason = "ruleset" end
            withdrawn = true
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

function BBB:RetractRulesetExports()
    if type(self.ForeverRulesetHardcore) ~= "function" or not self:ForeverRulesetHardcore() then
        return
    end
    retractSessionExports(self)
end

-- Evict whole scan envelopes until the aggregate retained WEIGHT is within the
-- SavedVariables budget. Never evict the just-written key: a maximum scan remains
-- uploadable even when it replaces several smaller old exports.
--
-- WEIGHED BY SHAPE. A packed row costs the budget one and a flat (or nested) row
-- EXPORT_FLAT_ROW_WEIGHT — the byte ratio the row-budget header at the top of this file
-- measures — against a default of whole packed sweeps (defaultScanMaxRows(true): four on
-- the loading clients, three on Forever). So a packed store retains that many sweeps, a
-- loading client's flat-only store exactly what it did when the budget was one sweep of
-- rows, and a Forever flat-only store its latest sweep through the keep rule below. The
-- eviction record still counts LISTINGS: it is what a player is told was lost.
--
-- THE SHAPE THIS SESSION'S HELPER READS LEAST GOES FIRST, whatever the age. Under a
-- helper that reads the packed shape that is FLAT before packed: it reads both, a flat
-- envelope is the one whose slot cost the market decides, and an install whose helper
-- updated holds at most the few written before it did. Under one that does not — the
-- constant-budget design's downgrade row, a helper that skips a packed envelope whole —
-- it is PACKED before flat, because the packed envelope is the one upload it cannot
-- make while every flat one is an upload it can.
--
-- Then FLUSHED BEFORE UNFLUSHED, then oldest first. An envelope this session wrote has
-- never reached disk (see sessionWrites), so evicting it loses a reading the desktop
-- was never able to see, while one loaded from disk has at least been readable there.
-- A flushed envelope is normally older anyway, having been written in an earlier
-- session; the rank makes that a guarantee rather than a coincidence of the stamps,
-- which a hand-edited file or a moved clock can reverse.
--
-- EVERY EVICTION IS RECORDED, for the diagnosis that otherwise has nothing to go on
-- (#331): an eviction is a whole sweep gone, and until this existed it left no trace
-- anywhere. ONE record at `db.global.scanner.lastEviction`, replaced by the next prune
-- that evicts anything — a section the desktop's SavedVariables parser does not read, so
-- it is a local diagnostic and not a wire change. It names the LAST envelope this prune
-- evicted (the newest reading lost) and counts the rest, so a bounded record still says
-- how much went. BBB:GetLastScanEviction publishes it.
--
-- The stamp every candidate is ordered by goes through BBB.NormalizeStamp, which owns
-- the whole-non-finite-set rule for the pruners (see Collectors.lua). A bare
-- `tonumber(...) or 0` here was the one of the four pruners whose value reaches a
-- `table.sort` comparator: tonumber hands `0/0` and `1/0` straight back, so the fallback
-- never fired, and a NaN compares false in BOTH directions — it reports itself equal to
-- every real stamp while those stay strictly ordered among themselves. That is not an
-- ordering, so the eviction order became arbitrary (a fresh export deletable ahead of an
-- ancient one) and PUC Lua's auxsort can raise `invalid order function for sorting` —
-- from inside scheduleGuarded's pcall on the StoreExport path, costing the whole sweep
-- through abandonScan, or inside Core's step() pcall on the startup path, so the repair
-- this function exists for silently does not run.
function BBB:PruneExports(keepKey)
    local exports = self.db and self.db.global and self.db.global.exports
    if type(exports) ~= "table" then return end

    local candidates = {}
    local total = 0
    local keepWeight = 0
    for key, envelope in pairs(exports) do
        -- The count through the shared accessor, over any shape: `nil` (no readable row
        -- array) folds to 0, exactly as the inline `type()` guard here used to.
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
                unflushed = rawequal(sessionWrites[key], envelope),
            }
        end
    end

    -- The shipped budget, not 0. This is a CEILING on stored weight, and every other
    -- realm's export is measured against it: an unreadable one does not prune a
    -- little harder, it makes `total <= budget` false for any non-empty store and
    -- evicts every realm except the one keepKey names — and on the startup path
    -- there is no keepKey, so it would evict the lot. The upload the player is owed
    -- for a sweep they already sat through is exactly what is thrown away.
    --
    -- `math.max(…, keepWeight)` still stands above the fallback: a single sweep heavier
    -- than the whole budget must not delete itself.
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

-- The last eviction PruneExports recorded, as a fresh copy, or nil when there has been
-- none. For `/bbb status`, which renders it; READ-ONLY by construction, since a surface
-- holding the live table could rewrite the only trace a lost sweep leaves.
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

-- The stored reading of this realm key the status surfaces describe, and whether it is
-- the standalone summary: THE NEWER OF THE TWO STORES, by the rule rebuildScanPrices
-- prices the realm by (NormalizeStamp on `scannedAt`, the local summary winning only
-- when it is strictly newer). An install the desktop app has connected to since keeps
-- its standalone readings, and they go on pricing its tooltips until a newer export of
-- the same market supersedes them — so a status read of the export alone said "last
-- saved scan: never" beside prices that were plainly on screen. On every other install
-- one of the two holds nothing for the key and this is the other, as it always was.
--
-- A TABLE BEATS A SCALAR: a hand-edited or partially recovered file can leave a scalar
-- in either store, and a readable reading in the other is still a reading. Where
-- neither is a table the export's value (else the local one's) comes back as it is,
-- for the callers' own refusal to index it. Keyed by the same fail-closed identity
-- StoreExport writes under, so a client that cannot name its region or realm reads
-- nothing.
local function lastScanEnvelope(self)
    local g = self.db and self.db.global
    if type(g) ~= "table" then return nil end
    local region = BBB:GetUploadRegionKey()
    if not region or not BBB:GetUploadRealmName() then return nil end
    local key = region .. "/" .. BBB:GetRealmKey()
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

-- Server epoch of the last stored scan for this realm key, or nil: the reading
-- `lastScanEnvelope` picks, so "last saved scan" names the sweep that is pricing the
-- player's tooltips, the standalone one included.
function BBB:GetLastScanAt()
    local e = lastScanEnvelope(self)
    if e == nil then return nil end
    -- Read straight off disk, so a hand-edited or partially recovered file can
    -- leave a scalar here. Indexing it throws, and /bbb status is an UNWRAPPED
    -- slash handler, so the whole status line would vanish on exactly the client
    -- that needs diagnosing. Hand the unusable value back instead: the caller
    -- renders it as "unknown", which is what it is — never as "never".
    if type(e) ~= "table" then return false end
    return e.scannedAt
end

-- How many listings the STORED export for this realm key holds, or nil when there is
-- no readable export. The sibling of `GetLastScanAt` above and deliberately its
-- twin — the same fail-closed identity, the same refusal to index a scalar off disk —
-- because a surface rendering "last scan: 3h ago, 10,185 listings" is rendering two
-- facts about ONE envelope and must not be able to take them from two.
--
-- WHY A COUNT AND NOT THE ARRAY. Nothing outside the store has any business holding
-- the rows: the array is up to `SCAN_MAX_ROWS` tuples and a caller that took it could
-- mutate the record the helper is about to upload. The count is the whole fact a
-- surface needs, and it is O(1) on every shape — a packed envelope answers its stamped
-- `rowCount` rather than having its text walked on a paint.
--
-- READ-ONLY, and that is a property rather than a description: this is reachable from
-- a surface's paint pass, so it opens no visit, arms no timer and writes nothing.
function BBB:GetLastScanRows()
    -- The envelope GetLastScanAt reads, through the same picker, so the two facts come
    -- off one envelope whichever store holds it.
    local e, standalone = lastScanEnvelope(self)
    if type(e) ~= "table" then return nil end
    -- A standalone envelope holds no row array, only the count its sweep banked —
    -- held to the shape every count off disk is, and nil ("no readable export") when
    -- it is not one.
    if standalone then
        local count = e.rowCount
        if type(count) == "number" and count >= 0 and count < 2 ^ 53
            and count == math.floor(count) then
            return count
        end
        return nil
    end
    -- Any shape through the shared accessor, which preserves this reader's own
    -- distinction: a missing/scalar row array answers nil ("no readable export"), a
    -- present-but-empty one answers 0 ("an export of zero rows"), never conflated.
    return exportRowCount(e)
end

-- WHY a sweep is not moving, or nil when it is. ONE helper, beside the `yielded`
-- derivation below, and every branch is read from the same predicates the state
-- machine tests for itself.
--
-- The read model published none of this, and two waits were invisible because of
-- it. The client's query throttle spends no budget and has no give-up — only the
-- auction house closing ends it — so a crawl held a frozen "33% · 2 of 6 listings"
-- for as long as the client kept refusing, indistinguishable from a working sweep.
-- And the automatic-start retry runs with no sweep at all, so `running` was false,
-- the panel's progress section hid itself whole, and up to SCAN_MAX_START_RETRIES
-- attempts of an auction-house visit passed with every surface this addon owns
-- saying nothing.
--
-- ORDER is pagedTick's own, top to bottom, so the wait a surface names and the
-- branch the crawl actually takes can never be different ones.
--
-- TOTAL over the running states: a sweep with no frame in hand always names a
-- reason, and a sweep WITH one is reading rather than waiting, so it answers nil.
-- That is the contract the exhaustiveness test asserts, and it is what stops a
-- wait added later from quietly rendering as a frozen count again.
local function waitingReason()
    if not scanInProgress then
        -- No sweep yet, and one is being attempted: the throttle was busy at the
        -- open instant and OnAuctionHouseShow armed a bounded retry chain.
        return autoStartPending and "starting" or nil
    end
    -- A frame is in hand and rows are being walked out of it.
    if scanWork then return nil end
    local crawl = pagedCrawl
    -- A getAll is one query and one download, so the only thing it can be short of
    -- is the answer to it.
    if not crawl then return "response" end
    local now = nowSeconds()
    if now < (crawl.yieldUntil or 0) then return "yield" end
    -- The crawl has bid for the whole market and parked on the answer. A REASON of
    -- its own rather than "response", which is the per-page wait: the two have
    -- different budgets (SCAN_GETALL_WAIT against SCAN_RESPONSE_TIMEOUT), different
    -- durations by an order of magnitude, and different things to say to a player
    -- watching a counter that has stopped moving.
    if crawl.awaitingDownload then return "download" end
    if crawl.responsePending then return "response" end
    if (now - (crawl.lastQueryAt or 0)) < crawlPageInterval(crawl) then return "interval" end
    -- The client's own gate, asked the way pagedTick asks it — but under pcall,
    -- because this accessor is read from the UNWRAPPED /bbb status handler, where a
    -- raise takes the whole line down on exactly the client that needs diagnosing.
    -- The same trap StartScan's own feature-detect of this API documents.
    --
    -- "gate", not "throttle", since 2026-08-22, and the rename is the state changing
    -- rather than the word: a shut CanSendAuctionQuery used to be a countdown to the
    -- sweep's death (SCAN_MAX_EVENTS refusals and the visit was over), and it is now a
    -- WAIT the crawl sits in for as long as SCAN_GATE_PATIENCE_SECONDS allows. The
    -- give-up label the same condition eventually produces has always been
    -- "gate-refused"; one vocabulary for one fact about the client.
    --
    -- A gate that RAISED is read as SHUT, the same direction pagedTick takes: the
    -- crawl is not asking for pages through it, so "held up by the client's gate" is
    -- what the player is looking at. It used to require `ok`, so a hooked gate fell
    -- through to `interval` — an unmoving count described as the inter-page rhythm,
    -- which is the frozen-count lie this wait was introduced to end.
    if _G.CanSendAuctionQuery then
        if not auctionQueryGate() then return "gate" end
    end
    -- Nothing is refusing and nothing is outstanding: the next page's tick is armed
    -- and about to fire, which is the inter-page rhythm rather than a hold-up.
    return "interval"
end

-- What the sweep is doing with the listing frame right now — "waiting" for one,
-- "reading" the readiness probe over the one it holds, "banking" rows out of it —
-- or nil when no sweep is running.
--
-- The getAll readiness probe is why this exists. `seen` and `total` are both gated
-- on the extract phase, deliberately, so a real total beside a zero `seen` cannot
-- render as a definite "0%" — but that left the renderer with no segments at all,
-- and its no-segment fallback picks the one sentence that is false here: "waiting
-- for the auction house to answer", over a download that has already landed and is
-- being resolved row by row. The percentage gate is right and stays; this is the
-- field that lets the sentence beside it be right too.
local function scanPhase()
    if not scanInProgress then return nil end
    if not scanWork then return "waiting" end
    return scanWork.phase == "probe" and "reading" or "banking"
end

-- Read-only view of the sweep currently in flight, for the surfaces outside this
-- file that must not offer an action the scanner cannot take — the auction house
-- tab's "Scan now" button, which disables itself while a sweep is live rather than
-- letting the player queue a start StartScan would only refuse — and, for those same
-- surfaces, the two numbers a live progress readout needs: `seen` against `total`.
--
-- A FRESH table on every call, never `pagedCrawl` or `scanWork` themselves. Those
-- are the state machine's own tables, mutated in place across dozens of scheduled
-- turns; handing one out would let any caller (or any future edit of a caller)
-- corrupt a sweep in a way nothing here could detect. Answering a table rather
-- than nil keeps every caller guard-free.
--
-- Every field is DERIVED from live state on the call. Nothing here is a counter this
-- function maintains, so no read-model copy can outlive a sweep that ended down one
-- of the seven finish paths and report the last sweep's numbers as this one's.
function BBB:GetScanProgress()
    if not scanInProgress then
        -- `waiting` is the one field with something to say here: the automatic-start
        -- retry is a wait with no sweep behind it yet, and it is the whole of what
        -- the surfaces could not see about the first seconds of a visit.
        return { running = false, manual = false, kind = nil, pages = 0, rows = 0,
            seen = 0, visitSeen = 0, sprinting = false, resumed = false,
            yielded = false, waiting = waitingReason() }
    end
    local crawl = pagedCrawl
    local work = scanWork
    -- Raw listings CONSUMED so far, and the listing size to measure them against.
    -- The percentage itself is the caller's business — the scanner renders none —
    -- but these are the two numbers no caller can derive for itself.
    local seen, total
    if crawl then
        -- The crawl's own counter, banked page by page in finishScan. It is the very
        -- quantity every termination check compares against the advertised total
        -- (`crawl.seen >= numTotal`), so a percentage built from it reaches 100
        -- exactly when the sweep ends rather than approximately near it. The page
        -- currently under extraction is deliberately NOT added: a list-update landing
        -- mid-page re-queries that page from row 1, which would walk `seen` backwards
        -- under anyone watching it, and per-page is the granularity the state machine
        -- itself works in. The one place the counter is reset — a restart from page 0
        -- — is requested only when NOTHING has been banked, and this counter moves in
        -- the same statement pair as pagesSeen, so it is already 0 there: `seen` is
        -- monotonic for the whole life of a sweep, not merely between banks.
        seen = crawl.seen or 0
        -- The last READABLE total, never a fabricated 0 (recordListingTotal).
        total = crawl.listingsTotal
    else
        -- A getAll is one download with no per-page counter, so the extraction cursor
        -- is it: `index` is the NEXT row to read, hence index - 1. The readiness probe
        -- is not counted — it is a pre-pass over the same rows the extract pass then
        -- walks again from 1, so counting it would send `seen` up to numBatch and back
        -- to zero at the phase flip. `seen` therefore counts only rows the FRAME held,
        -- which on a listing past the client's getAll batch cap stops short of `total`
        -- by design: the download does not contain the rest.
        seen = (work and work.phase == "extract") and work.index - 1 or 0
        -- What the client could actually be READ as publishing when this download was
        -- consumed, and nil while no download is in hand — before the first response,
        -- and while a stalled readiness probe has handed the frame back — because
        -- "not known yet" is not "zero listings". Never work.numTotal: that one is
        -- defaulted to numBatch for the export's completeness signal, and a
        -- substituted total renders as a percentage indistinguishable from a real one.
        --
        -- Gated on the SAME readiness predicate as `seen` above, and that is the
        -- contract rather than an implementation detail: the download lands (and
        -- publishes a total) many turns before the probe pass hands the frame to the
        -- extract pass that counts anything, so a total beside a `seen` still pinned
        -- at zero renders as a definite "0%" — a scan the player reads as stalled —
        -- for the whole probe, which on a 40,000-row listing is seconds of wall
        -- clock. Only nil reads as "we cannot say yet", which is what it is. One
        -- readiness condition for the numerator and the denominator, never one per
        -- field.
        total = (work and work.phase == "extract") and work.listingsTotal or nil
    end
    return {
        running = true,
        manual = scanIsManual and true or false,
        -- The wire enum, so a caller renders the same word the export carries.
        kind = crawl and "partial" or currentScanType,
        pages = crawl and (crawl.pagesSeen or 0) or 0,
        -- Rows BANKED so far. A getAll holds them on the traversal's work table
        -- until it finishes; a crawl accumulates them page by page. Not a stand-in
        -- for `seen`: the export filter drops itemless, bid-only and sub-1c-per-unit
        -- rows, so `rows` trails `seen` by however much of the market is unsellable.
        rows = crawl and #crawl.rows or (work and #work.rows or 0),
        seen = seen,
        total = total,
        -- Raw listings read in THIS visit, against `seen`, which is cumulative across
        -- a resume. The surfaces need it for the one sentence a sprint can honestly
        -- say: on a listing of a hundred thousand the percentage is 0 for the whole
        -- sprint and reads as a stalled scan, while "six hundred listings this visit"
        -- is both true and the number the player's next reload actually banks.
        visitSeen = visitRowsRead,
        -- The allowance `visitSeen` is measured against while `sprinting` holds, i.e.
        -- SCAN_SPRINT_ROWS as this client actually reads it. Published BESIDE the count
        -- it bounds because the auction-house panel scales its bar by exactly this
        -- ratio, and the alternative was the panel keeping its own copy of the scanner's
        -- shipped default — two literals for one tunable, agreeing today and drifting
        -- silently the day either moves, on precisely the clients that never overrode
        -- it. The same argument that keeps the retained-row share in Core: the number is
        -- the scanner's, so the scanner is what says it.
        sprintRows = sprintRows(),
        -- Is this crawl inside its visit's opening sprint? Derived from the SAME
        -- predicate the state machine paces itself with, so a surface cannot disagree
        -- with the scanner about which cadence is running.
        sprinting = isSprinting(crawl) and true or false,
        -- Whether this sweep picked up a crawl an earlier visit parked, so a
        -- surface can say "continuing" rather than implying every page in the
        -- count was read in the last few seconds. Only a paged crawl can be
        -- resumed; a getAll is one download and has nothing to continue.
        resumed = (crawl and crawl.resumed) and true or false,
        -- Is the crawl inside a step-aside window right now? Derived from the SAME
        -- predicate the scanner uses for itself (OnForeignAuctionQuery's
        -- inOpenYieldWindow, and pagedTick's wait) so a surface cannot disagree with
        -- the state machine about whose turn it is. The window — never crawl.parked
        -- — is the discriminator: finishScan parks the crawl for the ordinary
        -- inter-page interval too and leaves yieldUntil alone, so `parked` would
        -- read as "stepped aside" through the whole of an ordinary sweep.
        --
        -- Bounded, and that is what makes it safe to speak about: parkDeadline
        -- clamps every refresh to the episode's SCAN_MAX_YIELD_DEFERRAL ceiling, so
        -- continuous truth of this predicate cannot outlast one episode, and
        -- SCAN_MAX_USER_YIELDS bounds the episodes per visit.
        --
        -- A getAll has no window and is never parked (a foreign query abandons or
        -- converts it), so `false` there is the answer, not a gap.
        yielded = (crawl and nowSeconds() < (crawl.yieldUntil or 0)) and true or false,
        -- Why nothing is moving, and what the sweep is doing with the frame. Both
        -- derived at call time, both nil-able, and complementary by construction:
        -- `phase` is "waiting" exactly when `waiting` names a reason.
        waiting = waitingReason(),
        -- How long the client's gate has been CONTINUOUSLY refusing this crawl, in
        -- seconds, or nil when it is not refusing. Published because a renderer needs
        -- it and must not measure it for itself: `waiting == "gate"` is true dozens of
        -- times a minute on an ordinary client (the gate shuts after every query), so a
        -- surface that renders the reason directly tells the player about every
        -- sub-second wait — which is how an accurate message becomes noise. The state
        -- machine keeps publishing the truth CONTINUOUSLY; the panel decides when the
        -- wait has lasted long enough to be worth a sentence (AuctionTab's
        -- GATE_NOTICE_SECONDS).
        --
        -- The crawl's clock, not a probe: it is the same instant the give-up measures
        -- against, so the sentence the player reads and the deadline the sweep is
        -- running toward can never describe different waits.
        gateRefusedFor = (crawl and crawl.gateRefusedSince)
            and math.max(0, nowSeconds() - crawl.gateRefusedSince) or nil,
        phase = scanPhase(),
        -- How long this has been going on. The scanner publishes the raw clock and
        -- no ETA: the rate depends on the pace tier, the governor and the yield
        -- windows, so the hedging belongs in the renderer that has to phrase it.
        startedAt = sweepStartedAt,
        elapsed = sweepStartedFrame and (nowSeconds() - sweepStartedFrame) or nil,
        -- How many times this sweep has begun the listing again. A restart zeroes
        -- `seen`, `pagesSeen` and the total together, so the line collapses to the
        -- indeterminate fallback and the bar vanishes; without this the regression
        -- has no explanation on any surface. Already tracked on the crawl — a getAll
        -- has no restart of this kind, hence 0 rather than nil.
        restarts = crawl and (crawl.restarts or 0) or 0,
    }
end

-- The verdict of the sweep that just ENDED — the one thing no surface could ask
-- for, which is why the auction-house panel's progress section simply vanished when
-- a sweep settled and a player could not tell a completed scan from a starved one.
--
-- This is deliberately a SECOND accessor and not a field on GetScanProgress, and
-- that is the rebuttal owed to the paragraph above it ("no read-model copy can
-- outlive a sweep ... and report the last sweep's numbers as this one's"). The
-- HAZARD that sentence names is a stale number read as the CURRENT sweep's. It is
-- avoided here by construction, three ways: this function's whole contract is "the
-- sweep that ended", so no caller can mistake it for the live one; GetScanProgress
-- gains no outlive-able field; and the record is CLEARED at both events that begin
-- a new sweep or a new visit — StartScan's commit block and OnAuctionHouseShow — so
-- it can never sit beside a running one.
--
-- Deliberately NOT cleared in abandonScan: OnAuctionHouseClosed calls
-- finishPagedSweep and THEN abandonScan, so a clear there would erase the record the
-- finisher had just written — the identical ordering trap this file already
-- documents for resumePoint.
--
-- A FRESH table per call, for the reason GetScanProgress states above.
function BBB:GetLastScanOutcome()
    if not lastOutcome then return nil end
    return {
        complete  = lastOutcome.complete,   -- the finisher's own `complete` argument
        resumable = lastOutcome.resumable,  -- the finisher's own `resumable` argument
        parked    = lastOutcome.parked,     -- saveResumePoint actually WROTE a cursor
        stored    = lastOutcome.stored,     -- StoreExport's first return
        -- WHY this sweep ended badly: StoreExport's refusal enum verbatim
        -- ("kept-better", "no-clock", "identity", "ruleset") or "sweep-failed" from a
        -- swallowed error. A reader that matches must let an unknown value fall through.
        reason    = lastOutcome.reason,
        rows      = lastOutcome.rows,
        -- Rows read in THIS visit. `rows` is the export the sweep is carrying, which
        -- a resume begins already holding — so the two part company on exactly the
        -- record a surface would otherwise render as a fresh capture.
        banked    = lastOutcome.banked,
        -- RAW listings the sweep walked, against `rows`, which counts only the ones
        -- the export filter kept. The pair is the only thing that can tell "the
        -- auction house was never read" from "it was read and none of it was usable",
        -- and until it existed both rendered as the first — the sentence a player
        -- reads as "this addon does nothing" over a sweep that walked the realm.
        --
        -- Counted in THIS VISIT, like `banked` and unlike GetScanProgress().seen: a
        -- resumed crawl carries its predecessor's reading, and every sentence built
        -- from this field speaks about the visit that just ended.
        seen      = lastOutcome.seen,
        pages     = lastOutcome.pages,
        manual    = lastOutcome.manual,
    }
end

-- Whether an auction house is open in front of the player, as a READ for the
-- surfaces outside this file whose whole job ends when the visit does.
--
-- Published rather than re-observed, and that is the point: AceEvent binds ONE
-- handler per (addon, event) and this file owns AUCTION_HOUSE_CLOSED wherever it
-- is wired, so a surface registering it for itself would silently REPLACE
-- the crawl teardown. The auction-house tab's refresh chain needs an end-of-visit
-- signal and had only its own probe of Blizzard's frame, which answers "still
-- open" on every refusal — a fail-open that leaves a 1 Hz chain running for the
-- session on a client that cannot answer IsShown.
--
-- THREE states, handed back verbatim: nil until the client has published either
-- event, then true or false. "We have not seen an auction house yet" is not the
-- same claim as "you are not at one" — the distinction StartScan's own refusal is
-- built on — so the reading stays with the caller, and every caller must
-- feature-detect the method: the TOCs that do not load this file have no scanner
-- and no auction house of this kind to report on.
function BBB:IsAuctionHouseOpen()
    return ahOpen
end

-- D-F.2's SECOND published entry point: the crawl stands aside for a player action.
--
-- WHY IT HAS TO EXIST AT ALL. `OnForeignAuctionQuery` only ever hears about a query
-- that has already gone out, so "the coordinator preempts the crawl" had no
-- mechanism: the coordinator would be waiting for a slot the crawl holds, and the
-- crawl would learn about the coordinator's query only once the coordinator managed
-- to send one. This is the call that breaks that circle, and it is the whole of it —
-- the coordinator asks, this file decides, and nothing about the crawl's export,
-- upload or completeness semantics moves.
--
-- BOUNDED, twice. The argument is clamped to `SCAN_MAX_YIELD_DEFERRAL`, which is the
-- ceiling one step-aside EPISODE already has, and the coordinator bounds its own
-- side to at most one call per player press and one per list run. An unbounded pause
-- would park the contribution sweep that earns the Classic three-hour price window
-- for a whole visit — the exact cost the seam's design exists to avoid paying.
--
-- IT SPENDS NO UNIT of `SCAN_MAX_USER_YIELDS`. That budget bounds how often one
-- visit may overwrite what a PERSON is reading, and this is our own coordination
-- with a player waiting on our own button; charging it would let ten Buy-next
-- presses end the sweep for the visit, which is the cost the seam removes rather
-- than relocates. The crawl stays fully resumable: the tick is re-armed at the
-- deadline, exactly as the foreign-query park re-arms it.
--
-- @param seconds number how long to stand aside; clamped, and 0 is a legal no-op
-- @return boolean whether a crawl was actually parked
function BBB:PauseScanForPlayerAction(seconds)
    if not pagedCrawl or not scanInProgress then return false end
    local ceiling = math.max(0, BBB.StoredBound(BBB.SCAN_MAX_YIELD_DEFERRAL, 30))
    local wanted = math.max(0, tonumber(seconds) or 0)
    if wanted > ceiling then wanted = ceiling end
    local now = nowSeconds()
    local until_ = now + wanted
    -- NEVER SHORTENS a stand-down already in progress. A window open for the player
    -- or for another addon belongs to them, and a pause that moved its deadline
    -- earlier would resume the crawl over the listing they are reading — the one
    -- direction this call must never be able to push the deadline in.
    if until_ <= (pagedCrawl.yieldUntil or 0) then return false end
    pagedCrawl.yieldUntil = until_
    -- THE WINDOW, AND ONLY THE WINDOW. No generation bump (no query is going out, so
    -- the listing frame is untouched and there is nothing to invalidate), no
    -- `parked` latch and NO TICK: pagedTick's yield arm reschedules itself past an
    -- open window, so arming a second tick here would put two timers on one crawl
    -- and query one page twice. This is strictly gentler than the foreign-query
    -- park, which does bump and does drop the page's work.
    --
    -- BUT A TICK IS NOT ALWAYS WHAT THE CRAWL IS WAITING ON, and the sentence above
    -- was written as though it were. With a page query outstanding there is no tick
    -- pending at all: the crawl's only timer is the response watchdog, and that one
    -- SETTLES the sweep ("response-timeout", cursor dropped) rather than resuming
    -- it — while both take doors refuse the answer the server delivers inside the
    -- window (OnPagedListUpdate and pagedPageRecheck return on an open window), so
    -- the page the crawl stood aside on could never be taken either. A recheck armed
    -- for the deadline is the recovery that state needs, and a recheck rather than a
    -- tick precisely because pagedTick carries no `responsePending` guard: it would
    -- ask for the page a second time. Skipped when a chain is already pending — that
    -- one re-arms itself across the window (see pagedPageRecheck) and a second would
    -- double-spend the page's recheck budgets — and skipped on a PARKED crawl,
    -- where nothing in the frame is ours until we query again and a tick of somebody
    -- else's making is already armed for exactly that (the foreign park's, the
    -- query-refusal retry's, the mid-traversal re-read's).
    --
    -- The sprint's clock and the gate's patience clock stop for the same reason they
    -- stop on a foreign park: a step-aside is not the client refusing us.
    noteSprintPark(now)
    noteGatePark(pagedCrawl, now)
    if pagedCrawl.responsePending and not pagedCrawl.parked
        and not pagedCrawl.recheckScheduled
    then
        schedulePagedPageRecheck(scanGeneration, math.max(0, until_ - now))
    end
    return true
end

function BBB:OnAuctionHouseShow()
    -- Recorded BEFORE the capability and consent gates: an auction house is open in
    -- front of the player whether or not this client may scan it, and /bbb scan's
    -- own guard asks only that question.
    ahOpen = true
    -- Which house it is, read while the auctioneer is the "npc" unit and the client can
    -- name the open house's deposit rate — and ahead of every gate below, because
    -- /bbb scan reads it too, whatever the automatic path decides.
    auctionHouseKind = readAuctionHouseKind()
    -- A new visit gets a fresh step-aside budget (see SCAN_MAX_USER_YIELDS) and no
    -- step-aside episode in progress (see SCAN_MAX_YIELD_DEFERRAL).
    visitYields = 0
    yieldEpisodeStart = nil
    -- And a fresh whole-market download bid: the last visit's answer says nothing
    -- about this one (see downloadSpent).
    downloadSpent = false
    -- And a fresh sprint allowance, which is the same lifetime: one opening burst per
    -- visit, however many crawls that visit goes on to build. Both halves of it —
    -- the rows and the wall clock (SCAN_SPRINT_MAX_SECONDS) — reset together, or a
    -- second visit inherits the first's elapsed window and never sprints at all.
    visitRowsRead = 0
    visitSprintDone = false
    visitSprintStartedAt = nil
    sprintParkedAt = nil
    -- And no verdict inherited from the last visit. A player who walks back up to
    -- the auctioneer is asking about THIS visit, and a lingering "scan stopped
    -- early" over a visit that has not scanned anything yet is the same stale claim
    -- the progress section's own accessor refuses to make (GetLastScanOutcome).
    --
    -- EXCEPT on a Forever visit the replicate lane will not scan because the account's
    -- whole-market allowance has not refilled since its last answer
    -- (ReplicateThrottleWait): no new reading is coming this visit, so the last one is
    -- still the verdict that describes this market.
    if not (type(self.ReplicateThrottleWait) == "function" and self:ReplicateThrottleWait())
    then
        lastOutcome = nil
    end
    -- This realm's auction house is not the one this scanner speaks. Issue nothing
    -- and arm nothing: a deprecated call answers no data and puts a modal in front
    -- of the player on every visit.
    if not legacyAuctionClient() then return end
    -- The scan-permission seam (Bridge.lua `ScanSweepAllowed`): consent, or an install
    -- running without the desktop app, whose sweep StoreExport keeps out of the export.
    if not BBB:ScanSweepAllowed() then return end
    local sc = BBB:ProfileTable("scanner")
    if not sc or not sc.enabled then return end
    -- A NEUTRAL house is a market of its own and no key this file writes can hold it
    -- (readAuctionHouseKind). No automatic crawl, and so no checkpoint restored into
    -- it and none parked out of it: a cursor waiting for the faction house stays there.
    if auctionHouseKind == "neutral" then return end
    -- The visit's own record opens HERE, past every gate that decides whether this
    -- visit has a scan lane at all and before the scan that fills it. A record
    -- written on a client that cannot scan would answer a question nobody asked; one
    -- written after the first page would be missing exactly the visits that never got
    -- a first page, which are the ones worth diagnosing.
    beginVisitRecord()
    -- Automatic capture (owner directive 2026-07-21): begin a scan on open. No
    -- print and no nagging — ineligible/opted-out users simply see nothing.
    self:StartScan(false)
    if not scanInProgress then
        -- The query throttle was busy at the open instant (the player, the AH UI,
        -- or another addon just queried). Don't drop the whole visit — re-attempt
        -- the automatic start on a bounded timer at the RAW SCAN_PAGE_INTERVAL until
        -- the throttle frees. Raw, not paced: this is a recovery chain, and the tier
        -- deliberately does not reach it (see pageIntervalSeconds). "Paced" is a term
        -- of art in this file now, so it is not the word for this timer.
        -- Tied to the current scanGeneration, which OnAuctionHouseClosed bumps, so
        -- a close cancels the pending retry (no ghost start after the frame is gone).
        -- Mark the retry pending (clearing any stale yield from a prior visit) so a
        -- foreign query during the window arms the user-yield the retry honours.
        autoStartPending = true
        autoStartRetryYieldUntil = 0
        -- A fresh visit owes nothing: the debt belongs to the visit that incurred it.
        autoStartTurnOwed = false
        scheduleStartRetry(scanGeneration, 1)
    end
end

-- Settle whatever is holding UNWRITTEN rows, for the two events that end a visit from
-- outside the state machine: the auction house closing and the player logging out.
--
-- TWO LANES, and the second one is why this is a function. The guard here used to be
-- `if pagedCrawl then` written inline, which expressed "is the crawl alive" where the
-- question is "does anything hold rows nothing has written". That was the same question
-- while the crawl was the only lane that could hold any; the sprint-first change made a
-- landed download's traversal a second such lane, and a close during it wrote nothing at
-- all. The crawl's own fragment is now committed at the retirement (see
-- OnAuctionListUpdate), so this arm is what saves the rows the TRAVERSAL has read on top
-- of it.
--
-- ONLY WITH ROWS IN HAND on the download lane. A traversal still in its readiness probe
-- has banked none, and `seen` there counts probe steps rather than listings read — so
-- settling it would publish "N read, none usable" about a pass that read nothing. The
-- retirement's fragment already covers that window, which is the whole of what the
-- probe phase can lose.
--
-- `resumable` is the caller's, because the two events differ on it: a close is the
-- checkpoint's whole reason for existing (the player is coming back to this auctioneer),
-- and a logout ends the session the checkpoint lives in, so parking one there would copy
-- up to SCAN_MAX_ROWS row pointers at the exact moment the client is tearing the Lua VM
-- down, to hand them to nobody.
settleUnwrittenRows = function(stopReason, resumable)
    if pagedCrawl then
        finishPagedSweep(false, false, resumable and true or false, nil, stopReason)
        return
    end
    local work = scanWork
    if work and not work.paged and #work.rows > 0 then
        -- Read only as far as its cursor, whatever the frame held: the label is what
        -- stops finishGetAllScan reading a half-walked download as a finished one.
        work.cutShort = stopReason
        finishGetAllScan(work)
    end
end

-- BANK WHAT THE DEAD SWEEP WAS HOLDING, then tell the truth about how it died (#291).
--
-- The guard used to record a verdict and hand straight to abandonScan, which nils
-- pagedCrawl with no StoreExport anywhere on the path. Measured on the harness: a
-- crawl two pages and four rows deep lost both pages AND its checkpoint, so the next
-- visit restarted at page 0. On a 135k-listing realm that is the whole visit plus
-- every earlier visit's progress, for a client hiccup nobody ever sees.
--
-- AT THE GUARD ONLY, never inside abandonScan. That one is the "drop everything"
-- primitive with four callers of different meaning — the auction-house close (which
-- has already settled), the deprecated-script kill switch, StartScan's query-refused
-- arm, and this guard — and only this one is holding rows nothing has written.
--
-- TWO STRUCTURAL PROPERTIES MAKE IT SAFE, and they are the whole argument:
--
--   1. BOTH finishers nil their handle at the top, before anything that can raise
--      (finishPagedSweep's `pagedCrawl = nil`, finishGetAllScan's `scanWork = nil`).
--      So a raise from INSIDE a finisher leaves this with nothing to find: a double
--      store is unreachable BY CONSTRUCTION rather than by luck, and it stays that
--      way only while that ordering does.
--   2. This runs in the guard's FAILURE branch, i.e. OUTSIDE the pcall that caught
--      the first raise. A second raise here would escape the C_Timer closure and
--      re-open the wedge the guard exists to prevent, so the settle is pcall'd
--      itself and the verdict below is written whether or not it succeeded.
--
-- WHOLE PAGES ONLY, also by construction: a raise mid-extraction leaves the half-read
-- page in the per-page work table, which finishScan has not yet moved into
-- crawl.rows. No partial page can reach the export.
--
-- RESUMABLE. The cause of a swallowed error is unknown — a one-off client hiccup or a
-- standing corrupt tunable — and the cursor is what stops a 600-row re-walk either
-- way: the rows are stored regardless, a standing error simply re-parks the same
-- cursor next visit, and SCAN_MAX_RESUMES / SCAN_RESUME_MAX_SPAN bound the chain.
-- `complete = false, walked = false` keeps the fragment behind StoreExport's
-- keep-better guard at the FULL window (a swallowed error is not a taken frame, so
-- takenFrameOnly is correctly omitted).
--
-- The counts are read BEFORE the settle because the settle destroys the state they
-- come from, and used only as the fallback: when the settle wrote a record of its own
-- that record's counts are the finisher's, which are the same arithmetic on the crawl
-- lane and strictly better on the download lane (a traversal's `seen` is its extract
-- cursor, which no crawl field describes). Identity, not truthiness, tells a fresh
-- record from the previous sweep's: both finishers build a NEW table, and a settle
-- that found nothing to do leaves the old one in place.
salvageFailedSweep = function()
    local crawl = pagedCrawl
    local work = (not crawl) and scanWork or nil
    local rows = (crawl and #crawl.rows) or (work and #work.rows) or 0
    local banked = math.max(0, rows - ((crawl and crawl.resumedRows) or 0))
    -- Visit-local, on the same baseline as `banked` and for the same reason
    -- finishPagedSweep states: a resumed crawl's counter starts at its predecessor's
    -- reading, and this record is about the sweep that just died.
    local seen = math.max(0, ((crawl and crawl.seen) or 0)
        - ((crawl and crawl.resumedSeen) or 0))
    local pages = (crawl and crawl.pagesSeen) or 0
    local before = lastOutcome
    local ok = pcall(settleUnwrittenRows, "sweep-failed", true)
    local settled = (ok and lastOutcome ~= before) and lastOutcome or nil
    -- A download's traversal that died holding no rows settles nothing above, and the
    -- retirement that began it may already have stored the crawl's reading: that is
    -- what this sweep saved, so it is what the record says (settleOnRetiredCrawl).
    if not settled then
        local ran, handled = pcall(settleOnRetiredCrawl, "sweep-failed", "sweep-failed")
        if ran and handled then settled = lastOutcome end
    end
    lastOutcome = {
        -- A sweep that died read less of the listing than it counted, whatever the
        -- arithmetic says, so neither label is ever available to it.
        complete = false,
        resumable = (settled and settled.resumable) or false,
        parked = (settled and settled.parked) or false,
        stored = (settled and settled.stored) or false,
        -- THE CAUSE SURVIVES THE SETTLE. The finisher labelled this "sweep-failed"
        -- too (it is the stopReason it was handed), but its `reason` field carries
        -- StoreExport's REFUSAL enum, and "kept-better" is not how this sweep ended.
        reason = "sweep-failed",
        rows = (settled and settled.rows) or rows,
        banked = (settled and settled.banked) or banked,
        seen = (settled and settled.seen) or seen,
        pages = (settled and settled.pages) or pages,
        manual = scanIsManual and true or false,
    }
    -- LAST, and after the settle rather than before it. The durable twin of `reason`
    -- above, on the record a diagnosis reads hours later: a settle that ran wrote the
    -- same value, and a settle that found nothing to write is exactly the case that
    -- needs this line. The finisher's own pagesSeen/rowsBanked stand — they are what
    -- this ending never used to leave behind.
    noteVisit("stopReason", "sweep-failed")
    -- WHETHER ANYTHING REACHED DISK, for the one caller — the guard's manual sentence,
    -- which claims "nothing was saved" and may only say so when that is true.
    return lastOutcome.stored
end

function BBB:OnAuctionHouseClosed()
    ahOpen = false
    -- The reading describes the house that just closed, and the next one is read anew.
    auctionHouseKind = nil
    -- The Forever lane's visit record closes on this event too, and is told from here:
    -- this handler owns AUCTION_HOUSE_CLOSED by direct registration (AceEvent binds one
    -- handler per event), so a listener of the lane's own would replace it. Contained,
    -- because nothing below — the crawl's settle — may be cost by a diagnostic.
    if type(self.OnReplicateAuctionHouseClosed) == "function" then
        pcall(self.OnReplicateAuctionHouseClosed, self)
    end
    -- Settle a paged crawl BEFORE abandoning it. Walking away is the NORMAL way a
    -- multi-minute crawl ends — on a large realm it is the only way — and every
    -- other cut-short path exports what it holds, so discarding here starved the
    -- whole paged lane. Reads only cached crawl state, so no auction API is touched
    -- after the frame is gone; complete=false keeps the fragment behind StoreExport's
    -- keep-better guard. Ordering is mandatory: abandonScan nils pagedCrawl, and
    -- finishPagedSweep returns immediately without one.
    --
    -- RESUMABLE, and this is the path the whole checkpoint exists for: walking away
    -- is the normal way a multi-minute crawl ends, and on a large realm it is the
    -- only way. The cursor is parked here and picked up on the next
    -- AUCTION_HOUSE_SHOW, so a player who visits the auctioneer three times does not
    -- re-read page 0 three times.
    --
    -- THE DOWNLOAD LANE IS SETTLED HERE TOO, which the inline `if pagedCrawl then` this
    -- replaced could not do: a visit whose download LANDED has no crawl left (the
    -- retirement destroys it) and holds its rows on the traversal instead. See
    -- settleUnwrittenRows.
    settleUnwrittenRows("ah-closed", true)
    -- Invalidate already-scheduled zero-delay work, the event path, and any
    -- in-flight paged crawl. abandonScan also cancels a pending automatic-start
    -- retry (the generation bump already makes the next autoStartRetry stand down;
    -- clearing the flag stops a late foreign query from arming a stale yield) and
    -- frees the readiness watchdog's guard so the NEXT visit can arm its own chain.
    abandonScan()
    visitYields = 0
    -- abandonScan clears this too. Restated at the site that owns "the visit is
    -- over" so the two per-visit counters are reset together here, and a later change
    -- to abandonScan's ordering cannot leave an episode anchored past a close.
    yieldEpisodeStart = nil
    -- The third per-visit counter, reset beside them for the same reason.
    downloadSpent = false
    -- And the sprint allowance, whose lifetime is exactly this one — both halves,
    -- the rows and the elapsed window SCAN_SPRINT_MAX_SECONDS bounds.
    visitRowsRead = 0
    visitSprintDone = false
    visitSprintStartedAt = nil
    sprintParkedAt = nil
    -- The visit is over, so the record closes. AFTER finishPagedSweep above, which
    -- writes the pages, rows and stop reason this stamp then dates — the same
    -- ordering trap the resumePoint comment beside abandonScan documents.
    noteVisit("ahClosedAt", BBB:ServerNow())
    -- And the visit joins the bounded ring, which is the same record counted rather
    -- than read. AFTER the stamp above, which is the field it measures against.
    recordVisitSample()
    -- And the record stops being writable: a late timer settling under a superseded
    -- generation must not append to a visit that has ended.
    visitRecord = nil
end

-- BELT AND BRACES over the reload path, and the file header states the dependency it
-- covers: rows reach SavedVariables on a /reload only because the client fires
-- AUCTION_HOUSE_CLOSED as the UI tears down. That is a client behaviour this addon does
-- not control and cannot feature-detect, and the sibling collectors (Gold, Inventory)
-- already treat PLAYER_LOGOUT as the last moment anything may be written. A sweep the
-- close event did settle finds nothing left to settle here — both lanes are already nil
-- — so on the ordinary path this costs one table read.
--
-- NOT RESUMABLE, unlike the close. `resumePoint` is session-scoped and in memory (see
-- its declaration), so a cursor parked here is handed to nobody, and paying for it means
-- copying up to SCAN_MAX_ROWS row pointers while the client is tearing the Lua VM down.
--
-- No abandonScan and no counter resets: the session is over, and the only thing worth
-- spending the teardown on is the write. `visitRecord` is deliberately left writable —
-- it IS the table being serialized, and the settle above has just stamped it.
function BBB:OnPlayerLogout()
    settleUnwrittenRows("logout", false)
end

-- Post-hook on QueryAuctionItems: any query the scanner did not issue is the player,
-- another addon, or another BBB module (`bySelf` below) using the auction house. The
-- player always wins the query slot.
--
-- THE CANONICAL STATEMENT OF WHAT THIS HOOK CANNOT KNOW, cited by every surface
-- that renders the yield state (the panel's wrapper, its header indicator,
-- /bbb status's segment, and the two locale keys those read). hooksecurefunc passes
-- the call's ARGUMENTS and nothing about its origin: there is no caller name, no
-- addon name, no way to distinguish the player typing in Blizzard's own search box
-- from one of their other addons querying on a timer. "Another search is running"
-- is therefore the strongest claim this addon may make about a yield, on any
-- surface and in any language — naming a culprit would be an assertion the client
-- gives us no evidence for, and the one it names would eventually be innocent.
-- (`queryIsFiltered` below classifies the query's SHAPE, which is a different
-- question: whether it looks like a person searching, never who made it.)
-- This MUST invalidate ANY in-flight scan — getAll included — or the foreign
-- (filtered) browse's next AUCTION_ITEM_LIST_UPDATE would be consumed by the
-- getAll state machine and uploaded as a full-market snapshot (market-data
-- integrity bug). Only a manual sweep bids for that download
-- (bidWholeMarketDownload); the automatic trigger starts a crawl, which reads the
-- same frame and starts exactly when the player begins browsing, so the collision
-- is common there.
function BBB:OnForeignAuctionQuery(queryName, minLevel, maxLevel, isUsable,
        qualityIndex, filterData)
    if selfQueryInFlight then return end -- our own query, not the player's
    -- Whatever lands in the listing frame next belongs to that query, not to us —
    -- recorded even with no scan running, because the frame a LATER scan of ours
    -- finds already populated is exactly the one this call is about to fill.
    --
    -- ABOVE THE DEPTH CHECK, DELIBERATELY (D-F.2, and the narrowing the conductor
    -- ratified on 2026-09-05). `bySelf` below suppresses the yield apparatus for a
    -- query another BBB module issued, and NOTHING ELSE: this assignment and the
    -- generation bump further down are the frame-integrity half, which the comment
    -- above SCAN_ADDON_YIELD already states is origin-INDEPENDENT. Widening the
    -- early return above to cover the depth — the shape v2 of the shopping spec
    -- proposed — would let a coordinator's FILTERED page (queryIsFiltered returns
    -- true for any non-empty name) survive into this sweep's page accounting and
    -- its upload, which is the market-data integrity bug this function's own header
    -- names, reached from a new direction.
    framePage = nil -- their query owns the frame now; ours is no longer in it
    -- A query some OTHER BBB module issued (AHCoordinator.lua's targeted search).
    -- It has already invalidated the frame above; what it must not do is spend the
    -- player's step-aside budget, anchor a player episode, or open a window — a few
    -- shopping searches would otherwise use up SCAN_MAX_USER_YIELDS and end the
    -- contribution sweep for the visit.
    local bySelf = (tonumber(BBB.AH_SELF_QUERY_DEPTH) or 0) > 0
    -- Classify while the caller's frames are still on the stack — this function
    -- runs inside their QueryAuctionItems call, and after it returns there is
    -- nothing left to read. Only asked when a yield decision is actually pending:
    -- with no scan running and no start armed, nothing downstream consults it and
    -- formatting a stack per query would be spent for nothing.
    -- A FILTER is somebody searching. Knowing an addon made the call is not enough
    -- to call it background work: when the player searches in a third-party auction
    -- UI, that addon's frames are the only ones on the stack, so origin alone
    -- labels a person's search as a machine's and hands it the short yield —
    -- replacing what they are reading every second and a half. The caller and the
    -- intent are different questions, and this is the second.
    local searchShaped =
        queryIsFiltered(queryName, minLevel, maxLevel, isUsable, qualityIndex, filterData)
    local byAddon = false
    if not bySelf and (scanInProgress or autoStartPending) then
        -- The stack is only worth formatting once the term has failed to settle it.
        byAddon = not searchShaped
            and foreignQueryOrigin(foreignQueryStack()) == "addon"
        local bucket = byAddon and "addon" or "player"
        scanYieldStats[bucket] = (scanYieldStats[bucket] or 0) + 1
    end
    if not scanInProgress then
        -- No scan is running yet, but if an automatic-start retry is pending (the AH
        -- opened while the throttle was busy) the player just took the query slot.
        -- Arm/refresh a user-yield the retry honours before its FIRST query, so it
        -- doesn't grab the throttle the instant the player's query frees it. Do NOT
        -- bump the generation here — that would cancel the pending retry, and we only
        -- want to defer it. A stale hook after AH close no-ops (autoStartPending false).
        if autoStartPending and not bySelf then
            local pendingNow = nowSeconds()
            if byAddon then
                -- The SAME non-refreshing rule as the paged arm, and for both of
                -- its reasons. Assigning unconditionally here would (a) let an
                -- addon SHORTEN a player's pending ten-second deferral to 1.5s, so
                -- the retry fires our page-0 query into the frame they are still
                -- reading, and (b) let a stream arriving faster than
                -- SCAN_ADDON_YIELD push the deadline forward forever — the exact
                -- starvation this change removes, reappearing on the path where no
                -- scan has started yet. Neither arm may drift from the other,
                -- which is why both go through the one helper.
                -- ...including at the boundary. An expired deadline reopened by the
                -- next arriving query is the paged arm's starvation exactly, and
                -- the retry chain makes it worse: each reschedule spends one of
                -- SCAN_MAX_START_RETRIES, so the visit can run out of attempts before our
                -- first query ever leaves. Parking to `pendingNow` lets the retry
                -- take the turn it is owed.
                if autoStartTurnOwed and autoStartRetryYieldUntil <= pendingNow then
                    autoStartRetryYieldUntil = pendingNow
                else
                    autoStartRetryYieldUntil =
                        foreignParkDeadline(pendingNow, true, autoStartRetryYieldUntil)
                end
                autoStartTurnOwed = true
            else
                autoStartRetryYieldUntil = pendingNow + yieldSeconds()
                autoStartTurnOwed = false
            end
        end
        return
    end
    -- Bump the generation (cancels every scheduled worker/tick) and drop the
    -- current page's work. Nothing captured under the pre-browse listing frame
    -- may reach StoreExport.
    scanGeneration = scanGeneration + 1
    scanWork = nil
    -- The getAll traversal those row tables belonged to is being discarded here, and
    -- nothing below can ever use them again: a paged crawl never draws on the pool
    -- (pooledRow refuses paged work by construction), and a traversal is dropped and
    -- the scanner freed. Without this the pool holds a 40,000-row sweep's ~5.5 MB of
    -- five-element tables alive for the rest of the visit, since only abandonScan and
    -- the next StartScan clear it. Same line, same reason, as abandonScan's.
    getAllRowPool = nil
    readinessResume = nil
    -- A readiness chain armed under the OLD generation is now dead and will not free
    -- its own guard (the release below is generation-conditional); retire it here so
    -- the next sweep can arm a chain of its own.
    getAllRecheckScheduled = false
    -- One step-aside budget per auction-house VISIT. The crawl and the player read
    -- the SAME listing frame, so every resumed page query replaces what the player
    -- is looking at; the budget bounds how often one visit may do that — but only
    -- an interruption of ACTIVE work costs a unit. A query arriving while the yield
    -- window is already open interrupts nothing: the crawl has already stepped
    -- aside, so that query only refreshes the window it is already honouring. The
    -- window, not crawl.parked, is the discriminator — finishScan parks the crawl
    -- for the ordinary inter-page interval too, so `not parked` would skip the
    -- single commonest interruption and the budget would never be spent at all. A
    -- getAll (pagedCrawl nil) has no window, so it still counts, as it always did.
    --
    -- That rule is sound and stays. What it cannot do alone is bound the window it
    -- defers to: a query stream faster than SCAN_USER_YIELD refreshed the window
    -- forever, so a budget of three was spent exactly once and the give-up below was
    -- unreachable for the whole visit. SCAN_MAX_YIELD_DEFERRAL bounds ONE episode
    -- instead — the burst is still free, but it can no longer be extended without
    -- end, so the window expires, the crawl gets a turn, and the query after it is
    -- genuinely outside a window and costs the unit it should. See parkDeadline.
    --
    -- ALL OF WHICH IS ABOUT THE PLAYER, and only about the player. The budget
    -- bounds how often one visit may overwrite what a person is reading, and the
    -- episode models a burst of their searches as one intent. Another addon's
    -- crawl is neither: charging it a unit let a second scanner end our sweep for
    -- the visit, and anchoring an episode to it handed that scanner the ceiling.
    -- So an addon-origin query skips both and is paced by SCAN_ADDON_YIELD below.
    local now = nowSeconds()
    local inOpenYieldWindow = pagedCrawl and now < (pagedCrawl.yieldUntil or 0)
    -- A window ANOTHER ADDON opened is not a player episode, and a player query
    -- landing inside one must not be treated as though it were already inside
    -- theirs. Without this distinction the player's query would keep a stale
    -- episode anchor — one whose ceiling may already be in the PAST — and
    -- parkDeadline would clamp their ten-second stand-down to it, resuming the
    -- crawl over the listing they are reading almost at once. Their window is
    -- 1.5s wide, so this is a narrow race, but it lands on the one side of this
    -- change that must never be got wrong.
    local inOpenPlayerWindow = inOpenYieldWindow and not pagedCrawl.yieldFromAddon
    if not bySelf and not inOpenPlayerWindow and not byAddon then
        visitYields = visitYields + 1
    end
    -- Anchor the episode. A query outside an open window always opens a new one. A
    -- query INSIDE a window with no anchor adopts this instant instead of leaving
    -- the ceiling to be recomputed from whichever query happens to arrive next —
    -- that is the unbounded refresh in another costume, and /bbb scan reaches it:
    -- it clears the anchor with the budget while the window that anchor belonged to
    -- is still open (measured: the command re-armed the stall for the whole visit).
    if not bySelf and not byAddon and (not inOpenPlayerWindow or not yieldEpisodeStart) then
        yieldEpisodeStart = now
    end
    if pagedCrawl then
        -- A whole-market download this crawl was parked on is dead: their query owns
        -- the listing frame ours would have answered in, which is the same integrity
        -- rule every other lane here applies. Cleared BEFORE the branches below so a
        -- crawl that carries on — or one that settles — never carries a wait no timer
        -- is still watching, and so its list-updates route back to the paged handler.
        -- "invalidated", not "unchanged-frame": their query owns the listing frame
        -- ours would have answered in, which is a different fact from a frame that
        -- never moved, and the record's whole job is telling the non-answers apart.
        abandonDownloadWait(pagedCrawl, "invalidated")
        if visitYields > maxUserYields() then
            -- Budget spent: the rest of this visit belongs to the player. Export
            -- what the sweep captured rather than interrupting the browse again.
            -- Nothing re-arms the crawl until the auction house is reopened or the
            -- player runs /bbb scan. Cut short, so never complete.
            --
            -- RESUMABLE for exactly that reason: the listing is unfinished and the
            -- only thing that ended the sweep was the player's claim on the query
            -- slot, so the next visit should carry on rather than re-walk the pages
            -- this one already paid for.
            finishPagedSweep(false, false, true, nil, "yield-budget")
            return
        end
        -- Paged sweep in flight: park it and re-arm the yield window. Every foreign
        -- query refreshes the window, so a player who keeps searching never has it
        -- expire into a query mid-browse — up to the episode ceiling, past which the
        -- refresh stops moving and the deadline already set stands.
        -- Whose window this is, for the inOpenPlayerWindow test above on the NEXT
        -- interruption. The owner changes only when this query actually (re)opens
        -- the window: an addon query that left a standing deadline alone did not
        -- take it over, so a player's window stays the player's and an addon's
        -- stays an addon's. A player query always reopens (parkDeadline ignores
        -- the standing deadline), so it always takes ownership.
        local preservedWindow = byAddon and (pagedCrawl.yieldUntil or 0) > now
        -- THE EXPIRY BOUNDARY, which the no-refresh rule alone does not cover. An
        -- addon query arriving at or just after yieldUntil but BEFORE the tick that
        -- window was scheduled to release finds no open window, so it opens a fresh
        -- one — and the generation bump above has already cancelled that tick. A
        -- periodic addon whose callback keeps winning that race starves the crawl
        -- exactly as before, at a period this file cannot control.
        --
        -- So the crawl is owed a turn: once we have parked for an addon, the next
        -- addon query that finds the window EXPIRED may not reopen it. Parking to
        -- `now` makes the re-armed tick below fire with delay 0 rather than being
        -- pushed out again, so their query and ours interleave whatever the phase
        -- relationship. The debt is settled in selfQuery, where a query of ours
        -- actually leaves — not here, and not when a tick merely runs.
        --
        -- A PLAYER park clears the debt instead of honouring it: what the crawl is
        -- owed is a turn against another machine, never one against somebody
        -- reading the frame.
        local owedTurn = byAddon and not preservedWindow and pagedCrawl.turnOwed
        if bySelf then
            -- OUR OWN coordinator query. It invalidated the frame above, which is the
            -- integrity half and is not optional; what it buys the crawl is NO
            -- stand-down at all. A window somebody else opened is left exactly as it
            -- is (this query neither refreshes it nor takes it over), and with none
            -- open the crawl's next turn is due now — so the tick armed below fires
            -- with delay 0 and the two interleave, which is what "neither can starve
            -- the other" has to mean in code.
            if (pagedCrawl.yieldUntil or 0) <= now then pagedCrawl.yieldUntil = now end
        elseif owedTurn then
            pagedCrawl.yieldUntil = now
        else
            pagedCrawl.yieldUntil = foreignParkDeadline(now, byAddon, pagedCrawl.yieldUntil)
        end
        if not bySelf then
            if not preservedWindow then
                pagedCrawl.yieldFromAddon = byAddon
            end
            pagedCrawl.turnOwed = byAddon
        end
        pagedCrawl.parked = true
        -- And the sprint's clock stops here, for the whole episode however many
        -- queries extend it (see noteSprintPark). Recorded at the PARK rather than at
        -- the tick that finds the window open, because at shipped values no tick ever
        -- runs inside one: the wake-up armed below fires at the deadline itself.
        noteSprintPark(now)
        -- And the gate patience clock, on the identical argument and at the identical
        -- moment: a step-aside is not the client refusing us (see noteGatePark).
        noteGatePark(pagedCrawl, now)
        -- The generation bump above invalidated any pending page recheck, and a
        -- sweep that KEEPS its rows never reaches pagedTick's restart branch — the
        -- only other place that used to free the single-chain guard. Release it
        -- here, at the bump, or both recovery arms (OnPagedListUpdate's empty
        -- branch and waitForAnotherListUpdate) stay unreachable for the rest of the
        -- sweep: nothing pending, nothing armable, and /bbb scan answering "a scan
        -- is already running" until the auction house closes.
        releasePageRecheck(pagedCrawl)
        -- KEEP the rows already captured and the page the sweep reached. Resetting
        -- to page 0 here discarded them, so a listing that takes longer to sweep
        -- than the gap between the player's searches could never terminate and an
        -- actively browsing auctioneer uploaded nothing at all. A crawl that has
        -- captured nothing yet still restarts — for it a restart IS a resume, and
        -- it re-stamps scanStartedAt (the consent capture window) correctly, which
        -- a sweep whose earlier rows are retained must not do.
        --
        -- PAGES WALKED, not rows exported. Extraction drops every row without a
        -- positive buyout and every row the client had not resolved, so a crawl six
        -- pages deep into bid-only auctions or a cold item cache holds 300 raw
        -- listings and zero export rows — and used to throw all six pages away on
        -- the player's next click, re-stamping the capture window past the reads it
        -- actually made. pagesSeen is what the comment above means by "captured".
        pagedCrawl.restartRequested = (pagedCrawl.pagesSeen or 0) == 0
        -- Wake at the deadline actually set, not a fixed SCAN_USER_YIELD out. The two
        -- are the same number until the episode ceiling bites; once it does, a fixed
        -- delay would re-arm the wake-up ahead of a deadline that had stopped moving
        -- and the clamp would bound nothing the crawl could act on.
        schedulePagedTick(scanGeneration, math.max(0, pagedCrawl.yieldUntil - now))
        return
    end
    -- A download's traversal in flight (pagedCrawl nil): the retirement destroyed the
    -- crawl that bid for it, and whatever lands in the frame next is their query's
    -- answer, so the traversal is discarded and the scanner freed. No automatic resume.
    --
    -- ONE ARM, whoever started the sweep. There used to be a second, AUTOMATIC arm that
    -- converted the discarded traversal into a fresh crawl, and nothing could reach it:
    -- a traversal exists only after a download landed, a download is bid for by MANUAL
    -- sweeps only (bidWholeMarketDownload), and `scanIsManual` cannot go back to false
    -- inside one sweep. So every traversal a query interrupts is a manual one, and
    -- the manual settle is the whole behaviour; the chat line stays manual-only anyway.
    scanInProgress = false
    currentScanRegion = nil
    getAllPreBatch, getAllPreTotal = nil, nil
    -- The traversal itself read nothing that will be kept, but the retirement that
    -- began it stored the crawl's reading — so the verdict is that capture wherever
    -- there was one, and the zero-read record only where there was not. Until the
    -- zero-read record existed the panel said nothing at all here: the progress
    -- section vanished mid-scan and the player was left to infer from a chat line
    -- whether anything had happened.
    local handled, announced = settleOnRetiredCrawl("list-changed")
    if not handled then recordEmptyOutcome("list-changed") end
    if scanIsManual and not announced then
        self:Print(BBB.LocaleLabel("SCANMSG_LIST_CHANGED",
            "Auction list changed, so nothing was saved. /bbb scan to retry."))
    end
    notifyScanState()
end

function BBB:StartScan(manual)
    -- Default (no argument) is manual: /bbb scan and the existing test surface.
    local isManual = manual ~= false
    -- A REPLICATE-LANE CLIENT ROUTES, it does not refuse, and this arm is ahead of
    -- every gate below because not one of them can answer for that client. Which
    -- clients those are is the lane's own decision (replicateLane).
    --
    -- This method IS the manual scan entry point: Core's `/bbb scan` arm dispatches
    -- here and the panel's "Scan now" button calls it directly, so handing the call on
    -- is what makes the existing command and the existing button reach the replicate
    -- lane — no second slash arm, no second button, and no surface that has to learn
    -- which client it is on. The AUTOMATIC start is not routed through here on such a
    -- client: OnAuctionHouseShow stands down at legacyAuctionClient, and the lane's
    -- own AUCTION_HOUSE_SHOW listener reads the autoscan switch itself.
    --
    -- The gates below stay exactly where they are for every other client. They are
    -- not skipped for this one either: `ReplicateScan.lua` asks the SAME seam
    -- (`ScanSweepAllowed`: consent plus capability, or a standalone install's own
    -- lane) before it asks the client for anything, and the refusals this one prints
    -- are all about a house that client does not have.
    if replicateLane() then
        if type(self.StartReplicateScan) == "function" then
            return self:StartReplicateScan(isManual)
        end
        return
    end
    -- Capability before consent and before region: on a realm running the modern
    -- auction house this addon version has no scan lane at all, and saying so is the
    -- only honest answer to /bbb scan there. Silent on the automatic path, like
    -- every other refusal.
    if not legacyAuctionClient() then
        -- The shared sentence, plus the period a whole chat sentence needs. Four
        -- hand-written copies of this drifted on exactly that period before the
        -- promotion; the method carries none because the two surfaces that join it
        -- into a longer line do not want one.
        if isManual then
            self:Print(BBB:NotScannableText() .. ".")
        end
        return
    end
    -- A CLOCK, before anything else this visit will pace against. nowSeconds() answers
    -- a finite 0 for a client that publishes none, which is what keeps two dozen
    -- arithmetic sites from raising — but 0 is not a clock, so every `now - then` gate
    -- reads zero forever and the sweep would sit in a silence this file's own rules
    -- forbid. Refused at the door instead, with selfQuery's sentence: the remedy for a
    -- clobbered client global is the same /reload either way.
    if not readableClock() then
        if isManual then
            self:Print(BBB.LocaleLabel("SCANMSG_QUERY_REFUSED",
                "The game refused the auction-house query. Try /reload."))
        end
        return
    end
    local region = BBB:GetUploadRegionKey()
    -- The scan-permission seam, as the automatic start asks it: a standalone install
    -- sweeps here too, so the policy rung below is reached only by an install the
    -- helper HAS written to (a hand-replaced AppData.lua over its floor).
    if not region or not BBB:ScanSweepAllowed(region) then
        -- The same arrangement for the two consent rungs: the KEYS are the ones
        -- BBB:ScanStatusText renders, so this refusal and that status line cannot
        -- come to say different things about one closed axis, and the period stays
        -- at the call site. Read through LocaleLabel rather than through the ladder
        -- itself because the branch below has already established WHICH rung this
        -- is, and ScanStatusText asks its own slightly different questions.
        if isManual then
            if not region or not BBB:IsScanUploadSupported(region) then
                self:Print(BBB.LocaleLabel("STATUS_SCAN_UNSUPPORTED",
                    "Auction scan sharing is not available for this game version or region") .. ".")
            elseif BBB:CollectionPolicyUnwritten() then
                -- ScanStatusText's own discriminator: no policy in AppData.lua is the
                -- app's sync still to land, not a signed-out app.
                self:Print(BBB.LocaleLabel("STATUS_POLICY_UNWRITTEN",
                    "The desktop app has not written its settings to this install yet (an addon manager"
                    .. " may have replaced AppData.lua); /reload after the desktop app's next sync")
                    .. ".")
            else
                self:Print(BBB.LocaleLabel("STATUS_SCAN_SHARING_OFF",
                    "Auction scans are not collected; open the BootyBayBroker"
                    .. " desktop app and follow its prompts, then /reload") .. ".")
            end
        end
        return
    end
    -- A scan reads the auctioneer's listing frame, so it needs an auctioneer. The
    -- automatic path can only fire from AUCTION_HOUSE_SHOW, but /bbb scan is
    -- dispatched from anywhere, and CanSendAuctionQuery answers about the THROTTLE:
    -- 15 minutes after the last one it says yes to a getAll in the middle of a
    -- quest, the query answers nothing, and the allowance the next real visit needed
    -- is gone. Refuse with the reason rather than spend it. Placed after consent so
    -- an ineligible player still hears the accurate refusal.
    --
    -- Refused only on PROOF: ahOpen is false once the client has told us the house
    -- closed, and nil before it has told us anything at all. Refusing on nil would
    -- turn "we have not observed an auction house yet this session" into "you are
    -- not at one", which is a guess — and the cost of guessing wrong is refusing the
    -- player's explicit command at the auctioneer. The window it leaves open is one
    -- query, once, before the session's first visit; every /bbb scan after the
    -- player has walked away from an auction house is caught.
    if isManual and ahOpen == false then
        self:Print(BBB.LocaleLabel("SCANMSG_NEEDS_AUCTION_HOUSE",
            "Open the auction house first. A scan reads the auctioneer's listing."))
        return
    end
    -- A NEUTRAL house, by the positive reading only (readAuctionHouseKind): a market of
    -- its own, which no export key can hold. Refused on both paths, said on the manual
    -- one; placed after consent for the reason the guard above is.
    if auctionHouseKind == "neutral" then
        if isManual then
            self:Print(BBB.LocaleLabel("SCANMSG_NEUTRAL_HOUSE",
                "This is a neutral auction house, a market of its own that this"
                    .. " addon does not scan. Use your faction's auction house."))
        end
        return
    end
    if isManual then
        -- An explicit /bbb scan is the player asking for it, so it re-opens the
        -- per-visit step-aside budget an automatic crawl may already have spent —
        -- and closes any episode still open, so the first interruption after the
        -- command opens a fresh one rather than inheriting a spent ceiling.
        visitYields = 0
        yieldEpisodeStart = nil
        -- And re-opens the whole-market download bid, on the same reading: the player
        -- asking for a scan is asking for this visit's budgets again.
        --
        -- NOT the sprint allowance, deliberately, and this is the one budget the
        -- sentence above does not cover. Re-opening it would let a command the player
        -- can repeat buy unbounded floor-free querying, which is the one thing the
        -- allowance exists to bound; the step-aside budget and the download bid have
        -- per-visit ceilings of their own that a re-open cannot escape.
        downloadSpent = false
    end
    if scanInProgress then
        if isManual then
            -- Scans start automatically on auction-house open, so a scan is usually
            -- already in flight when the player runs /bbb scan. Returning silently
            -- made the addon's only command look dead. Adopt the running scan as
            -- manual so its completion is reported to the player who asked.
            scanIsManual = true
            self:Print(BBB.LocaleLabel("SCANMSG_ALREADY_RUNNING",
                "A scan is already running. It will report when it finishes."))
        end
        return
    end
    -- legacyAuctionClient() reads an ABSENT IsUsingLegacyAuctionClient as "this
    -- client is old enough that legacy is the only auction house there is" — the
    -- right call for an old client, and exactly what a future Classic build that
    -- dropped BOTH the predicate and the legacy API would also present. Every other
    -- reader in this file feature-detects for that reason (selfQuery, pagedTick, the
    -- InitScanner hook); these two were the ones that did not, and a bare call here
    -- raises straight out of the UNWRAPPED /bbb scan handler. The refusal is the
    -- modern-auction-house copy above, because that is what the situation is.
    if not _G.CanSendAuctionQuery then
        if isManual then
            self:Print(BBB:NotScannableText() .. ".")
        end
        return
    end
    -- A gate that RAISED is not a shut gate, and this arm is why the reader answers a
    -- third value: the refusal above is about a client with no auction house, the one
    -- below is about a throttle that clears on its own, and neither is true of a
    -- CanSendAuctionQuery some other addon hooked. That one gets selfQuery's own
    -- sentence — the client refused the call, so /reload — because it is the same
    -- fact one function over.
    local canQuery = auctionQueryGate()
    if canQuery == nil then
        if isManual then
            self:Print(BBB.LocaleLabel("SCANMSG_QUERY_REFUSED",
                "The game refused the auction-house query. Try /reload."))
        end
        return
    end
    if not canQuery then
        -- The one place this sentence is accurate: the client's own gate is shut and
        -- it really does clear on its own. The selfQuery arm below, which used to
        -- share it, is a raised call and gets its own.
        --
        -- ONCE PER REFUSAL EPISODE. The sentence is true on every attempt, and a
        -- player who cannot start a scan types the command again — so the accurate
        -- message became the addon's loudest one, three and four lines deep in a chat
        -- frame, for a condition that is the client's and not theirs. Repeating a fact
        -- the player has already been told is how a message stops being read. The flag
        -- is cleared the moment the gate is observed open (below, and in pagedTick when
        -- a query actually goes out), i.e. when the episode this refers to has ended.
        -- Note the commonest cause of a repeat is now gone anyway: a live sweep no
        -- longer dies on a shut gate, so a second /bbb scan reaches the "already
        -- running" adoption above rather than this arm at all.
        if isManual and not throttleNoticeGiven then
            throttleNoticeGiven = true
            self:Print(BBB.LocaleLabel("SCANMSG_THROTTLE_BUSY",
                "Can't query the auction house right now. Wait a few seconds."))
        end
        return
    end
    -- The gate is open, so whatever episode the message above was speaking about is
    -- over and the next one may speak again.
    throttleNoticeGiven = false
    currentScanRegion = region
    scanIsManual = isManual
    scanGeneration = scanGeneration + 1
    scanInProgress = true
    scanEventCount = 0
    -- Beside the readiness budget, because they are the two halves of the same round
    -- trip and a leftover count from the previous sweep would shorten either one.
    getAllFrameChecks = 0
    scanWork = nil
    pagedCrawl = nil
    -- A new sweep supersedes the last one's verdict. Cleared HERE, in the commit
    -- block, rather than at the finish: it is what keeps a settled-sweep sentence
    -- from ever rendering beside a running one, since every surface reads
    -- GetScanProgress().running first and GetLastScanOutcome() only when it is false.
    lastOutcome = nil
    -- And the last sweep's retirement, which no ending of this one may report.
    retiredCrawl = nil
    -- A watchdog left pending by the previous sweep is already dead (the generation
    -- bump above); clear the guard so this sweep can arm its own.
    getAllRecheckScheduled = false
    readinessResume = nil
    -- The page-size measurement is per SWEEP, so a fresh one measures its own client
    -- rather than inheriting a bound from a listing it has not read. Until it measures
    -- anything the download lane's page-size invariant runs on `pageRowLimit()` alone,
    -- which is what it always ran on — see lastPageBatchSeen.
    lastPageBatchSeen = nil
    -- And the automatic-start retry this sweep supersedes. The generation bump has
    -- already cancelled its pending timer, but the FLAG outlived it: autoStartRetry
    -- returns on its generation guard BEFORE clearing autoStartPending — correctly,
    -- since a stale timer must not clobber a newer visit's state — and nothing else
    -- cleared it for the CURRENT visit, so it read as "a start is pending" for the
    -- rest of that visit. Two costs, one already paid: every foreign query kept
    -- taking the classifier branch (a formatted debugstack, and a yield stat moved)
    -- over a sweep that had settled, and the "waiting to start" reason
    -- GetScanProgress now derives from this flag would have been permanently true.
    -- Retired HERE, in the commit block, beside the two chains above it, because
    -- this is the moment the retry it describes is cancelled.
    autoStartPending = false
    autoStartRetryYieldUntil = 0
    autoStartTurnOwed = false
    getAllRowPool = nil
    -- A fresh sweep starts at the tier's own pace. The governor's backoff describes
    -- one moment of one visit — a loading screen, a raid boss, another addon's
    -- burst — and letting it survive into the next sweep would let a single bad
    -- frame permanently throttle a player who never saw a problem again.
    paceScale = 1
    lastPaceSampleAt = nil
    -- And this is the only moment the client's frame rate can be read without the
    -- sweep in it, which is what makes the relative back-off honest: everything
    -- sampled from here on is "the machine WITH the scan on it", and comparing that
    -- against a reading taken the same way answers nothing (see SCAN_PACE_DROP_RATIO).
    -- Unreadable leaves the governor on its absolute thresholds alone.
    paceBaseline = readFramerate()
    -- Capture-window start (consent lower bound). Reset on every restart-from-page-0
    -- in pagedTick, since a restart discards prior rows and re-begins the window.
    scanStartedAt = BBB:ServerNow()
    -- The same instant, kept for the READOUT rather than for the export — one read
    -- of the server clock, two uses, so the two stamps cannot disagree at the start.
    -- They part company later, and that is the point: restoreResumePoint moves
    -- scanStartedAt back to the resumed capture window and leaves this one alone, so
    -- a continued crawl reports the age of THIS visit rather than of the cursor it
    -- picked up. Not reset by a restart either: the player has been watching since
    -- the sweep began, whatever the sweep since decided to discard.
    sweepStartedAt = scanStartedAt
    sweepStartedFrame = nowSeconds()
    -- THE SPRINT'S CLOCK STARTS WHEN THE SWEEP DOES, and this line is the whole of
    -- the fix for a wedge that made SCAN_SPRINT_MAX_SECONDS unreachable.
    --
    -- The anchor was planted in exactly one place — sprintTick — whose three call
    -- sites all sit inside or downstream of pagedTick. A crawl that advances only
    -- through the empty-batch recheck chain (an early AUCTION_ITEM_LIST_UPDATE
    -- carrying `(0, totalAuctions)`, which is the ordinary opening shape of a busy
    -- realm) NEVER re-enters pagedTick, so the anchor was never planted, and
    -- isSprinting's `visitSprintStartedAt or now` reading made an UNSET anchor read as
    -- "the window just started". Measured on the harness: `sprinting` answered true
    -- for 39 s of a 20 s window, one query went out for the whole visit, the share
    -- percentage was nil throughout so the panel's bar never appeared at all, and the
    -- line read `scanning — 0 of 145,356 listings`. The de-escalation the twenty
    -- seconds exist for lived in the one function the wedge could not reach.
    --
    -- WHEN NIL ONLY, so sprintTick's own planting is untouched and keeps its meaning
    -- for every visit that reaches it first: a second sweep in one visit (a /bbb scan
    -- after an automatic one settled) inherits the visit's existing anchor rather than
    -- buying itself a fresh twenty seconds, which is the same rule that keeps the
    -- sprint's ROW allowance visit-local (see SCAN_SPRINT_ROWS).
    --
    -- The invariant this establishes, and the one test_scan_megarealm asserts
    -- directly: isSprinting cannot answer true for longer than
    -- SCAN_SPRINT_MAX_SECONDS of visit wall clock, by any control-flow path.
    if not visitSprintStartedAt then visitSprintStartedAt = nowSeconds() end
    -- EVERY legacy-auction-house sweep begins as the paged crawl, and that is the
    -- 2026-08-18 change. The whole-market download used to be taken FIRST whenever the
    -- server sanctioned one, which spent the visit's first thirty to forty seconds
    -- waiting on an answer the sweep held nothing without — measured on a 135,780-listing
    -- TBC realm the player reloaded thirteen seconds in, banking nothing at all, and
    -- leaving the NEXT visit with the allowance already gone. The download is still taken,
    -- from inside the crawl, once the sprint has banked rows worth keeping: see the bid in
    -- finishScan and the wait it parks on.
    --
    -- A completed sweep exports as "partial": the wire enum is exactly {getAll, partial}
    -- (packages/protocol) and the desktop parser rejects anything else (savedvars.rs), so
    -- "partial" is the honest existing value for the non-getAll query mechanism. Adding a
    -- "paged" value would be a wire change and is out of scope. The bid re-stamps this to
    -- "getAll" at the moment a download is identified, and only then.
    currentScanType = "partial"
    getAllPreBatch, getAllPreTotal = nil, nil
    pagedCrawl = {
        region = region,
        page = 0,
        seen = 0,
        rows = {},
        pagesSeen = 0,
        lastQueryAt = nowSeconds(),
        yieldUntil = 0,
        restartRequested = false,
        parked = false,
        responsePending = false,
        restarts = 0,
        pageEvents = 0,
        emptyChecks = 0,
        frameWaitChecks = 0,
        resolutionChecks = 0,
        refusedQueries = 0,
        midPageChecks = 0,
        recheckScheduled = false,
        recheckSeq = 0,
        totalMoved = false,
    }
    -- The one paged entry point, and so the one place a checkpoint is restored. A
    -- crawl an earlier visit parked continues from the page it never banked instead of
    -- re-walking the realm:
    -- on a 40,000-row listing at 50 rows a page that is 800+ pages, so starting
    -- over is the difference between a market this account ever finishes reading
    -- and one it does not. Everything downstream — the query below, the response
    -- watchdog, the correlation snapshot — reads crawl.page, so the resume needs
    -- no special case beyond being applied before any of them.
    --
    -- Held onto until the query has actually gone out. restoreResumePoint takes
    -- the checkpoint at its second line so it can never be applied twice, which
    -- means that between the take and the query the cursor exists ONLY on this
    -- crawl table — and abandonScan below nils that table without touching the
    -- checkpoint, deliberately (its own comment says why). A raise inside
    -- QueryAuctionItems therefore silently cost the cursor for the rest of the
    -- session and sent the next visit back to page 0, on exactly the misbehaving
    -- realm that raises repeatedly. Reinstated only when the restore actually
    -- CONSUMED it: a checkpoint the validity checks discarded is not a cursor to
    -- put back.
    local carried = resumePoint
    local resumed = restoreResumePoint(pagedCrawl)
    -- The same arming pagedTick does before ITS query, through the same function
    -- so the two cannot drift: the first page is a page like any other, and the
    -- frame it is asked against is the one the player was just browsing.
    armPreFrame(pagedCrawl)
    -- The same sort pin pagedTick applies before every other page, through the same
    -- function so the first page is not the one page served in an order of its own.
    pinListSort()
    if not selfQuery("", nil, nil, pagedCrawl.page, false, 0, false, false, nil) then
        if resumed then resumePoint = carried end
        -- The paged twin of the getAll arm's record, for the same reason. The label is
        -- the one the running crawl's own refusal budget already uses: the client would
        -- not take our query, and here it would not take the FIRST one.
        recordEmptyOutcome("query-refused")
        abandonScan()
        -- The paged twin of the getAll arm's raise, and the same distinction.
        if isManual then
            self:Print(BBB.LocaleLabel("SCANMSG_QUERY_REFUSED",
                "The game refused the auction-house query. Try /reload."))
        end
        return
    end
    pagedCrawl.responsePending = true
    -- The contention detector's window, opened here exactly as pagedTick opens it for
    -- every later page: a query went out, so a watchdog that fires with this count
    -- unmoved says no list-update reached us at all. See listingContended.
    pagedCrawl.queryListUpdates = listUpdatesSeen
    -- The watchdog is armed for the page actually asked for; it stands down only
    -- when crawl.page still matches, so a resumed sweep that passed 0 here would
    -- never be watched at all.
    scheduleResponseTimeout(scanGeneration, pagedCrawl.page)
    if isManual then
        if resumed then
            -- ONE-BASED for the player. The cursor is 0-based internally, and
            -- "resuming at page 0" reads as a bug rather than as a crawl that
            -- has already banked its first page.
            self:Print(BBB.FormatLabel("SCANMSG_RESUME_PAGE",
                "Resuming scan at page %d…", pagedCrawl.page + 1))
        else
            -- "Throttled" is this file's word for the paged query mechanism; to
            -- a player it reads as "this run is degraded", when it is the
            -- ordinary path on any realm the server does not sanction a getAll
            -- for. The crawl's one real requirement goes here instead, since
            -- closing the auction house is what cuts it short.
            self:Print(BBB.LocaleLabel("SCANMSG_START_PAGED",
                "Reading the auction house page by page. Leave the window open."))
        end
    end
    -- At the same point in the same story: the crawl exists, its first page has been
    -- asked for, and every field a surface reads is settled.
    notifyScanState()
end

-- The inter-turn delay is the pacing tier's, not a hard 0. Zero only on `fast`,
-- which keeps the shipped once-per-frame cadence; every slower tier buys the player
-- whole frames the sweep does not appear in at all, which is the only thing that
-- pays them back however small the per-turn budget gets.
local function scheduleScanWork(generation)
    scheduleGuarded(paceTickDelay(), function()
        processScanWork(generation)
    end)
end

-- Both finishers report through here so "captured but not stored" can never be
-- announced as "complete — /reload to sync", and so each refusal is reported as
-- the thing that actually happened rather than as whichever refusal came first.
--
-- The manual/automatic split lives HERE and nowhere else (owner request
-- 2026-08-02). A STORED result is announced on both triggers: the player asked to
-- know that their scan finished and what it captured, and a capture happens at
-- most once or twice per auction-house visit. Every REFUSAL and every error stays
-- manual-only — an ineligible or superseded sweep would otherwise explain itself
-- on every single visit, which is the nagging the fully-silent automatic path was
-- introduced to prevent. The automatic arm additionally requires rows: both
-- callers already guard on `#rows > 0`, and stating it again here means a future
-- caller cannot make the automatic trigger announce an empty capture.
-- `complete` is the finisher's OWN argument, and it is the whole of what this
-- function was missing. Branching on `stored` alone announced "scan complete" over
-- a crawl that had banked one page of six and been parked by the player walking
-- away — the finish path this file itself calls the normal way a multi-minute crawl
-- ends — while the panel rendered the identical record through ScanOutcomeText as
-- "scan stopped early". The verdict is now asked ONCE, in Core's shared
-- capturedEverything, so the two surfaces cannot name different ones for one sweep
-- without failing a test.
--
-- The counts go through the same phrase builders every other surface uses, for the
-- reason the drift above is an instance of: this printed a bare "%d" while the
-- panel grouped and pluralized the same number in the same second.
--
-- Both formatters are FEATURE-DETECTED, unlike the other Core methods this file
-- calls (StoreExport, ServerNow, ScanSweepAllowed) — and the difference is
-- what each one is worth. Those are the work; these are the sentence ABOUT the
-- work, and both callers reach here having just banked rows, from inside a bare
-- C_Timer closure. A raise would be caught by scheduleGuarded, which abandons the
-- sweep — so an absent renderer would cost the capture rather than the line
-- describing it. Losing the sentence is the strictly better failure.
--
-- OUTCOME, not "stored": `stored` is one of the two branches this function has, and
-- the other — the refusals StoreExport hands back as `reason` (kept-better,
-- no-clock, identity, ruleset) and the swept-nothing case — is the half a reader
-- hunting for "why did my scan say that?" is actually looking for. A name that claims
-- one branch sends them past the function that owns both.
reportStoreOutcome = function(complete, stored, reason, count, uniqueCount)
    if stored then
        if not (scanIsManual or (count and count > 0)) then return end
        -- One record, two renderers, no shared string: this names the ACTION the
        -- player still owes (chat has no Sync now button under it) while the panel
        -- names a STATUS above one.
        local captured = BBB.ScanCaptureText and BBB:ScanCaptureText({
            complete = complete and true or false,
            stored = true,
            rows = count,
            uniqueCount = uniqueCount,
        })
        -- Only a capture is announced. A count this file will not measure with, and
        -- a zero, both answer nil — and a zero cannot reach here anyway, since both
        -- callers store only what they hold rows for.
        if captured then BBB:Print(captured) end
        return
    end
    if not scanIsManual then return end
    -- The count comes straight off a row array, so this can only be refused over a
    -- record this file could not have produced. Saying nothing is the same trade
    -- ScanOutcomeText makes: a sentence built around a number nothing will measure
    -- with reads exactly as truthfully as a real one.
    local captured = BBB.ListingPhrase and BBB:ListingPhrase(count)
    if not captured then return end
    if reason == "kept-better" then
        BBB:Print(BBB.FormatLabel("SCANMSG_KEPT_BETTER",
            "Scan finished: %s captured, keeping the larger recent scan already saved.",
            captured))
    elseif reason == "ruleset" then
        BBB:Print(BBB.FormatLabel("SCANMSG_RULESET",
            "Scan finished: %s captured, but this character's WoW Forever ruleset could not be confirmed, so nothing was saved.",
            captured))
    elseif reason == "no-clock" then
        BBB:Print(BBB.FormatLabel("SCANMSG_NO_CLOCK",
            "Scan finished: %s captured, but the game published no server time to stamp them with.",
            captured))
    elseif BBB.IsStandalone and BBB:IsStandalone() then
        -- An install running without the desktop app uploads nothing, so "for upload"
        -- would name a lane it does not have; the refusal is the same one (StoreExport
        -- keys the local store by the same identity), and so is its outcome.
        BBB:Print(BBB.FormatLabel("SCANMSG_UNRESOLVED_IDENTITY_STANDALONE",
            "Scan finished: %s captured, but this character's realm or faction could not be resolved, so nothing was saved.",
            captured))
    else
        BBB:Print(BBB.FormatLabel("SCANMSG_UNRESOLVED_IDENTITY",
            "Scan finished: %s captured, but this character's realm or faction could not be resolved for upload.",
            captured))
    end
end

-- The verdict of a download traversal that ENDED WITHOUT STORING ANYTHING OF ITS OWN,
-- after the retirement had already written the crawl's reading. Returns two booleans:
-- whether the verdict was written here, and whether a chat line was printed.
--
-- Four endings reach this and each used to write the zero-read verdict, so the panel
-- read "no listings were read" and a manual sweep printed "nothing was saved" or "the
-- auction house never answered" over the sprint's rows on disk: a query that
-- invalidates the traversal, a re-fire over a forced one, the page-bound refusal
-- budget, and a download whose every row the export filter drops. The failed-turn
-- salvage is the fifth, and passes `cause` so its "sweep-failed" survives the verdict.
--
-- WHAT THE RETIREMENT DID decides the answer. Stored: the verdict is that capture,
-- stopped early and resumable, and the chat announces it exactly as a stored fragment
-- anywhere else is announced. Refused (kept-better, no clock, identity): the verdict
-- carries the refusal, and the caller keeps its own sentence, which is true there —
-- nothing of this sweep was saved. Nothing written (no rows, or no page of its own):
-- the caller's zero-read verdict is the true one, and this answers false.
settleOnRetiredCrawl = function(stopReason, cause)
    local commit = retiredCrawl
    retiredCrawl = nil
    if not commit or not (commit.stored or commit.reason) then return false, false end
    noteVisit("stopReason", stopReason)
    lastOutcome = {
        complete = false,
        resumable = true,
        parked = commit.parked,
        stored = commit.stored,
        reason = cause or commit.reason,
        rows = commit.rows,
        banked = commit.banked,
        seen = commit.seen,
        pages = commit.pages,
        manual = scanIsManual and true or false,
    }
    if not commit.stored then return true, false end
    reportStoreOutcome(false, true, nil, commit.rows, commit.uniqueCount)
    return true, true
end

-- WHY a download's traversal ended, out of the closed vocabulary finishPagedSweep
-- lists. One expression rather than the two identical ones that used to sit at the
-- export and the visit record: they are the same question asked of the same table, and
-- the file has already paid once for a give-up label that two sites could disagree
-- about.
--
-- `cutShort` comes FIRST because it names an ending imposed from OUTSIDE the traversal
-- — the auction house closing over it, the player logging out — and every other label
-- here is a statement about the traversal's own progress. A frame that held the whole
-- advertised set, walked half way and then interrupted has `work.complete` true and no
-- budget spent, so without this arm it would read as a finished download.
local function downloadStopReason(work, complete)
    return work.cutShort
        or (work.truncated and "row-cap")
        or (work.force and "download-forced")
        or (complete and "download-complete" or "download-partial")
end

finishGetAllScan = function(work)
    local rows = work.rows
    local region = work.region
    scanInProgress = false
    currentScanRegion = nil
    scanWork = nil
    getAllPreBatch, getAllPreTotal = nil, nil
    readinessResume = nil
    -- These rows are about to be handed to StoreExport, so the pool must not offer
    -- any of them to a later sweep to overwrite in place.
    getAllRowPool = nil
    -- Declared out here so the outcome record below is written on BOTH arms: a
    -- getAll that settled with nothing read is a verdict too ("no listings were
    -- read"), and it is one of the states the panel had no way to show.
    local complete, stored, reason = false, false, nil
    -- RAW listings the traversal walked out of the frame, against `rows` — the ones
    -- the export filter kept. The extract cursor IS that count: `index` is the next
    -- row to read, so index - 1 is what the pass got through, whether it stopped at
    -- the end of the batch or at the row cap. Zero while the traversal never reached
    -- a row, which is what a download that never landed looks like — and the one
    -- number that tells that apart from a download that landed holding nothing the
    -- filter keeps. Read here, before the arms, because the fallback arm turns on it.
    local seen = math.max(0, (work.index or 1) - 1)
    -- Whether the verdict below is the retirement's rather than this traversal's.
    local retired = false
    if #rows > 0 then
        -- A getAll is one whole-listing download, so its completeness signal is
        -- exactly that: one page, against the total the client advertised. It counts
        -- as COMPLETE only when the frame held the whole advertised set, the
        -- readiness budget did not have to force the traversal past unresolved rows,
        -- and the row cap did not cut it short.
        --
        -- `cutShort` is the fourth disqualifier and the one imposed from outside: a
        -- traversal the auction house close or the logout settled read only as far as
        -- its cursor, whatever the frame held (see downloadStopReason).
        complete = work.complete and not work.force and not work.truncated
            and not work.cutShort
        -- A TRAVERSAL THAT STOPPED SHORT OF THE MARKET PRICES NOTHING OF ITS OWN. The
        -- frame is in SERVER order, not the crawl's pinned unit-price order, so a walk the
        -- close, the logout, a failed turn or the row cap stopped part way, or a frame
        -- that held only part of the advertised set, is a slice: its per-item minimum is
        -- no item's cheapest wherever a cheaper listing sits past it, and the scan-fresh
        -- source would publish that figure over the delivered min buyout as the newer
        -- reading (bidWholeMarketDownload's over-cap refusal states the same hazard). The
        -- slice's rows still reach disk. Its prices are the crawl's the retirement took
        -- this visit, whose sorted pages hold every item they read at its cheapest, or
        -- none (an empty summary is an answer: rebuildScanPrices). A forced traversal
        -- walked the whole frame and skipped only the rows the client had not resolved,
        -- which the replicate lane's unresolved rows price by too, so it prices as before.
        local priceMap = work.priceMap
        if work.cutShort or work.truncated or not work.complete then
            priceMap = (retiredCrawl and retiredCrawl.priceMap) or {}
        end
        stored, reason = BBB:StoreExport(rows, region, {
            pagesSeen = 1,
            -- The READABLE total, nil when the client published none — never
            -- `work.numTotal`, which defaults to the batch size and would put a
            -- fabricated market size on the wire. Same field, same rule and same name
            -- as the crawl's (recordListingTotal: a nil total is UNREADABLE, not
            -- zero), so a reader of an envelope need not know which lane wrote it.
            listingsTotal = work.listingsTotal,
            complete = complete,
            -- The download lane's own labels, out of the same closed vocabulary the
            -- crawl uses (finishPagedSweep lists it). A reader must not have to know
            -- which lane wrote a file to know how it ended — and a download has
            -- nothing to come back for, which is worth stating rather than leaving
            -- to be inferred from an absent field.
            stopReason = downloadStopReason(work, complete),
            resumable = false,
            seen = seen,
            priceSummary = priceMap,
        })
        -- The scan-fresh price source takes this sweep's map, and ONLY where the
        -- write landed: `stored` is StoreExport's own verdict, so every refusal it
        -- makes (kept-better, unresolvable identity, no clock) leaves the incumbent
        -- snapshot describing the incumbent envelope.
        adoptScanPrices({ priceMap = priceMap }, stored)
        reportStoreOutcome(complete, stored, reason, #rows, work.uniqueCount)
        -- A whole-market download that actually landed on disk supersedes any
        -- parked crawl of the same market: there is nothing left for that cursor to
        -- add. STORED and COMPLETE together, never either alone — a refused write
        -- (kept-better, no clock, unresolvable identity) put nothing in the file,
        -- and a forced or truncated traversal is a slice, so both leave the
        -- checkpoint as the better route back to a full reading.
        if stored and complete then clearResumeForCompletedKey() end
    else
        -- Settled with nothing of its own (empty AH, every row dropped by the export
        -- filter, or a budget spent with no resolved rows): do NOT clobber a prior
        -- export. What this sweep DID save is the retirement's commit, which is on disk
        -- underneath and is the verdict wherever there was one.
        --
        -- There is no crawl to hand the listing back to here, even when the traversal
        -- walked no row: a non-paged traversal is built only after the retirement has
        -- destroyed the crawl that bid for it (OnAuctionListUpdate), so a traversal
        -- that read nothing settles as a download like any other.
        local announced
        retired, announced = settleOnRetiredCrawl(downloadStopReason(work, complete))
        if scanIsManual and not announced then
            BBB:Print(BBB.LocaleLabel("SCANMSG_EMPTY",
                "Scan finished: no listings captured (auction house empty or not ready)."))
        end
    end
    -- The download lane's twin of the crawl's visit record. `pagesSeen` is 1 exactly
    -- when the download landed, which is the same signal StoreExport is handed above.
    noteVisit("pagesSeen", #rows > 0 and 1 or 0)
    noteVisit("rowsBanked", #rows)
    noteVisit("stopReason", downloadStopReason(work, complete))
    if retired then
        notifyScanState()
        return
    end
    -- A getAll is one download and has nothing to come back for, so it is never
    -- resumable and never parks a cursor. `pages` is 1 exactly when the download
    -- landed, which is the same signal StoreExport is handed above.
    lastOutcome = {
        complete = complete and true or false,
        resumable = false,
        parked = false,
        stored = stored and true or false,
        reason = reason,
        rows = #rows,
        -- A getAll is one download with nothing to continue, so every row it holds
        -- was read in this visit and the two counts agree by construction.
        banked = #rows,
        -- Read above, before the arms — see the note at its declaration.
        seen = seen,
        pages = #rows > 0 and 1 or 0,
        manual = scanIsManual and true or false,
    }
    -- The verdict is written; a surface reading it from inside this call gets the
    -- finished record rather than a sweep half-way out of flight.
    notifyScanState()
end

-- The crawl's sprint is spent and the listing is not finished: ASK FOR THE WHOLE
-- MARKET, once, and park on the answer. Returns whether the crawl parked; a false
-- answer means the caller schedules the next page exactly as it always did.
--
-- WHY THE ORDER IS THIS WAY ROUND. The download used to be taken first, before a
-- single row was banked, on the reasoning that one coherent whole-market snapshot
-- strictly dominates a stitched page walk. It still does — when it arrives. What the
-- old order also did was stake the WHOLE visit on that arrival: the sweep held
-- nothing while it waited, the recovery budgets were measured in re-reads rather than
-- in the wall clock a large realm actually needs, and a player who reloaded at
-- thirteen seconds (the measured case, Nightslayer-US Horde, 2026-08-18) banked
-- nothing at all and left the next visit with the server's allowance already gone.
-- Bidding AFTER the sprint reverses only the stake: six hundred rows are already
-- banked and resumable, so the wait now costs the visit the difference between a
-- download and a few more pages — and can therefore be a generous TIME bound (see
-- SCAN_GETALL_WAIT) instead of a budget the download was always going to outlast.
--
-- ONCE PER VISIT, whatever the answer (see downloadSpent). Every refusal below is
-- recorded on the visit record rather than merely returned, because "does a getAll
-- ever come back on this realm" is precisely the question no surface could answer
-- before — and the refusals are half of it.
--
-- NO ANSWER OF OURS MAY BE OUTSTANDING. The correlation snapshot taken here is what
-- tells the download from whatever is already in the shared listing frame, and the
-- thing already in it has to be a frame we can recognise: our own last page. Called
-- from finishScan's advance, which runs with the page just extracted and
-- responsePending already cleared, so the guard is a statement of that invariant
-- rather than a wait.
local function bidWholeMarketDownload(crawl)
    if downloadSpent or crawl.awaitingDownload then return false end
    if sprintTick(crawl) then return false end
    if crawl.responsePending then return false end
    -- The sprint is over from here whichever way this goes, so the polite floor
    -- governs the rest of the visit even when no download is asked for.
    if not visitSprintDone then
        visitSprintDone = true
        noteVisit("sprintPages", crawl.pagesSeen or 0)
        noteVisit("sprintRows", visitRowsRead)
        noteVisit("sprintDoneAt", BBB:ServerNow())
    end
    downloadSpent = true
    -- MANUAL SWEEPS ONLY (owner directive 2026-07-21: "the getAll full-dump pattern is
    -- the thing to move away from for the automatic path").
    --
    -- The whole-market download is the single most expensive thing this addon can ask
    -- a legacy client for, and the cost is not ours: the client's `canDoGetAll`
    -- allowance is a per-SESSION resource shared with everything else the player runs,
    -- and the community's own full-scan implementations hard-code a fifteen-minute
    -- countdown against it (cited in docs/addon-design.md, never here). Spending it
    -- unattended means a visit the player did not ask for can park the crawl on
    -- SCAN_GETALL_WAIT — three minutes — and leave the allowance gone for the visit
    -- they DID ask for. Measured in the field: a visit spent its allowance on a
    -- download the server never answered and banked nothing, and the next visit,
    -- thirteen seconds later, had none left.
    --
    -- So the automatic path now goes straight from its sprint to the paced crawl, which
    -- is the lane that produces rows on every visit whether or not a download is
    -- sanctioned, and /bbb scan — a player, present, asking — is what bids. The bid's
    -- ENTIRE machinery is untouched behind that: the correlation snapshot, the wait,
    -- the three frame rules, the fallback to paging when the download reads nothing.
    --
    -- BELOW the sprint latch above, deliberately. Ending the sprint is what hands the
    -- rest of the visit to the polite floor, and that is true whether or not a download
    -- is asked for; the automatic visit must not keep sprinting merely because it
    -- stopped bidding. `downloadSpent` is set above it for the same reason it always
    -- was — one bid per visit, answered or refused — and a later /bbb scan re-opens it.
    if not scanIsManual then
        noteVisit("getAllOutcome", "manual-only")
        return false
    end
    -- A corrupt scanner preference must not decide the download for the player either
    -- way: unreadable falls back to the same default an absent `getAll` key gets.
    local sc = BBB:ProfileTable("scanner")
    if sc and sc.getAll == false then
        noteVisit("getAllOutcome", "pref-off")
        return false
    end
    -- A MARKET LARGER THAN THE ROW CAP CANNOT BE DOWNLOADED WHOLE, and the crawl already
    -- knows the size from the pages it read. A download frame is in SERVER order, not
    -- sorted, so capping it keeps the first SCAN_MAX_ROWS rows and the minimum over them
    -- is not an item's cheapest buyout wherever its cheaper listings sit past the cap
    -- (or past the client's own batch ceiling, just above the cap on these clients).
    -- The scan-fresh source would publish that minimum, and Bridge's arbitration lets it
    -- replace the delivered min buyout because it is newer. Such a slice would also buy
    -- nothing the sprint has not already banked: it is incomplete, so the server keeps
    -- only its row count and grants the same window the sprint's rows earn. The crawl
    -- pins the unit-price sort, so every item it reads is at its true cheapest; it
    -- carries on, and the session's download allowance is kept. An unreadable total
    -- bids as before, because nothing says the market will not fit.
    local total = crawl.listingsTotal
    if type(total) == "number" and total > scanMaxRows() then
        noteVisit("getAllOutcome", "over-cap")
        return false
    end
    if not _G.CanSendAuctionQuery then
        noteVisit("getAllOutcome", "not-sanctioned")
        return false
    end
    -- CONTAINED, like pagedTick's read of the same gate one function over. It used to
    -- be unprotected on the argument that scheduleGuarded's pcall would catch the
    -- raise anyway; that holds for a turn reached through a timer and not for this
    -- one, which `/bbb scan` also reaches directly through the unwrapped slash
    -- handler. A gate that will not answer is not a sanction, so the download bid is
    -- declined with the same word an unsanctioned one gets.
    local canQuery, canGetAll = auctionQueryGate()
    if not canQuery or not canGetAll then
        -- The server does not sanction a whole-market download right now. Not an
        -- error and not worth a retry chain: the crawl is already reading this
        -- listing, and it simply carries on.
        noteVisit("getAllOutcome", "not-sanctioned")
        return false
    end
    -- Snapshot the browse frame at the instant we ask, so the answer can be told from
    -- what is already in it. Armed on ANY populated frame, unlike the old getAll-first
    -- site which armed only over a foreign one: the frame here holds OUR own last
    -- sprint page, which is exactly the thing a re-fire would present as a download.
    --
    -- A plain `guard and f()` here would adjust the call to ONE value and leave
    -- preTotal permanently nil — the snapshot then records (batch, batch) and a
    -- PARTIAL leftover (batch < total) sails past the correlation check as "our"
    -- download. The tuple reader keeps both returns, which is why it exists.
    local preBatch, preTotal = auctionItemCounts("list")
    preBatch = tonumber(preBatch) or 0
    if preBatch > 0 then
        getAllPreBatch, getAllPreTotal = preBatch, tonumber(preTotal) or preBatch
    else
        getAllPreBatch, getAllPreTotal = nil, nil
    end
    -- blind full query: name="", no filters; getAll true → whole-AH download.
    if not selfQuery("", nil, nil, 0, false, 0, true, false, nil) then
        -- The call raised, so the query never went out and there is nothing to wait
        -- for. Nothing else changes: the crawl still holds its rows and its cursor,
        -- and the caller schedules its next page. Recorded as "not-sanctioned"
        -- because that is what it amounts to from the crawl's side — no download was
        -- asked for — rather than inventing an outcome for a client that threw.
        noteVisit("getAllOutcome", "not-sanctioned")
        getAllPreBatch, getAllPreTotal = nil, nil
        return false
    end
    -- The download's own budgets, zeroed rather than inherited: the crawl's page
    -- counters have nothing to say about how long a whole-market answer takes.
    scanEventCount = 0
    getAllFrameChecks = 0
    scanWork = nil
    readinessResume = nil
    getAllRecheckScheduled = false
    getAllRowPool = nil
    -- PARKED, and every list-update from here is routed to the download's own rules
    -- (OnAuctionListUpdate) rather than to the crawl's. `parked` additionally means
    -- nothing in the frame is the crawl's until it queries again, which is exactly
    -- true while somebody else's answer is what we are waiting for.
    crawl.parked = true
    crawl.awaitingDownload = { issuedAt = nowSeconds(), sawFrame = false }
    crawl.lastQueryAt = nowSeconds()
    releasePageRecheck(crawl)
    noteVisit("getAllOutcome", "pending")
    noteVisit("getAllIssuedAt", BBB:ServerNow())
    -- What it is about to read, not which query mechanism it will use. Said HERE
    -- rather than at the start of the sweep, which is where it used to be said and is
    -- no longer true of one: a visit opens by reading the listing page by page and
    -- asks for the whole thing only once its sprint is banked. Manual only, like every
    -- other mid-sweep line — the automatic trigger announces a stored capture and
    -- nothing else.
    if scanIsManual then
        BBB:Print(BBB.LocaleLabel("SCANMSG_START_FULL",
            "Reading the whole auction house…"))
    end
    -- The TIME bound, and the only thing that ends this wait short of the download
    -- landing or the player walking away. `page == nil` is what selects
    -- SCAN_GETALL_WAIT over the per-page timeout; see scheduleResponseTimeout.
    scheduleResponseTimeout(scanGeneration, nil)
    notifyScanState()
    return true
end

local function finishScan(work)
    if not scanInProgress or work.generation ~= scanGeneration then return end
    if work.paged then
        local crawl = pagedCrawl
        if not crawl then return end
        -- Accumulate this page's resolved rows, honouring the aggregate row cap.
        -- The unique-item count is maintained HERE, over the rows the crawl
        -- actually banks, so the cap truncates the item count exactly as it
        -- truncates the listing count and the report cannot claim items whose rows
        -- were dropped at the boundary.
        --
        -- The cap and the crawl's own row count, read ONCE for the page rather than
        -- per banked row: the same hoist processScanWork already makes for the
        -- identical pair, and for the same measured reason. A 50-row page walked the
        -- BBB table for SCAN_MAX_ROWS fifty times and took the LENGTH of an array
        -- growing toward 40,000 twice per row; across the 800-page crawl this file's
        -- own numbers describe that is 40,000 tunable reads and 80,000 length
        -- operations, for two values neither of which can move inside this function.
        local rowCap = scanMaxRows()
        local banked = #crawl.rows
        -- ── RETRACT ON REPEAT (#327a) ───────────────────────────────────────
        --
        -- The take releases a frame the correlation guard was still contradicting, and
        -- when the guard was RIGHT that frame holds the page already banked. Everything
        -- below used to run over it anyway: the rows were appended a second time, `seen`
        -- gained the whole batch, and the visit's sprint allowance was spent on them.
        --
        -- The duplicated rows go out on the WIRE, and nothing between here and the
        -- ingest service removes them: StoreExport keeps the array verbatim, the
        -- helper's parser bounds each tuple and pushes every survivor, and the service's
        -- partial-grant test reads the RAW array length. So a crawl that read 460
        -- genuine rows and repeated one 50-row frame uploads 510 and earns a tooltip
        -- window it never measured. The wire label the take already withholds reaches
        -- none of that: `complete = false` says "not one coherent snapshot", not "some
        -- of these rows were never handed to us", and no consumer could act on it if it
        -- did. An upload is a count of listings observed, and this one was not.
        --
        -- The rows are still EXTRACTED, because the readiness probe is what clears this
        -- page's budgets and because the crawl cannot know what it holds until it has
        -- read it. They are simply not KEPT: no append, no unique-item count, no sprint
        -- allowance spent on them, and no page-width measurement off a page that is not
        -- new.
        --
        -- `seen` AND `pagesSeen` STILL ADVANCE, deliberately, and this is the line the
        -- fix is drawn on. They are the crawl's walk arithmetic — how far along the
        -- advertised listing it has been carried — and the client really did hand it
        -- this batch. Retracting them too would mean a sweep of a realm carrying a
        -- mass-posted run could never reach `seen >= listingsTotal`, so it would settle
        -- as an `empty-page` fragment instead of a walk, lose `takenFrameAlone`'s
        -- shorter keep-better window, and be held behind a larger stale incumbent for
        -- SCAN_KEEP_BETTER_SECONDS on exactly the realms where the take fires every
        -- sweep. The row array is what the server counts; the counters are what this
        -- file's labels are made of, and only the first of the two is wrong here.
        --
        -- WHAT REMAINS UNFIXED, stated rather than discovered later: on a client that
        -- stops answering while list-updates keep arriving, `seen` still reaches the
        -- advertised total on repeats, so the sweep ends `listing-end` and parks no
        -- cursor. The next visit re-reads the realm from page 0 — expensive on a large
        -- one, but it does eventually read the listing, which a cursor parked PAST the
        -- repeated stretch would permanently skip. #327a's cursor half needs the
        -- checkpoint to be able to express a hole, which it cannot.
        local retract = work.retractOnRepeat
        if not retract then
            for i = 1, #work.rows do
                if banked >= rowCap then break end
                local row = work.rows[i]
                banked = banked + 1
                crawl.rows[banked] = row
                noteUniqueItem(crawl, row[1])
                -- Beside the unique-item count and inside the same bounded loop:
                -- these are the rows that reach the export, so this is where the
                -- scan-fresh price source is built. Under the row cap and under
                -- the retract guard both, so a page banked twice is priced once
                -- and a page not banked at all is not priced.
                noteScanPrice(crawl, row[1], row[3])
            end
        end
        crawl.seen = crawl.seen + (work.pageRowCount or 0)
        crawl.pagesSeen = (crawl.pagesSeen or 0) + 1
        if not retract then
            -- Raw listings THIS VISIT has read, which is the quantity the sprint is
            -- measured in and the one `seen` cannot answer: `seen` is cumulative across
            -- a resume, so a crawl hydrated from a checkpoint would arrive with its
            -- sprint already spent and crawl the whole of its second visit at the polite
            -- floor — which is the failure the sprint exists to fix, reintroduced on
            -- exactly the realms too large to read in one sitting.
            --
            -- NOT reset by a restart-from-page-0, unlike `seen` and the counters beside
            -- it. Those describe the ARTIFACT and a restart genuinely discards it; this
            -- one describes how much fast querying the player has already been charged
            -- for, and a listing that will not hold still must not buy a second sprint
            -- by shedding the first one's rows. SCAN_MAX_RESTARTS bounds the restarts
            -- either way; this makes the courtesy bound hold across them too.
            visitRowsRead = visitRowsRead + (work.pageRowCount or 0)
            -- The widest page this client has actually handed us, which is what
            -- OnPagedListUpdate's oversized-frame refusal measures against. The FIRST
            -- banked page is the meaningful one — page 0 is a full page unless the whole
            -- listing is shorter than one — and a later, shorter page (the tail of the
            -- listing) must never lower a bound that has already been measured.
            if (work.pageRowCount or 0) > (crawl.pageBatchSeen or 0) then
                crawl.pageBatchSeen = work.pageRowCount
            end
            -- The module-local twin, moved in the same statement so the two cannot
            -- drift. It is what keeps the download lane's page-size invariant armed
            -- after the retirement has destroyed the crawl holding the measurement —
            -- see lastPageBatchSeen. A crawl RESTORED from a checkpoint arrives carrying
            -- its predecessor's `pageBatchSeen`, so this is `max` of the two rather than
            -- of the page alone: the bound must not be lowered by a visit that has read
            -- one short tail page of a client whose pages are wider.
            if (crawl.pageBatchSeen or 0) > (lastPageBatchSeen or 0) then
                lastPageBatchSeen = crawl.pageBatchSeen
            end
            -- Which page the crawl now HOLDS, for the next take's compare
            -- (frameIsBanked). Only a page that was really banked sets it, so a
            -- retracted repeat leaves it naming the last page the crawl can actually
            -- account for — which is what makes a CASCADE of repeats recognisable
            -- rather than only the first of them.
            crawl.bankedPage = crawl.page
        end
        -- The paged twin of the getAll lane's `not work.force`, recorded HERE because
        -- this is the line that makes it matter: `seen` gains the WHOLE batch while the
        -- extract pass above may have skipped rows the client had not resolved. Carried
        -- on the crawl rather than read off `work`, because the label is asked at the end
        -- of a sweep and the per-page work table is gone by then. sweptWholeListing owns
        -- what it means.
        if work.force then crawl.forced = true end
        scanWork = nil
        local reachedCap = banked >= rowCap
        -- Read numTotal FRESH here (the browse frame still holds the page we just
        -- processed, so the count is valid): a listing that GREW mid-crawl must keep
        -- advancing instead of finishing early and TRUNCATING the export, while one
        -- that shrank to or below `seen` still finishes. Mirrors the fresh read the
        -- sibling empty-batch checks use (OnPagedListUpdate + pagedPageRecheck, commit
        -- 129ae4a). A prior per-crawl frozen total was read here and truncated on
        -- growth; that field is now removed, so every termination check reads fresh.
        local _, freshTotal = auctionItemCounts("list")
        recordListingTotal(crawl, freshTotal)
        -- Read the total BACK off the crawl rather than defaulting the raw return to
        -- 0. recordListingTotal has just applied this file's rule for it — a nil is
        -- UNREADABLE, not zero, so the last value that could actually be read stands
        -- — and reading it back is the whole of that fallback. `> 0` is the guard both
        -- sibling termination tests carry (OnPagedListUpdate and pagedPageRecheck),
        -- and this is the one of the three that reads the total fresh: "seen >= total"
        -- is vacuously true for 0, so an unreadable or emptied frame would otherwise
        -- settle the crawl on whatever page it happened to be holding, as a fragment
        -- with no cursor parked. walkedWholeListing states the same hazard for the
        -- retention question and special-cases it there.
        local listingTotal = crawl.listingsTotal or 0
        local reachedTotal = listingTotal > 0 and crawl.seen >= listingTotal
        -- TWO ways this site ends a sweep, and no third. An empty page used to be
        -- listed beside them, and neither caller of beginPageWork can hand this
        -- function one: both sit behind a non-empty batch, so `pageRowCount` is never
        -- 0 here. The empty page is settled at the two doors that can see it
        -- (OnPagedListUpdate and pagedPageRecheck).
        if reachedCap or reachedTotal then
            -- COMPLETE when the crawl walked the whole advertised listing — it holds
            -- every row the client offered. The row cap is the exception: it stops the
            -- sweep with listing left, so that export is a slice. It disqualifies BOTH
            -- signals: `seen` counts raw rows across pages, so it can reach the
            -- advertised total on a sweep whose extraction was stopped with listing
            -- left over — a slice, not a market.
            --
            -- "seen >= total" is vacuously true when the total reads 0 or was never
            -- readable, which is why `reachedTotal` carries the `> 0` guard: without
            -- it a two-row fragment could certify itself and evict a fresh full scan
            -- through StoreExport's keep-better guard.
            local reachedEnd = not reachedCap and reachedTotal
            finishPagedSweep(reachedEnd and sweptWholeListing(crawl),
                reachedEnd and walkedWholeListing(crawl),
                -- NOT resumable, either way: the end of the listing has nothing to
                -- come back for, and a resumed crawl re-hits the row cap on its first
                -- banked page.
                false,
                reachedEnd and takenFrameAlone(crawl),
                reachedCap and "row-cap" or "listing-end")
        else
            -- Advance to the next page after the polite interval; pagedTick also
            -- re-checks CanSendAuctionQuery and the user-yield window.
            crawl.page = crawl.page + 1
            crawl.pageEvents = 0
            crawl.emptyChecks = 0
            crawl.frameWaitChecks = 0
            crawl.resolutionChecks = 0
            crawl.refusedQueries = 0
            -- The interruption budget is per PAGE, like the ones above it. A crawl
            -- that keeps advancing is a crawl the interruptions are not stopping, so
            -- a page read start to finish hands the next one a full budget; without
            -- this the counter would be a whole-sweep total and would settle a
            -- perfectly healthy crawl the third time any page was interrupted once,
            -- which on a busy auction house is ordinary.
            crawl.midPageChecks = 0
            -- Nothing is ours again until pagedTick issues the NEXT page's query.
            -- AUCTION_ITEM_LIST_UPDATE is global and uncorrelated, and for the whole
            -- inter-page interval GetNumAuctionItems("list") still holds the page we
            -- just read — so a status-change or late-resolve update landing in that
            -- window was consumed as page N+1's response: page N was appended twice
            -- and page N+1 was skipped unqueried, both stamped as an ordinary sweep.
            -- pagedTick clears this again immediately before it queries.
            crawl.parked = true
            -- THE BID, and this is the one moment in a visit it can be made: a page
            -- has just been extracted, the cursor has advanced past it, and no answer
            -- of ours is outstanding — which is what the download's correlation
            -- snapshot needs (see bidWholeMarketDownload). It answers false on every
            -- visit that has already asked, on every listing still inside its sprint,
            -- and on every client that will not sanction one, and then the page tick
            -- below runs exactly as it always did.
            if not bidWholeMarketDownload(crawl) then
                -- One of the two places a page follows another, so this is the crawl's
                -- own interval: none at all while the visit is still sprinting, the
                -- PACED interval after it (see crawlPageInterval and
                -- pageIntervalSeconds).
                schedulePagedTick(scanGeneration, crawlPageInterval(crawl))
            end
        end
        return
    end
    finishGetAllScan(work)
end

-- `complete` says the sweep walked ONE whole listing rather than being cut short by a
-- give-up (yield budget, empty-page budget, restart bound, response timeout, row cap)
-- or stitched across a listing that moved. `walked` asks the weaker question the
-- RETENTION rule needs — did the sweep reach the end of the listing at all — and is the
-- one signal DRIFT (a total that moved, a resume gap) may not veto. A PROVEN HOLE — a
-- taken frame, a forced page — vetoes both, because a sweep that read less of the listing
-- than it counted has not reached the end of it however the arithmetic reads; see
-- walkedWholeListing. Only the caller knows which of the seven finish paths it is, so both
-- are passed in rather than guessed here; a caller that declares neither is treated as
-- cut short.
--
-- `resumable` is the third question, and it is DECLARED for the same reason the
-- first two are: only the caller knows whether there is anything left to come back
-- for. Six paths answer yes — the auction house closing, the per-visit yield budget
-- being spent, the automatic crawl being switched off, the mid-extraction interruption
-- budget running out, the per-page empty/readiness budget, and a page the frame never
-- stopped withholding — because each of them stops a sweep that the LISTING has not
-- finished, on a condition that has no reason to be waiting on the way back in. The
-- first three are the player: they walked away, they searched, they turned the crawl
-- off. The last three are the auction house being busy or slow over ONE page, which is
-- uncorrelated client noise rather than a property of the page.
--
-- The last two joined that list on 2026-08-18, on the argument the fourth already
-- carried. `empty-page` and `page-unanswered` are both the client failing to answer a
-- single page — the same class the contract cites as the reason `frame-taken` IS
-- resumable — and dropping the cursor for them sends the next visit back to page 0 of a
-- realm that needs 800+ pages and 13-20 minutes to walk. The rows already read are
-- stored either way, so what the old reading cost was progress rather than data, on
-- exactly the realms the checkpoint exists for.
--
-- Every other finish either read the listing to its end (nothing to resume) or gave
-- up on a condition that WOULD recur immediately on the way back in: the restart
-- bound (a listing that will not hold still is still moving in five minutes), the
-- response timeout and the client-refused-query budget (a client that would not
-- answer AT ALL, or would not be asked, is a property of the client rather than of one
-- page), and the row cap, which a resumed crawl re-hits on its first banked page. That
-- distinction — not "was this a give-up" — is the whole test. An omitted `resumable`
-- means "not resumable", the same conservative reading an omitted `walked` gets.
--
-- `takenFrameOnly` is the fourth, and it is declared on the same rule as the first two:
-- it says the walk was withheld by a TAKEN FRAME and by nothing else, which is the one
-- hole whose evidence is ambiguous rather than counted. It changes no label — a refused
-- sweep is refused either way — only how long StoreExport protects the incumbent export
-- from it (SCAN_TAKEN_FRAME_KEEP_BETTER_SECONDS instead of the full
-- SCAN_KEEP_BETTER_SECONDS). Omitted everywhere else, which reads as "the full window",
-- i.e. what every finish got before the signal existed.
-- `stopReason` is the fifth, and it is a different KIND of argument from the four
-- above: they are labels the export's retention rule branches on, this one is a
-- label nothing branches on at all. It names the SITE that settled the sweep, for a
-- reader of the SavedVariables file and for nobody else. The four booleans above
-- are a classification — whole listing swept, cut short, resumable, taken frame —
-- and every give-up shares one of them, so on disk thirteen different endings were
-- one ending. The vocabulary, one label per site, is closed and lives here:
--
--   "listing-end"       walked to the end of the advertised listing (the successes)
--   "row-cap"           SCAN_MAX_ROWS reached with listing left over
--   "empty-page"        the per-page empty/readiness budget ran out
--   "page-unanswered"   the frame never stopped holding the previous page
--   "response-timeout"  a query went SCAN_RESPONSE_TIMEOUT with no answer at all
--   "listing-contended" the same silence, with the cause established rather than
--                       inferred: our queries were ACCEPTED, not one
--                       AUCTION_ITEM_LIST_UPDATE reached our own frame across a whole
--                       page cycle, AND that frame is no longer registered for the
--                       event — somebody unregistered it. RESUMABLE for the reason
--                       "gate-refused" is: contention for a shared resource rather than
--                       a property of the page
--   "ah-closed"         the player walked away from the auctioneer
--   "logout"            the client tore down with a sweep still holding rows
--   "yield-budget"      the visit's interruption budget was spent
--   "frame-taken"       the correlation guard could not clear a mid-page interruption
--   "query-refused"     the client RAISED from the query we sent it
--   "gate-refused"      the client's own throttle would not GRANT us a slot, for a run
--                       of SCAN_GATE_PATIENCE_SECONDS. Split from the label above
--                       on 2026-08-19 because the two are different facts about the
--                       client and the contract answers them differently: a raise is a
--                       property of the client, while a shut CanSendAuctionQuery is the
--                       shared legacy throttle — contention with a second auction-house
--                       consumer, which this file models at length under
--                       SCAN_MAX_YIELD_DEFERRAL and SCAN_SPRINT_MAX_SECONDS. Contention
--                       does not recur on the way back in, so this one is RESUMABLE
--                       where its neighbour is not
--   "restart-budget"    a listing that would not hold still, past SCAN_MAX_RESTARTS
--   "resume-span"       the stitched capture window (SCAN_RESUME_MAX_SPAN) is spent
--   "autoscan-off"      /bbb autoscan off mid-visit
--   "script-deprecated" the client answered a legacy auction call by telling us the
--                       script is deprecated on this realm. The kill switch is
--                       permanent for the session, so this ending is the one give-up
--                       that is deliberately NOT resumable while still banking its rows
--   "sweep-failed"      a scheduled turn raised inside scheduleGuarded's pcall. On
--                       the VISIT-RECORD-ONLY list below until 2026-08-19, when the
--                       guard stopped discarding the rows and started settling them
--                       (salvageFailedSweep, #291) — so this ending now reaches an
--                       envelope like any other give-up
--
-- THE DOWNLOAD LANE writes the same field out of the same closed vocabulary, so a
-- reader never has to know which lane wrote a file to know how it ended
-- (downloadStopReason). Its own four, plus "row-cap", "ah-closed" and "logout" above:
--
--   "download-complete" the frame held the whole advertised set and every row resolved
--   "download-partial"  it did not, and the traversal took what was there
--   "download-forced"   the readiness budget ran out and unresolved rows were skipped
--   "superseded-by-download"
--                       the crawl's fragment, committed at the retirement so a
--                       traversal that dies cannot take the sprint with it. The one
--                       label that is not an ENDING: the sweep carries on as the
--                       download, whose own write supersedes this envelope
--
-- AND THREE THE VISIT RECORD ALONE CARRIES, for the settles that hold no rows and so
-- reach no StoreExport. They are here rather than beside their sites because a reader
-- of the SavedVariables file meets them in the same field as the shared ones above,
-- and a vocabulary split across two lists is one nobody can check:
--
--   "list-changed"      a foreign browse invalidated a manual download
--   "list-changed-late" another list-update arrived after the readiness budget forced
--                       the traversal, so no stable list generation exists
--   "page-wide-frame"   the refusal budget was spent against frames no wider than one
--                       page after the crawl that measured that width was retired
--
-- (A fourth, "frame-never-moved", named a settle for a download with no crawl behind
-- it. Every download is bid for from inside a crawl, so no site could reach it and it
-- is no longer written.)
--
-- Passed rather than derived, on the rule the `walked` argument already states: the
-- call site is the only thing that knows which of these it is, and re-deriving a
-- cause from the booleans is exactly the collapse this argument exists to undo. An
-- omitted one reads as "an addon that predates the field", so the successes carry
-- a label too — silence must never be readable as "it finished".
finishPagedSweep = function(complete, walked, resumable, takenFrameOnly, stopReason)
    local crawl = pagedCrawl
    scanInProgress = false
    currentScanRegion = nil
    scanWork = nil
    pagedCrawl = nil
    -- On abandonScan's argument, which applies verbatim here and was simply missed:
    -- "a park belongs to a crawl, and there is no longer one to hand the turn back
    -- to." A sweep that gives up mid-park (autoscan-off, or the yield budget) leaves
    -- the AH OPEN, so neither of the visit-scoped resets runs, and the next crawl's
    -- resumeSprintAfterPark measures a park that spans the whole gap and pushes
    -- visitSprintStartedAt forward by it — reviving a spent 20 s sprint and breaking
    -- the invariant StartScan states, one opening burst per VISIT. Cleared rather
    -- than credited, exactly as abandonScan does: an unmeasurable park counts against
    -- the window, never for it.
    sprintParkedAt = nil
    -- And the sprint's frame watcher, on abandonScan's argument for the same field.
    disarmSprintReadyEdge()
    if not crawl then
        -- Nothing to settle, but scanInProgress moved above: every path out of this
        -- function has to say so, or the invariant "the surfaces hear about every
        -- transition" holds only on the paths somebody remembered.
        notifyScanState()
        return
    end
    -- Did THIS visit read a page, or is the crawl only holding what earlier visits
    -- already banked? `#rows > 0` answered the first question correctly only while
    -- the array started empty. A resumed crawl begins holding its predecessors'
    -- rows, so the test is permanently true and every resumable finish re-stored the
    -- SAME rows under a fresh scannedAt: measured at +4400 s of drift across five
    -- visits that read nothing, handing the ingest service observations up to 73
    -- minutes old stamped as made now, and re-arming StoreExport's keep-better window
    -- from each re-publication rather than from the last actual reading.
    --
    -- pagesSeen against the restored baseline is the delta that answers it. For a
    -- crawl that was never resumed the baseline is 0 and finishScan moves rows and
    -- pagesSeen in the same block, so `rows > 0` already implied `pagesSeen > 0`: this
    -- changes nothing there. The checkpoint save at the bottom runs either way —
    -- refusing the empty rewrite must not also cost the cursor.
    local bankedThisVisit = (crawl.pagesSeen or 0) > (crawl.resumedPagesSeen or 0)
    -- Declared out here for the outcome record at the bottom, which is written on
    -- every path through this function — including the two that store nothing.
    local stored, reason = false, nil
    if #crawl.rows > 0 and bankedThisVisit then
        -- A STORED capture is announced on both triggers; a refusal here stays
        -- manual-only. reportStoreOutcome owns that split — see its comment.
        stored, reason = BBB:StoreExport(crawl.rows, crawl.region, {
            pagesSeen = crawl.pagesSeen,
            listingsTotal = crawl.listingsTotal,
            complete = complete and true or false,
            walked = walked and true or false,
            takenFrameOnly = takenFrameOnly and true or false,
            -- The three diagnostic scalars — see StoreExport for what each is for
            -- and why they are worth an envelope slot. `seen` is the crawl's
            -- CUMULATIVE counter, matching `pagesSeen` and the row array beside it;
            -- the visit-local reading belongs to `lastOutcome`, which is a statement
            -- about the last few seconds rather than about the export.
            stopReason = stopReason,
            resumable = resumable and true or false,
            seen = crawl.seen or 0,
            priceSummary = crawl.priceMap,
        })
        adoptScanPrices(crawl, stored)
        reportStoreOutcome(complete, stored, reason, #crawl.rows, crawl.uniqueCount)
        -- No twin of finishGetAllScan's checkpoint drop here, because there is never a
        -- checkpoint to drop: StartScan's restoreResumePoint takes it off the module
        -- local at the crawl's entry, and saveResumePoint runs only once a crawl has
        -- ended (the bottom of this function, and the retirement that destroys the
        -- crawl). The download lane's drop is the live one.
    elseif #crawl.rows == 0 and scanIsManual then
        -- WHICH sentence, and the distinction is the one the download lane already
        -- drew: a house with nothing in it and a query nobody answered are different
        -- facts with different remedies, and a player standing at a busy auction house
        -- being told it is empty reasonably concludes the addon is broken. The
        -- distinction used to live on the download lane alone because the download was
        -- the first thing a visit did; since 2026-08-18 the first query of every visit
        -- is a PAGE query, so the crawl is where an unanswered one now shows up. The
        -- client-contention endings join the unanswered side for the same reason:
        -- zero rows under gate-refused/listing-contended/query-refused means nobody
        -- ever handed us a page — an answer fact, not an emptiness fact.
        if stopReason == "response-timeout" or stopReason == "page-unanswered"
                or stopReason == "gate-refused" or stopReason == "listing-contended"
                or stopReason == "query-refused" then
            BBB:Print(BBB.LocaleLabel("SCANMSG_NO_ANSWER",
                "Scan finished: the auction house never answered; /bbb scan to retry."))
        else
            BBB:Print(BBB.LocaleLabel("SCANMSG_EMPTY",
                "Scan finished: no listings captured (auction house empty or not ready)."))
        end
    end
    -- The third case the two arms above deliberately leave silent: a resumed crawl
    -- that banked no page of its own. It captured nothing, so it has nothing to
    -- announce, and the rows it holds were already reported when the visit that read
    -- them stored them. Saying "no listings captured" over a crawl that is carrying
    -- several hundred would be the same lie in the other direction.
    --
    -- AFTER the export, never instead of it. The two are complementary: StoreExport
    -- banks the rows this crawl actually read, and the checkpoint is only the place
    -- to carry on from. The ordering is what makes a refused export harmless rather
    -- than what makes it safe: a kept-better refusal still parks a checkpoint, and
    -- that is correct, because the checkpoint carries the rows itself and the cursor
    -- is worth as much whether or not the envelope took this fragment.
    --
    -- The RETURN is what a surface may speak from. `resumable` says the caller sees
    -- something left to come back for; this says a way back was actually written.
    -- The two differ on every client saveResumePoint fails closed on, and that is
    -- exactly where "it carries on next visit" would be a promise the addon cannot
    -- keep.
    -- The visit's durable account of itself, written beside the in-memory verdict
    -- below and for the question that one cannot answer: what happened at this
    -- auctioneer, read off the SavedVariables file hours later by somebody who was
    -- not there. Cumulative counters, matching the export beside them.
    noteVisit("pagesSeen", crawl.pagesSeen or 0)
    noteVisit("rowsBanked", #crawl.rows)
    noteVisit("resumedPagesSeen", crawl.resumedPagesSeen or 0)
    noteVisit("resumedRows", crawl.resumedRows or 0)
    noteVisit("stopReason", stopReason)
    local parked = resumable and saveResumePoint(crawl) or false
    -- One record for all thirteen call sites, built from what this function was
    -- already handed. The three player-facing buckets — whole listing swept, cut
    -- short but continuing, stopped — fall out of `complete`, `resumable` and
    -- `parked`, so no cause enum has to be threaded through the callers, and the
    -- refusals a player needs naming come from StoreExport's own `reason` verbatim.
    lastOutcome = {
        complete = complete and true or false,
        resumable = resumable and true or false,
        parked = parked,
        stored = stored and true or false,
        reason = reason,
        rows = #crawl.rows,
        -- Rows read in THIS visit, against the size of the export the crawl carries.
        -- The two differ on every resumed sweep, and a surface with only `rows` said
        -- "2 listings captured" about a visit that read nothing — the same lie chat
        -- avoids by staying silent on that path (the third case above).
        banked = math.max(0, #crawl.rows - (crawl.resumedRows or 0)),
        -- RAW listings walked across every page, against `rows` — the ones the export
        -- kept. The crawl's own counter, which is the quantity every termination check
        -- already compares against the advertised total.
        --
        -- VISIT-LOCAL, against the same restored baseline `banked` carries: a resumed
        -- crawl begins holding its predecessor's count, and the sentence this feeds
        -- ("N read, none usable") is a claim about what THIS visit read. The cumulative
        -- reading stays where the progress bar wants it, on GetScanProgress.
        seen = math.max(0, (crawl.seen or 0) - (crawl.resumedSeen or 0)),
        pages = crawl.pagesSeen or 0,
        manual = scanIsManual and true or false,
    }
    notifyScanState()
end

-- Bounded response watchdog, armed at QUERY time — the one recovery this file did
-- not own, because every other chain is armed from INSIDE a list-update handler and
-- a query that is never answered produces no handler call at all.
--
-- Gated on the CLOCK rather than on a turn count: it must act only once
-- SCAN_RESPONSE_TIMEOUT of real time has passed since the query, so a client that
-- answers slowly is never cut off. It therefore re-arms with the time still to run
-- when it is woken early, bounded by EARLY_WAKE_RETRIES so a timer that ignores its
-- delay cannot spin. `page` is the paged crawl's page number, or nil for a getAll.
local EARLY_WAKE_RETRIES = 8

-- `since` is the instant the QUERY went out, carried across every early-wake re-arm
-- so the deadline stays ABSOLUTE. Without it each hop re-sampled the clock and
-- scheduled another whole budget, so the sentence above was false in the one case it
-- describes: a watchdog woken early held the sweep for up to (EARLY_WAKE_RETRIES + 1)
-- x SCAN_RESPONSE_TIMEOUT rather than for the one budget the tunable names. Omitted
-- at the two query sites, where "now" IS the arming instant and the delay below is
-- the full budget exactly as before.
scheduleResponseTimeout = function(generation, page, attempt, since)
    local armedAt = since or nowSeconds()
    -- WHICH budget, decided by what was asked for. `page == nil` is the whole-market
    -- download and nothing else — since 2026-08-18 every sweep opens as a crawl, so
    -- the only site that arms a page-less watchdog is the bid in finishScan — and a
    -- download is owed SCAN_GETALL_WAIT rather than the per-page SCAN_RESPONSE_TIMEOUT
    -- it used to share. The two measure different things: a page the server has not
    -- answered in thirty seconds is a page it is not going to answer, while a
    -- whole-market download on a six-figure realm is expected to take minutes.
    -- Carried through the early-wake re-arm below by `page`, so a woken watchdog
    -- cannot change budgets mid-wait.
    local budget = (page == nil) and getAllWaitSeconds() or responseTimeoutSeconds()
    scheduleGuarded(math.max(0, budget - (nowSeconds() - armedAt)), function()
        if not scanInProgress or generation ~= scanGeneration then return end
        local crawl = pagedCrawl
        -- The crawl parked on a download is BOTH — a crawl, and the only thing waiting
        -- on a page-less query — so it is asked first and asked differently. Its
        -- recovery chain (the readiness recheck that polls for the frame) is armed for
        -- the whole wait by design, so unlike the classic getAll arm below this one may
        -- NOT stand down on it: doing so would disarm the only bound the wait has and
        -- park the visit for as long as the auction house stayed open.
        local awaiting = crawl and crawl.awaitingDownload
        if awaiting then
            if page ~= nil or scanWork then return end
        elseif crawl then
            -- Still waiting on the very query this watchdog was armed for?
            if page == nil or crawl.page ~= page or not crawl.responsePending then return end
        elseif page ~= nil or scanWork or getAllRecheckScheduled then
            -- The getAll watchdog stands down only when the sweep has WORK IN HAND
            -- or a BOUNDED recovery chain of its own. "an event arrived"
            -- (scanEventCount > 0) was not that: OnAuctionListUpdate's not-ready
            -- returns increment the counter before they arm anything, so an empty
            -- or incomplete first frame disarmed the one recovery the sweep had and
            -- wedged the visit — scanInProgress true, an empty timer queue, and
            -- /bbb scan answering "a scan is already running" until the auction
            -- house closed. Gating on the chain instead is fail-safe in the right
            -- direction: any future early return that arms nothing leaves the
            -- watchdog live.
            return
        end
        local waited = nowSeconds() - armedAt
        if waited < budget then
            local next_ = (attempt or 0) + 1
            if next_ <= EARLY_WAKE_RETRIES then
                -- The ORIGINAL arming instant, not this one: the sweep is owed the
                -- remainder of one budget, not a fresh one per early wake.
                scheduleResponseTimeout(generation, page, next_, armedAt)
            end
            return
        end
        -- The query was never answered. Settle rather than hold scanInProgress for
        -- the rest of the visit: a crawl exports whatever earlier pages captured, a
        -- getAll that never heard back exports nothing.
        if crawl and not awaiting then
            -- TWO SHAPES OF SILENCE, and they are not the same failure.
            --
            -- The ordinary one is a page the SERVER did not answer: list-updates keep
            -- arriving (a status change, another consumer's own query), our frame just
            -- never comes to hold the page we asked for. That is "response-timeout",
            -- and it is a fact about this query.
            --
            -- The other is that NOT ONE list-update reached us between the query going
            -- out and this watchdog firing. The client fires that event globally and
            -- often — it is uncorrelated by design, which is the whole reason this file
            -- carries a fingerprint apparatus — so total silence across a page cycle
            -- while our queries are being ACCEPTED does not describe a slow server. It
            -- describes the event not being delivered to us: another consumer holding
            -- the auction house's own frames, or an addon that unregisters the event on
            -- every frame in the UI for the duration of its own scan (a real, shipped
            -- pattern; cited in docs/addon-design.md, never named here).
            --
            -- TWO CONDITIONS, CONJOINED, and the second is what makes this a fact
            -- rather than a guess. Silence alone is ambiguous: a quiet auction house
            -- whose server simply never answered our page produces exactly the same
            -- zero, and calling that contention would relabel the ordinary timeout. The
            -- unambiguous half is that OUR OWN FRAME is no longer registered for the
            -- event — which is the shipped mechanism, `GetFramesRegisteredForEvent`
            -- followed by `UnregisterEvent` on frames the caller does not own, and it
            -- is directly observable rather than inferred. A theft that has already
            -- been restored by the time the watchdog fires simply falls through to
            -- "response-timeout", which is today's behaviour: the safe direction.
            --
            -- Answered by PARKING with a checkpoint under its own label rather than by
            -- burning SCAN_MAX_RESTARTS re-walking a listing we cannot hear about, and
            -- emphatically NOT by re-registering defensively on a timer: that is an
            -- arms race over a shared resource, and every politeness rule in this file
            -- exists to refuse those. The next visit resumes from the cursor.
            local silent = crawl.queryListUpdates ~= nil
                and listUpdatesSeen == crawl.queryListUpdates
            local deafened = false
            if silent and listUpdateFrame
                and type(listUpdateFrame.IsEventRegistered) == "function"
            then
                local ok, registered = pcall(listUpdateFrame.IsEventRegistered,
                    listUpdateFrame, "AUCTION_ITEM_LIST_UPDATE")
                deafened = ok and not registered
            end
            if deafened then
                -- nothing at all was delivered to our own frame this page cycle
                finishPagedSweep(false, false, true, nil, "listing-contended")
                return
            end
            -- a page we asked for never arrived
            finishPagedSweep(false, nil, nil, nil, "response-timeout")
            return
        end
        -- A download the client never answered inside its whole wait. The crawl that
        -- bid for it is still parked at its cursor with its sprint banked, so the
        -- listing goes back to it at the polite pace rather than the visit ending: only
        -- the download failed, and the query slot and listing frame are both still
        -- there. "unchanged-frame" is the honest label where the frame we were shown
        -- never stopped being the page we already had; "no-answer" where nothing
        -- arrived at all.
        if unparkCrawlAfterDownload(
            (awaiting and awaiting.sawFrame) and "unchanged-frame" or "no-answer")
        then
            return
        end
        scanInProgress = false
        currentScanRegion = nil
        scanWork = nil
        getAllPreBatch, getAllPreTotal = nil, nil
        -- A download the client never answered. The paged twin of this branch goes
        -- through finishPagedSweep and records itself there; this arm is one of the
        -- getAll finishes that never reach finishGetAllScan, so it records its own.
        recordEmptyOutcome("response-timeout")
        -- NOT the empty-house sentence, which is what this said until the split. The
        -- comment three lines above is the reason: the query was never answered, and
        -- a player standing at a busy auction house being told it is empty
        -- reasonably concludes the addon is broken. The two states also have
        -- different remedies — an empty house is nothing to act on, an unanswered
        -- query is worth asking again.
        if scanIsManual then
            BBB:Print(BBB.LocaleLabel("SCANMSG_NO_ANSWER",
                "Scan finished: the auction house never answered; /bbb scan to retry."))
        end
        notifyScanState()
    end)
end

-- getAll twin of schedulePagedPageRecheck. Re-enters the SAME handler a real
-- list-update would, so the recovery spends the existing SCAN_MAX_EVENTS readiness
-- budget and, once that budget is gone, forces the traversal through with whatever
-- resolved — rather than inventing a second termination rule. Re-arms itself while
-- the sweep is still waiting; that is bounded because every re-entry spends one
-- event, and at the budget the handler always produces work.
local function scheduleGetAllReadinessRecheck(generation)
    if getAllRecheckScheduled then return end
    getAllRecheckScheduled = true
    scheduleGuarded(intervalSeconds(), function()
        -- Only THIS chain's owner may free the guard. A chain armed under a
        -- superseded generation is dead, and freeing the flag on its way out would
        -- release a guard the LIVE chain armed — letting N chains run concurrently,
        -- each spending the shared scanEventCount budget, which is the premature-
        -- force/truncated-export hazard the paged recheckSeq discipline documents.
        -- The mirror hazard is why the retirements at the generation bumps exist:
        -- without them a dead chain's guard is never freed at all and every re-arm
        -- site is refused for the rest of the sweep.
        if generation == scanGeneration then getAllRecheckScheduled = false end
        if not scanInProgress or generation ~= scanGeneration then return end
        -- A crawl means the download lane is not the sweep — UNLESS that crawl is the
        -- one parked on a download, where this chain is the only thing polling for a
        -- frame the client may fill without firing another event. The guard used to be
        -- a bare `or pagedCrawl`, which was right while the two lanes were exclusive
        -- and would now retire the poll the instant the wait began.
        if pagedCrawl and not pagedCrawl.awaitingDownload then return end
        if scanWork then return end -- a real list-update already rebuilt the work
        -- Marked so OnAuctionListUpdate can tell OUR bounded re-read of an unchanged
        -- frame from the client's own event, which the readiness cursor must not
        -- trust the same way (see readinessResume).
        inReadinessRecheck = true
        local ok, err = pcall(BBB.OnAuctionListUpdate, BBB)
        inReadinessRecheck = false
        if not ok then error(err, 0) end -- scheduleGuarded owns the recovery
        if scanInProgress and not scanWork
            and (not pagedCrawl or pagedCrawl.awaitingDownload)
        then
            scheduleGetAllReadinessRecheck(generation)
        end
    end)
end

-- A row reported hasAllInfo == false: the client has not resolved it yet, so this
-- turn is abandoned and the traversal restarts when the data lands.
--
-- Clearing scanWork alone left NOTHING pending while scanInProgress stayed true, so
-- recovery depended entirely on the client emitting another AUCTION_ITEM_LIST_UPDATE
-- — an event it does not owe us, since the page was already delivered. A client that
-- stops emitting wedged the sweep for the rest of the auction-house visit: no export
-- was ever written, and StartScan answered every /bbb scan with "a scan is already
-- running". Only OnAuctionHouseClosed could reset it. Arm the bounded recovery each
-- path already owns instead of waiting on an event that may never come.
local function waitForAnotherListUpdate()
    local work = scanWork
    scanWork = nil
    if pagedCrawl then
        -- Single-chain, as OnPagedListUpdate's empty-batch branch is: a second chain
        -- would double-spend the page's resolution budget and force the page early.
        if not pagedCrawl.recheckScheduled then
            schedulePagedPageRecheck(scanGeneration)
        end
        return
    end
    -- Remember how far the probe got. Item info resolves monotonically WITHIN one
    -- list generation (warcraft.wiki.gg: uncached items land at ~30 unique ids per
    -- 30 s), so the rows already past the readiness test cannot regress while the
    -- listing holds still — and re-walking them cost the measured 20.5x: 819,961
    -- GetAuctionItemInfo calls to export a 20,000-row download with one permanently
    -- unresolved row. Only the bounded recheck chain may spend this, and only
    -- against a frame whose shape is unchanged; a real list-update means the client
    -- rebuilt the listing, and a row that answered under the old one proves nothing
    -- about the new one.
    if work and work.phase == "probe" then
        readinessResume = {
            generation = scanGeneration,
            numBatch = work.numBatch,
            numTotal = work.numTotal,
            -- The row that just reported unresolved, NOT the one after it: the probe
            -- increments its cursor before testing, and resuming past the failed row
            -- would skip the very readiness check the stall exists to repeat.
            resumeAt = work.index - 1,
        }
    else
        readinessResume = nil
    end
    scheduleGetAllReadinessRecheck(scanGeneration)
end

-- Slot k's row table from the traversal a mid-traversal list-update threw away, or
-- nil when there is nothing to reuse. A restart re-reads the SAME frame from row 1,
-- so slot k is about to be filled with slot k's values again and only the container
-- is recycled. Paged work is excluded because finishScan banks its row tables into
-- crawl.rows BY REFERENCE — reusing one would rewrite a row already accumulated
-- into an earlier page.
local function pooledRow(work, k)
    if work.paged or not getAllRowPool then return nil end
    local row = getAllRowPool[k]
    return type(row) == "table" and row or nil
end

-- ── Cold rows: one bounded retry rather than a silent drop ──────────────────────
--
-- A row whose `hasAllInfo` is false on an otherwise-ready page is one listing the
-- client has not cached — not a page that has not arrived, which is what the readiness
-- probe and its recheck chain already handle. Today such a row is skipped and its
-- listing never reaches the export. On a busy realm that is a steady per-page trickle,
-- and the rows it costs push a visit TOWARD the ingest service's 500-row partial-grant
-- floor rather than away from it.
--
-- So: ask the client to load the item (its id is already in the browse tuple), and
-- re-read THE SAME INDEX when it answers. Strictly additive — a row that resolves is
-- banked, a row that does not is the drop it always was — and it introduces no new
-- stall mode, because the wait is bounded twice: by the count of outstanding loads
-- reaching zero, and by a timer no longer than the page's own recheck cadence.
--
-- WHICH PAGES REACH HERE AT ALL. The readiness probe refuses a page outright while any
-- row reports unresolved, so the extract pass only ever meets a cold row on a page
-- whose per-page budget has been FORCED through (SCAN_MAX_EVENTS list-updates, or
-- SCAN_MAX_RESOLUTION_RECHECKS re-reads, without the client resolving it). That is
-- precisely the page this helps: it has already waited for the client and is about to
-- drop those rows for good. Everything else about the
-- bound stays — one retry per page, and a timer no longer than the page's own recheck
-- cadence — so the trade is "one more inter-page interval, at most, for rows that were
-- otherwise lost", never an unbounded hold.
--
-- NOT ARMED TWICE per page, so the retry cannot chain.
local function noteColdRow(work, index, infoItemId)
    -- THE PAGED LANE'S, and only its. A whole-market download's work table holds the
    -- entire market — up to SCAN_MAX_ROWS — and that lane already has an apparatus for
    -- waiting on a client that has not resolved its rows: the getAll readiness recheck
    -- chain and `readinessResume`, both built for a listing that size and both bounded.
    -- A second, per-row mechanism waiting on the same thing is how a frame budget goes.
    if not work.paged then return end
    local itemId = tonumber(infoItemId)
    -- An id is the whole precondition: without one there is nothing to ask the client
    -- to load, and a re-read of an index we cannot name is a guess.
    if not itemId or itemId <= 0 then return end
    work.cold = work.cold or {}
    -- The per-page ceiling, applied at the RECORDING site rather than at the arming
    -- one, so the list itself never grows past it either. See SCAN_COLD_ROWS_PER_PAGE.
    if #work.cold >= math.max(0, BBB.StoredBound(BBB.SCAN_COLD_ROWS_PER_PAGE, 50)) then
        return
    end
    work.cold[#work.cold + 1] = index
    work.coldIds = work.coldIds or {}
    work.coldIds[#work.coldIds + 1] = itemId
end

local function beginColdRetry(work, generation)
    -- Both of noteColdRow's gates restated, so the arming half is safe read on its own:
    -- the paged lane only, and never twice for one page.
    if work.coldRequested or not work.paged then return false end
    local list = work.cold
    if not list or #list == 0 then return false end
    -- FEATURE-DETECTED, both halves. Item/CreateFromItemID is a modern-ish addition and
    -- the older Classic branches this addon ships on may not carry it; an absent API is
    -- simply today's behaviour, which is what "strictly additive" has to mean.
    local ItemAPI = _G.Item
    if type(ItemAPI) ~= "table" or type(ItemAPI.CreateFromItemID) ~= "function" then
        return false
    end
    work.coldRequested = true
    work.phase = "cold"
    work.index = 1
    local outstanding = 0
    local resumed = false
    -- ARMING, and nothing may resume while it is true.
    --
    -- `ContinueOnItemLoad` calls back SYNCHRONOUSLY when the client already holds the
    -- item — which is the common case here, because the extract pass may have warmed the
    -- cache for that very id a moment earlier. Without this flag the first such callback
    -- finds `outstanding` back at zero, resumes the page and spends the single-shot
    -- latch, all from inside the registration loop's first iteration: the remaining cold
    -- rows are then requested against a page that has already banked, and their
    -- callbacks find the latch spent. Dropped for good, silently, and only on a client
    -- whose cache happened to be warm — the worst shape a bug can take.
    --
    -- The loop below therefore finishes ASKING before anything may finish the page, and
    -- the `outstanding <= 0` check after it is what covers the all-synchronous case.
    local arming = true
    -- ONE resume, whichever bound arrives first. Guarded on the generation AND on the
    -- work table's identity: a page superseded by a foreign query, a restart or the
    -- auction house closing must not be re-entered by a callback the client fires
    -- afterwards.
    local function resume()
        if resumed then return end
        resumed = true
        if not scanInProgress or generation ~= scanGeneration or scanWork ~= work then
            return
        end
        processScanWork(generation)
    end
    for i = 1, #list do
        local itemId = work.coldIds[i]
        local ok, item = pcall(ItemAPI.CreateFromItemID, ItemAPI, itemId)
        if ok and type(item) == "table" and type(item.ContinueOnItemLoad) == "function" then
            outstanding = outstanding + 1
            local armed = pcall(item.ContinueOnItemLoad, item, function()
                outstanding = outstanding - 1
                -- THROUGH runGuarded, because this is the one path into the state
                -- machine the CLIENT drives. The other two ways a retry finishes are
                -- already contained — the timer bound arrives through scheduleGuarded,
                -- and the all-synchronous tail runs inside processScanWork, which its
                -- own caller wrapped — but this callback fires from the client's
                -- dispatch with nothing of ours around it.
                --
                -- What an escape costs here is the whole point: `resumed` is latched
                -- before the work begins, so the timer bound that would have finished
                -- the page is already spent, and the page's response watchdog stood
                -- down when the list-update door cleared `responsePending`. A raise
                -- would leave scanInProgress held with an EMPTY timer queue and nothing
                -- owning the next move — the stuck visit this file has fixed twice, by
                -- way of the feature meant to recover rows. Contained, it takes the
                -- ordinary path instead: salvage what the sweep is holding, abandon,
                -- and record `sweep-failed`.
                if outstanding <= 0 and not arming then runGuarded(resume) end
            end)
            if not armed then outstanding = outstanding - 1 end
        end
    end
    -- Every cold row has now been ASKED for, so a callback may finish the page.
    arming = false
    -- The TIME bound, at the page's own recheck cadence: whatever has landed by then is
    -- banked and the page goes on. Armed unconditionally, so a client that never calls
    -- a single callback back still finishes the page.
    scheduleGuarded(intervalSeconds(), resume)
    -- Everything answered synchronously (a fully cached client, or an API that ran no
    -- callbacks at all): drain now rather than idle until the timer. This is also the
    -- arm that picks up every callback the arming flag above suppressed.
    if outstanding <= 0 then resume() end
    return true
end

-- How often the elapsed-time budget is sampled, in rows. The profiling clock is a C
-- call made on EVERY row today — ~80,000 per full sweep — and the budget exists to
-- keep one turn off the frame, which a sample every other row still serves to within
-- one row's work. Coarser sampling would trade away the very guarantee it is for: a
-- turn could then overrun the millisecond budget by N-1 rows of work.
local CLOCK_EVERY_ROWS = 2

-- Work is spread over timer turns — zero-delay on `fast` alone, with every slower
-- tier inserting whole frames between them. On a live client debugprofilestop
-- provides an additional time budget; the deterministic row ceiling remains the
-- fallback and makes the behavior testable outside WoW. Both are scaled by the pace
-- tier and the adaptive governor (paceWorkBudget), so the numbers below are what the
-- player agreed to spend rather than the raw tunables.
processScanWork = function(generation)
    local work = scanWork
    if not scanInProgress or not work or work.generation ~= generation
        or generation ~= scanGeneration then
        return
    end

    -- Sample the governor once per turn, AFTER the staleness guard above: a turn a
    -- newer generation has already invalidated does no work, so letting it move the
    -- pace would be reading the frame rate of a sweep that is not running.
    samplePace()
    -- Both budgets come from the pacing tier and the governor now, at the SAME
    -- once-per-turn granularity the raw tunables were read at.
    local maxRows, budgetMs = paceWorkBudget()
    local clock = _G.debugprofilestop
    local startedAt = clock and clock() or nil
    local processed = 0
    -- Read the row cap ONCE per turn rather than walking the BBB table on every
    -- emitted row; it is a tunable read at turn granularity everywhere else too.
    local rowCap = scanMaxRows()
    -- How many rows this traversal has banked, TRACKED rather than re-measured. The
    -- extract pass took the LENGTH of the row array on every row it read — the ones
    -- the export filter drops included — and again on every row it emitted, over an
    -- array growing toward SCAN_MAX_ROWS. This loop is the only thing that appends to
    -- it inside a turn, so a counter is the same number without the walk; the turn
    -- re-reads it from the array, which is what keeps it right across turns.
    local emitted = #work.rows

    while processed < maxRows do
        if work.phase == "probe" then
            if work.index > work.numBatch then
                work.phase = "extract"
                work.index = 1
            else
                local hasAllInfo = select(18, GetAuctionItemInfo("list", work.index))
                processed = processed + 1
                work.index = work.index + 1
                if hasAllInfo == false and not work.force then
                    waitForAnotherListUpdate()
                    return
                end
            end
        else
            -- The cold pass walks its own list of indices; the extract pass walks the
            -- batch. One cursor, two domains, so the end test asks the right one.
            local lastIndex = work.phase == "cold" and #(work.cold or {}) or work.numBatch
            if work.index > lastIndex or emitted >= rowCap then
                if work.phase ~= "cold" then
                    -- Stopping with rows still unread means the row cap cut this batch
                    -- short, so whatever we export is a slice and not the listing.
                    -- Decided HERE and never recomputed by the cold pass, whose cursor
                    -- has nothing to say about how much of the BATCH was read.
                    work.truncated = work.index <= work.numBatch
                    -- One bounded retry for the rows the client had not cached, if
                    -- there were any and the page can still afford to wait. True means
                    -- it owns the finish from here.
                    if beginColdRetry(work, generation) then return end
                end
                finishScan(work)
                return
            end
            local i = work.phase == "cold" and work.cold[work.index] or work.index
            work.index = work.index + 1
            processed = processed + 1
            local _, _, count, _, _, _, _, minBid, _, buyoutPrice, _, _, _, _, _, _,
                infoItemId, hasAllInfo = GetAuctionItemInfo("list", i)
            if hasAllInfo == false then
                -- A COLD ROW on an otherwise-ready page. The readiness probe passed
                -- (or its budget was forced through), so this is not the whole page
                -- waiting on the client — it is one listing whose item the client has
                -- not cached, and today it is simply dropped. Remember the index and
                -- the id the browse tuple already gave us; noteColdRow decides whether
                -- a bounded retry is worth arming (see it, and beginColdRetry).
                --
                -- The COLD phase itself never records: a row that is still unresolved
                -- after its retry is the drop this always was, and re-recording it
                -- would build a list that never drains.
                if work.phase ~= "cold" then noteColdRow(work, i, infoItemId) end
            else
                -- Position 17 is itemID in the SAME signature revision that puts
                -- hasAllInfo at 18 — which the destructure above already depends on,
                -- and which Blizzard's own Classic auction UI destructures
                -- identically. Taking it here saves a second C call and a fresh
                -- ~60-character link string per row (tens of thousands of
                -- allocations on a full sweep). The link parse stays as the
                -- fallback, so a signature change degrades to the old cost instead
                -- of dropping every row.
                local itemId = tonumber(infoItemId)
                if not (itemId and itemId > 0) then
                    -- Presence AND type, exactly as the sibling owner-list reader
                    -- guards the identical call (OwnedAuctions): a nil global raises,
                    -- and so does `:match` on any non-string truthy return. A raise
                    -- here lands in scheduleGuarded's pcall, so the whole visit
                    -- degrades to "no data was saved" with no visible error.
                    --
                    -- Which is why the PRESENCE half is now Constants' ClientCall: the
                    -- probe read the global on truthiness, so a table left over it
                    -- raised, and that degradation was the outcome —
                    -- salvageFailedSweep settles the sweep under "sweep-failed",
                    -- abandonScan drops the crawl, and the visit ends here rather
                    -- than at the end of the listing. (The rows it was holding do
                    -- reach disk now, #291; the pages it never read do not.) The
                    -- absent arm has always been per-ROW instead: an
                    -- unnameable listing is skipped and the sweep reads the rest of
                    -- the auction house to its end.
                    local link = BBB.ClientCall(_G.GetAuctionItemLink, "list", i)
                    itemId = link and type(link) == "string"
                        and tonumber(link:match("item:(%d+)")) or nil
                end
                -- Feed the public item-name index from rows we are reading anyway,
                -- inside this same work budget — including the bid-only and
                -- sub-1c-per-unit rows the export filter below drops, whose names are
                -- no less real. Local-only and consent-free (Names.lua keeps no
                -- upload lane); guarded because not every TOC loads that file.
                --
                -- ID-ONLY, like every other caller (OwnedAuctions, Inventory,
                -- Tooltip), and NOT the browse tuple's return 1 this lane used to
                -- pass. That return is the AUCTION's display name while `itemId` is
                -- the BASE item id, and the two disagree on exactly the rows Classic
                -- has most of: a random-property item carries its suffix ("Warden
                -- Staff of the Owl") under the base id shared by every other suffix
                -- of it, and a caged battle pet carries the species name under item
                -- 82800. RecordItemName treats a supplied name as authoritative and
                -- refreshes a repeat id with it, so whichever variant a batch read
                -- last won the index and the value flipped between scans — under a
                -- key desktop/ui's holdings panel reads on the assumption that one
                -- id is one string everywhere. The lookup this defers to costs one
                -- GetItemInfo per genuinely NEW id per sweep, not one per row
                -- (Names.lua short-circuits an id already carrying both halves), and
                -- it fills the vendor sell price this lane never contributed.
                -- CALLABILITY, not presence (#308): a truthy non-function passes an
                -- `if` and raises at the call, from inside the row extract — so the
                -- sweep's whole batch is lost to a containment that swallows it.
                if itemId and itemId > 0 and type(BBB.RecordItemName) == "function" then
                    BBB:RecordItemName(itemId)
                end
                if itemId and count and count > 0 and buyoutPrice and buyoutPrice > 0 then
                    local unit = floor(buyoutPrice / count)
                    -- Drop sub-1c-per-unit stacks (floor → 0): protocol Copper is
                    -- .nonnegative() so a 0c unit price would pass Zod and pollute
                    -- market-value aggregates as junk.
                    --
                    -- No UPPER bound, deliberately, and the reason is the CLIENT's cap
                    -- alone (#277). The legacy auction house caps a buyout at
                    -- MAXIMUM_BID_PRICE = 2,000,000,000 copper — 200,000g, which sits
                    -- 147,483,647c below INT4_MAX — enforced by Blizzard's own
                    -- Blizzard_AuctionUI on posting and on bidding, at that same value
                    -- on every Classic branch (MoP does not raise it). The scanner only
                    -- runs on a client where that stack IS the auction house
                    -- (legacyAuctionClient gates both entry points), and it exports
                    -- PER-UNIT values, which are `<=` the stack total. So there is
                    -- nothing here for a capture-side filter to save, and a filter
                    -- would silently DROP the most valuable listings on the realm
                    -- rather than report them.
                    --
                    -- The scan tuple's money cells are BIGINT-backed and carried as
                    -- lossless JSON integers through 2^53-1. That wider wire still does
                    -- not justify trusting a hand-edited SavedVariables value: the
                    -- desktop owns the safe-integer and reconstructed stack-total
                    -- checks before upload. This capture path needs no duplicate upper
                    -- filter because the client's smaller stack-total cap already
                    -- proves both conditions for every row it can return.
                    if unit > 0 then
                        -- [ itemId, quantity, unitBuyout, minBid, timeLeft ]; both
                        -- copper values are per-unit.
                        -- getAll banks straight into work.rows, so its unique-item
                        -- set is maintained here, one lookup per emitted row. The
                        -- paged path deliberately does NOT count here: a per-page
                        -- work table cannot see the crawl-wide set, and its rows
                        -- are not banked until finishScan applies the row cap.
                        if not work.paged then
                            noteUniqueItem(work, itemId)
                            -- The download lane's own bank site, and the same
                            -- reason the count is kept here: a getAll's work rows
                            -- ARE the export, while a paged sweep's are priced
                            -- where finishScan banks them into the crawl.
                            noteScanPrice(work, itemId, unit)
                        end
                        local k = emitted + 1
                        emitted = k
                        local recycled = pooledRow(work, k)
                        if recycled then
                            recycled[1] = itemId
                            recycled[2] = count
                            recycled[3] = unit
                            recycled[4] = floor((minBid or 0) / count)
                            recycled[5] = clampTimeLeft(GetAuctionItemTimeLeft("list", i))
                            work.rows[k] = recycled
                        else
                            work.rows[k] = {
                                itemId,
                                count,
                                unit,
                                floor((minBid or 0) / count),
                                clampTimeLeft(GetAuctionItemTimeLeft("list", i)),
                            }
                        end
                    end
                end
            end
        end

        if startedAt and budgetMs > 0 and processed % CLOCK_EVERY_ROWS == 0
            and clock() - startedAt >= budgetMs then
            break
        end
    end

    if scanWork == work then scheduleScanWork(generation) end
end

-- ── The sprint's ready edge ─────────────────────────────────────────────────────
--
-- Inside the sprint, and ONLY inside it, the crawl watches the client's gate from an
-- OnUpdate script instead of polling it on a timer, so the next page goes out on the
-- very frame the gate opens rather than up to 0.25 s later.
--
-- WHY IT MATTERS AND WHY IT IS BOUNDED. The sprint's whole job is the first seconds
-- of a visit, and this file's own measurement says a client whose throttle period is
-- ~0.1 s turns a 0.25 s poll into ~4 pages a second where the gate would allow ~10 —
-- the difference between clearing the ingest service's 500-row partial-grant floor in
-- a thirteen-second visit and missing it. The exposure is the sprint's own bound:
-- SCAN_SPRINT_ROWS rows or SCAN_SPRINT_MAX_SECONDS, whichever first, at most once a
-- visit. Past that the watcher tears itself down and the paced timer chain — the
-- polite floor, the tier stretch, the governor — is exactly what it always was. A
-- per-frame poll for the REST of a multi-minute crawl is precisely the impoliteness
-- the community's floor-free scanners are criticised for in SCAN_SPRINT_ROWS, and
-- this deliberately does not become one.
--
-- ONE MOVE, TWO CHAINS, AND A TOKEN. The watcher does NOT replace the timer poll — a
-- per-frame script is a thing that can fail to run (a client that cannot install it, a
-- future harness or client that renders nothing), and a sweep wedged for a whole visit
-- with scanInProgress held is the exact failure this file has fixed twice already. So
-- both are armed off one refusal and `crawl.readyEdgeToken` decides which of them acts:
-- whichever arrives first bumps it, and the other finds its own token stale and stands
-- down. Without that, a gate that opened before the backstop fired would query the same
-- page twice — appending it twice and skipping the next one unqueried, which is the
-- hazard the whole correlation apparatus exists for.
--
-- The watcher runs sprintTick rather than isSprinting, for the reason the gate arm
-- does: it is a PACING site. That is also what guarantees it terminates — the sprint's
-- wall clock is spent by the very ticks this script makes, and the latch hands the
-- crawl back to the timer chain.
local function armSprintReadyEdge(crawl, generation, token)
    if not sprintReadyFrame then
        if type(_G.CreateFrame) ~= "function" then return false end
        -- UNNAMED, so nothing is published as a global; see the declaration.
        local ok, frame = pcall(_G.CreateFrame, "Frame")
        if not ok or type(frame) ~= "table" or type(frame.SetScript) ~= "function" then
            return false
        end
        sprintReadyFrame = frame
    end
    sprintReadyFrame:SetScript("OnUpdate", function()
        -- Every reason this watcher has no business acting, checked first and on
        -- every frame: a superseded generation, a settled sweep, a crawl replaced
        -- under us, or a token some other chain has already taken the move with.
        if not scanInProgress or generation ~= scanGeneration or pagedCrawl ~= crawl
            or crawl.readyEdgeToken ~= token
        then
            disarmSprintReadyEdge()
            return
        end
        -- A download the crawl has parked on, an open step-aside window, or a pending
        -- restart: something else owes the sweep its next move, and the backstop timer
        -- is already armed for it. Stand down without taking the token, so that timer
        -- still runs.
        if crawl.awaitingDownload or crawl.restartRequested
            or nowSeconds() < (crawl.yieldUntil or 0)
        then
            disarmSprintReadyEdge()
            return
        end
        -- The sprint's own clock, spent here exactly as the gate arm spends it. False
        -- means the window just latched: the polite floor governs from now on, so the
        -- timer chain — already armed — takes the crawl back.
        if not sprintTick(crawl) then
            disarmSprintReadyEdge()
            return
        end
        -- A gate that RAISED is read as SHUT, the same direction pagedTick takes one
        -- function over: this edge exists to take a page the instant the client will
        -- accept one, and a gate nobody can read has not accepted anything. It used
        -- to treat a raise as OPEN and re-enter the tick, so one fact about the
        -- client had two answers inside one crawl.
        local canQuery = true
        if _G.CanSendAuctionQuery then
            canQuery = auctionQueryGate() or false
        end
        if not canQuery then return end
        -- THE EDGE. Take the token first, which is what stands the backstop timer down,
        -- then disarm before re-entering the tick: pagedTick may refuse again and
        -- re-arm us, and a watcher still installed while its own tick runs could fire a
        -- second time inside the same query.
        crawl.readyEdgeToken = (crawl.readyEdgeToken or 0) + 1
        disarmSprintReadyEdge()
        -- THROUGH THE SAME CONTAINMENT every scheduled turn uses, without the timer.
        -- This runs inside the client's own OnUpdate dispatch, where an unprotected
        -- raise propagates into Blizzard's frame loop; runGuarded is exactly what
        -- scheduleGuarded would have wrapped it in, including the salvage.
        runGuarded(function() pagedTick(generation) end)
    end)
    return true
end

-- `edgeToken`, when given, is the gate arm's backstop token: the tick stands down if
-- the sprint's frame watcher has already taken that move. Every other caller omits it
-- and is unconditional, exactly as before.
schedulePagedTick = function(generation, delay, edgeToken)
    scheduleGuarded(delay or 0, function()
        pagedTick(generation, edgeToken)
    end)
end

-- Drives page advancement: honour the user-yield window, restart-from-page-0 on
-- resume, the polite inter-query interval, and the client's CanSendAuctionQuery
-- gate before issuing the next paged query. Stale ticks (a bumped generation)
-- fall through as no-ops, which is how a foreign query or AH close cancels them.
pagedTick = function(generation, edgeToken)
    local crawl = pagedCrawl
    if not scanInProgress or not crawl or generation ~= scanGeneration then return end
    -- The gate arm's backstop, stood down because the sprint's frame watcher already
    -- took this move. Only that one call site passes a token; see armSprintReadyEdge.
    if edgeToken and crawl.readyEdgeToken ~= edgeToken then return end
    -- AND THE OTHER HALF OF THE SAME RACE. One refusal arms two chains under one token,
    -- and whichever ARRIVES first has to take the token away from the other. The
    -- watcher's half does that for itself (it bumps and disarms before re-entering
    -- here); the timer's half is this, and without it the watcher stayed installed with
    -- its own guard still matching. Inside the sprint that is immediately reachable:
    -- crawlPageInterval is 0 while the sprint holds, so the interval gate below does not
    -- hold the crawl back, and the very next rendered frame re-queries the page this
    -- turn is about to ask for — page N twice, page N+1 skipped unqueried, which is the
    -- duplicate the whole correlation apparatus exists to prevent.
    if edgeToken then
        crawl.readyEdgeToken = edgeToken + 1
        disarmSprintReadyEdge()
    end
    -- `/bbb autoscan off` is the local kill switch for the AUTOMATIC crawl, and this
    -- is the only place a page query is ever issued — every other query site already
    -- reads the preference, so without this one the switch was inert for the rest of
    -- the visit (measured: 16 further queries after the flip, and the sweep never
    -- settled). Settle with what the sweep captured rather than abandoning it. An
    -- explicit /bbb scan boost is exempt: StartScan never consults the preference, so
    -- the command stays usable with automatic scanning off and must not be cancelled
    -- by it. AFTER the generation guard above, never before — a stale tick must not
    -- settle a sweep it does not own. An unreadable preference is NOT "enabled":
    -- ProfileTable answers nil, and this runs inside scheduleGuarded's pcall, where
    -- indexing a corrupt scalar would abandonScan and discard the crawl instead.
    if not scanIsManual then
        local sc = BBB:ProfileTable("scanner")
        if not (sc and sc.enabled) then
            -- RESUMABLE: the switch is the player pausing the automatic crawl, not
            -- the listing running out, so turning it back on at a later visit should
            -- carry on rather than re-walk the pages this one already read.
            finishPagedSweep(false, false, true, nil, "autoscan-off")
            return
        end
    end
    -- Parked on a whole-market download. No page query may go out while one is
    -- outstanding: it would fill the very frame the download's answer has to be told
    -- apart in. Nothing re-arms this tick — the wait's own watchdog owns the next
    -- move, through unparkCrawlAfterDownload — so returning is the whole behaviour.
    if crawl.awaitingDownload then return end
    local now = nowSeconds()
    if now < crawl.yieldUntil then
        schedulePagedTick(generation, crawl.yieldUntil - now)
        return
    end
    -- Past the step-aside, so the sprint's clock starts again from here. THE ONLY
    -- resume point, because this is the only place a parked crawl takes its turn back
    -- — and it sits above the restart branch and the gate for the same reason the
    -- yield check does: nothing else in this tick may run while the window is open.
    resumeSprintAfterPark(now)
    -- And the gate patience clock, at the same single resume point and for the same
    -- reason: the seconds the crawl spent standing aside were never seconds it was
    -- refused in.
    resumeGateAfterPark(crawl, now)
    if crawl.restartRequested then
        -- Reset to a fresh page-0 sweep, but DO NOT query here — fall through to
        -- the SAME interval + CanSendAuctionQuery gate as a normal advance. A
        -- browse that triggered the restart may still own the query throttle;
        -- querying unconditionally would be rejected with no list update, leaving
        -- scanInProgress true and the crawl wedged until AH close. lastQueryAt is
        -- deliberately NOT reset, so the interval check passes immediately (the
        -- yield window already elapsed) and only the throttle can defer us.
        crawl.restartRequested = false
        -- Bound the restarts. A listing that will not hold still could otherwise
        -- re-crawl from page 0 for the entire visit, exporting nothing and holding
        -- the in-progress guard; the getAll path has had the equivalent bound
        -- (SCAN_MAX_EVENTS forcing the traversal through) all along.
        crawl.restarts = (crawl.restarts or 0) + 1
        if crawl.restarts > (BBB.StoredBudget(BBB.SCAN_MAX_RESTARTS)) then
            -- gave up on a listing that would not hold still
            finishPagedSweep(false, nil, nil, nil, "restart-budget")
            return
        end
        crawl.page = 0
        crawl.seen = 0
        crawl.rows = {}
        -- The banked rows are discarded, so the set derived from them goes too —
        -- otherwise a restarted sweep would report items it no longer holds a
        -- single listing for.
        crawl.uniqueIds = nil
        crawl.uniqueCount = 0
        -- And the price map derived from the same discarded rows, for the same
        -- reason: a restarted sweep must not carry forward a buyout it no longer
        -- holds a listing for into the envelope it eventually writes.
        crawl.priceMap = nil
        crawl.pagesSeen = 0
        -- The sweep restarts, so its completeness evidence does too: a total
        -- observed against the discarded pages says nothing about the new ones, and
        -- a drift recorded then must not condemn a sweep that has not begun.
        crawl.listingsTotal = nil
        crawl.totalMoved = false
        -- A restart discards exactly the rows a resume brought back, so whatever
        -- this sweep now becomes, it is no longer a continuation of an earlier
        -- visit and must not report itself as one. The resume COUNT stays: it
        -- bounds the chain, and erring toward the bound is the safe direction.
        crawl.resumed = false
        -- The two things derived from those discarded pages go with them. The delta
        -- baseline MUST return to zero or the restarted sweep could never clear it —
        -- pagesSeen is 0 again above — and it would then bank a whole realm and
        -- store none of it. And the sweep is no longer stitched across a gap: every
        -- page it holds from here is read in this visit, so the wire label is
        -- available to it again on its own merits.
        crawl.resumedPagesSeen = 0
        -- Its row twin, for the identical reason: crawl.rows is a fresh table above,
        -- so a baseline left at the discarded hydration count would make every row
        -- this sweep goes on to read look like one it inherited.
        crawl.resumedRows = 0
        -- And its raw-count twin. crawl.seen is back to 0 above, so a baseline left at
        -- the hydration count would subtract a restarted sweep's whole reading away
        -- and report a realm re-walked from page 0 as one that read nothing.
        crawl.resumedSeen = 0
        crawl.stitched = false
        -- The other two label vetoes go with the pages that earned them, for the same
        -- reason `stitched` does. Both are recorded against pages this restart discards
        -- — a frame taken past the recheck bound, and a page banked with its readiness
        -- budget spent — so a sweep re-reading the listing from page 0 must be able to
        -- claim the wire label on its own evidence. Neither is a way around its bound:
        -- every site that REQUESTS a restart requires pagesSeen == 0, and the restarts a
        -- page-0 crawl can spend are bounded by SCAN_MAX_RESTARTS.
        crawl.frameTaken = false
        crawl.forced = false
        crawl.preFrame = nil
        -- The take door's retract decision goes with the frame it was made about: a
        -- restart discards every page it could have described.
        crawl.retractPage, crawl.retractFrame = nil, nil
        -- The per-page re-read budget goes with the page it was counting. armPreFrame
        -- refreshes it only when a DIFFERENT page is asked for, and a restart re-asks
        -- for page 0 against a frame that may already hold it — so without this the
        -- restarted sweep would inherit the discarded one's count and give up early.
        -- The restart itself stays bounded by SCAN_MAX_RESTARTS, as it always was.
        crawl.frameChecks = 0
        crawl.pageEvents = 0
        crawl.emptyChecks = 0
        crawl.frameWaitChecks = 0
        crawl.resolutionChecks = 0
        crawl.refusedQueries = 0
        -- And the refusal run's clock, which is what decides the give-up (see the
        -- gate arm).
        crawl.gateRefusedSince = nil
        -- And the park marker with them: a marker outliving the run it belongs to would
        -- push a LATER run's anchor forward by a gap that was never part of it.
        crawl.gateParkedAt = nil
        -- Likewise the interruption budget: the page it was counting against is one
        -- of the discarded ones, and the restarted sweep re-reads page 0 from
        -- scratch. This refresh is not a way around that bound — every site that
        -- REQUESTS a restart requires pagesSeen == 0, so a crawl cannot buy itself a
        -- fresh interruption budget by restarting once it has banked a page, and the
        -- restarts a page-0 crawl can spend are bounded by SCAN_MAX_RESTARTS.
        crawl.midPageChecks = 0
        crawl.responsePending = false
        -- A pre-restart recheck timer (captured the OLD generation) will no-op on
        -- fire; free the single-chain guard, and retire its sequence so that stale
        -- timer cannot later free the guard the restarted sweep arms.
        releasePageRecheck(crawl)
        scanEventCount = 0
        -- The sweep re-begins from page 0 and discards every previously captured
        -- row, so the consent capture window restarts here too.
        scanStartedAt = BBB:ServerNow()
    end
    -- The stitch's own budget, spent HERE and not only at restore. SCAN_RESUME_MAX_SPAN
    -- bounds THE ARTIFACT — wall clock from the original capture-window start to the
    -- scannedAt the export is finally stamped with — but restoreResumePoint can only
    -- measure the span a checkpoint ARRIVES with. The visit that accepts it then adds its
    -- own crawl on top, which this file's own numbers put at 13-20 minutes on a
    -- 40,000-row realm before the pace tiers stretch it: measured, a 600 s hop the bound
    -- had just admitted produced one envelope describing 2,840 s, under a tunable whose
    -- comment says half an hour is the widest stitch the ingest service's hourly buckets
    -- can take. So the span is re-read before every page that would WIDEN that window,
    -- and a stitch that has spent it settles with what it holds. What survives is one
    -- page in flight: the check cannot see the page already being read, so the artifact
    -- is bounded by SCAN_RESUME_MAX_SPAN plus one page round trip rather than exactly.
    --
    -- STITCHED crawls only. A single visit's crawl spans its own duration whatever this
    -- tunable says, and cutting THAT short is a different bound nobody has asked for;
    -- the artifact this one was added for is the one built across a gap.
    --
    -- NOT resumable, on the same test finishPagedSweep's contract applies to every other
    -- give-up: the span only ever grows, so a checkpoint parked here is one
    -- restoreResumePoint would refuse on the way back in. Dropping the cursor sends the
    -- next visit to page 0 with a capture window of its own, which is exactly what the
    -- end of a SCAN_MAX_RESUMES chain already produces.
    --
    -- A clock that cannot be read settles too. An unverifiable span is REFUSED rather
    -- than assumed fresh — restoreResumePoint refuses a checkpoint it cannot measure for
    -- that reason — and a crawl whose ServerNow answers nil is one StoreExport would
    -- refuse the envelope over anyway. Placed after the restart branch above, which
    -- discards the resumed pages and re-opens the window, so a restarted sweep is
    -- measured against its own start and not its predecessor's.
    if crawl.stitched then
        local windowNow = BBB:ServerNow()
        local windowStart = tonumber(scanStartedAt)
        if not windowNow or not windowStart
            or (windowNow - windowStart) > resumeMaxSpan()
        then
            -- the stitched capture window is spent
            finishPagedSweep(false, nil, nil, nil, "resume-span")
            return
        end
    end
    -- The other place one page follows another, so the gate AND the reschedule read
    -- the CRAWL's interval — read once into a local, because a gate measured against
    -- one value and rescheduled against another is a gate that can never pass. Zero
    -- while the visit is still inside its sprint, which is the whole of what the
    -- sprint does to this loop: the CanSendAuctionQuery gate below is untouched and
    -- remains the hard throttle (see SCAN_SPRINT_ROWS).
    local pageInterval = crawlPageInterval(crawl)
    local sinceQuery = now - crawl.lastQueryAt
    if sinceQuery < pageInterval then
        schedulePagedTick(generation, pageInterval - sinceQuery)
        return
    end
    -- A client with no gate at all is unthrottled (the pre-existing reading); one that
    -- raised out of its own gate is treated as SHUT, so the crawl waits its recovery
    -- interval instead of taking a page it was never sanctioned for.
    local canQuery = true
    if _G.CanSendAuctionQuery then
        canQuery = auctionQueryGate() or false
    end
    if not canQuery then
        -- The client throttle is a RECOVERY wait, not the inter-page rhythm: this is
        -- the crawl asking again for a slot it did not get, and pacing it would only
        -- lengthen the window in which the sweep appears stuck. Raw interval, as
        -- every other recovery chain in this file keeps.
        --
        -- INSIDE THE SPRINT IT IS A POLL, and backing off the polite floor here is the
        -- floor the sprint exists to lift. The sprint's next tick fires ~16 ms after
        -- the previous page was extracted, which is precisely when a legacy client's
        -- own gate is most likely to still be shut — so on any client whose throttle
        -- period outlives the page round trip this refusal is the NORMAL path of a
        -- sprint, not an exception, and `intervalSeconds()` there would put the whole
        -- sprint back on the 1.0 s floor. Measured under a modelled gate that closes
        -- for 0.1 s after each query: 0.08 s/page becomes 1.08 s/page, i.e. within 40%
        -- of the paced floor the sprint is meant to bypass, and a thirteen-second visit
        -- drops from 600 rows to ~450 — back under the server's partial-grant floor,
        -- which is the field failure this change exists to fix.
        --
        -- 0.25 is the same lower bound the post-sprint arm already keeps, so the poll
        -- is bounded by the one number both arms share and the client's gate is still
        -- the only thing deciding when a query goes out.
        --
        -- AND IT IS A WAIT, not a countdown to abandonment. A refusal used to record
        -- nothing at all, so a client whose query slot was held for the whole visit
        -- left this chain running with scanInProgress held and the panel frozen; the
        -- 2026-08-19 answer to that was to spend a unit of SCAN_MAX_EVENTS per
        -- refusal, which bounded it at forty polls — forty SECONDS against this arm's
        -- one-second cadence — and that bound is what the megarealm field report ran
        -- into from the other side. A shut gate is CONTENTION for the one query slot
        -- Blizzard gives every consumer of this auction house, and the right answer to
        -- contention is to wait for it, not to end the visit. So the crawl now stays
        -- alive in a `gate` wait, polls at the same cadence, and settles only after
        -- SCAN_GATE_PATIENCE_SECONDS of CONTINUOUS refusal — which also means
        -- /bbb scan answers "a scan is already running" throughout, instead of the
        -- throttle refusal a dead sweep left the player typing into over and over.
        --
        -- ITS OWN CLOCK, not the page's recheck budgets. Those are per-PAGE (the
        -- empty-page, frame-wait and resolution counters) and the recheck chain spends
        -- them; a refusal that ate into one would settle a healthy sweep early on the
        -- next slow page. CONSECUTIVE, cleared
        -- below by a query that actually goes out, because a gate that shuts and opens
        -- across an 800-page crawl is the ordinary client.
        --
        -- NOT SPENT INSIDE THE SPRINT, and the two halves compose in that order
        -- deliberately: DE-ESCALATE FIRST, SETTLE SECOND. The sprint polls four times
        -- a second, so charging its refusals against the same window would spend the
        -- patience before the crawl had ever reached the polite floor this sprint
        -- bound exists to hand it to.
        -- Read ONCE, because the predicate latches (see sprintTick). A gate refusal is
        -- a PACING site, not a readout, so it takes the anchoring form — and it keeps
        -- spending the sprint's clock, which is what de-escalates a sprint the client
        -- will not answer (see noteSprintPark for the time that IS excluded).
        local stillSprinting = sprintTick(crawl)
        if not stillSprinting then
            -- WHEN this unbroken run of refusals began — a WALL CLOCK rather than a
            -- count, because a count polled once a second silently meant "forty
            -- seconds" (see SCAN_GATE_PATIENCE_SECONDS). Set on the first refusal of
            -- an episode and cleared by the next query that actually goes out, which
            -- is what makes it a RUN rather than a lifetime.
            crawl.gateRefusedSince = crawl.gateRefusedSince or now
            if (now - crawl.gateRefusedSince) >= gatePatienceSeconds() then
                -- RESUMABLE, and its own label, since 2026-08-19 (#317's symptom by a
                -- second route). This arm inherited both from the selfQuery-raise arm
                -- fifty lines down, whose justification — "a client that would not
                -- answer AT ALL, or would not be asked, is a property of the client
                -- rather than of one page" — was written before this arm existed and
                -- does not describe it. A shut CanSendAuctionQuery is CONTENTION: the
                -- one query slot Blizzard gives every consumer of this auction house,
                -- held by somebody else for a stretch. Every other contention give-up
                -- in this file parks a cursor (yield-budget, frame-taken,
                -- page-unanswered, empty-page, autoscan-off, ah-closed), and dropping
                -- one here sent the next visit back to page 0 of a realm that needs
                -- 800+ pages to walk, for a minute of a second addon crawling hard.
                -- Worse than one visit's loss: restoreResumePoint takes the cursor on
                -- entry, so a crawl that had RESUMED left nothing behind at all and the
                -- whole accumulated chain died here.
                finishPagedSweep(false, nil, true, nil, "gate-refused")
                return
            end
        end
        -- INSIDE THE SPRINT, the frame is the better clock: the next page goes out on
        -- the very frame the gate opens rather than up to a quarter-second later. The
        -- timer below is armed either way as the backstop, and the token is what stops
        -- the two from both acting — see armSprintReadyEdge for the whole arrangement.
        -- NOT `edgeToken`, which is this function's own parameter: the token a turn
        -- ARRIVES with and the token a refusal ISSUES are two different values, and
        -- naming them alike made them read as one — in the exact function where the race
        -- between the two chains is decided (luacheck W422).
        local issuedToken = (crawl.readyEdgeToken or 0) + 1
        crawl.readyEdgeToken = issuedToken
        if stillSprinting then armSprintReadyEdge(crawl, generation, issuedToken) end
        schedulePagedTick(generation,
            stillSprinting and 0.25 or math.max(intervalSeconds(), 0.25), issuedToken)
        return
    end
    -- The paged twin of processScanWork's sample, and the reason the crawl has one at
    -- all: a page query and the extraction that follows it are the two things this
    -- file does to a frame, and pacing only one of them leaves the other unmeasured.
    --
    -- HERE, past every early return above, and not at the top of the tick. A tick that
    -- returns through the yield window, the inter-page interval or the
    -- CanSendAuctionQuery refusal issues no query and extracts nothing, so it costs
    -- the player no frame and has no business moving the governor. The refusal path is
    -- the one that made this matter: it re-ticks every max(intervalSeconds(), 0.25)
    -- for as long as the throttle stays shut, so sampling above it let a run of
    -- refusals walk paceScale to its floor on frames the sweep was not consuming — and
    -- then the crawl paid up to SCAN_PACE_MAX_PAGE_STRETCH for load it never caused.
    -- The relative rule sharpens it: paceBaseline is a pre-sweep reading, so a machine
    -- that slows for unrelated reasons during a long idle wait would read as "the scan
    -- is costing this player frames" while the scan sat still.
    -- RATE-LIMITED DURING THE SPRINT, not skipped. The governor's down-steps are
    -- multiplicative and its up-steps additive, so at the sprint's ~13 queries a second
    -- a transient frame dip reaches SCAN_PACE_MIN_SCALE in about 0.2 s and then needs
    -- ~8 good samples to climb back — after which the rest of the visit runs at the
    -- capped 4 s/page stretch. That is the same end state a paced crawl reaches, at
    -- ~20x the speed, off evidence the player never had time to feel.
    --
    -- Rate-limited rather than SKIPPED, because the sprint is exactly when the sweep is
    -- costing the most frames and a governor blind through it is blind when it matters.
    -- One sample a second is the cadence the paced crawl already gives it.
    if not sprintTick(crawl) or (now - (lastPaceSampleAt or -math.huge)) >= 1 then
        lastPaceSampleAt = now
        samplePace()
    end
    crawl.lastQueryAt = now
    -- The sweep is no longer stepping aside: the list-update that follows THIS
    -- query is ours to consume. Cleared here rather than when the yield elapsed so
    -- a late list-update from the player's own browse — which can still arrive
    -- while we wait on the inter-query interval or the client throttle — is never
    -- read as our page's response.
    crawl.parked = false
    -- Correlation snapshot: the paged twin of getAllPreBatch. AUCTION_ITEM_LIST_UPDATE
    -- carries no correlation token, the client re-fires it for status changes and late
    -- item resolution, and Blizzard's own browse frame keeps the PREVIOUS page on
    -- display while a query is outstanding — so an update landing in the round trip
    -- used to be consumed as this page's answer: page N appended twice, page N+1
    -- skipped unqueried, and the whole thing stamped complete.
    armPreFrame(crawl)
    -- Ask for a deterministic order before asking for the page. See SCAN_PIN_SORT:
    -- inert when the knob is off or the client has no such API, and never a reason a
    -- page is not queried.
    pinListSort()
    if not selfQuery("", nil, nil, crawl.page, false, 0, false, false, nil) then
        -- The call raised, so this page was never asked for. Step aside again and
        -- spend one unit of the REFUSAL budget, so a client that keeps refusing settles
        -- the sweep instead of retrying for the whole visit. Its own counter since #179:
        -- a query the client will not take is a different fact from a page reading
        -- empty, and sharing one counter let a page that had polled empty a few times
        -- give up on fewer refusals. Reset only AFTER a query that actually went out,
        -- which is what bounds this.
        crawl.parked = true
        crawl.refusedQueries = (crawl.refusedQueries or 0) + 1
        if crawl.refusedQueries >= BBB.StoredBound(BBB.SCAN_MAX_QUERY_REFUSALS, 40) then
            -- the client would not take our query
            finishPagedSweep(false, nil, nil, nil, "query-refused")
            return
        end
        schedulePagedTick(generation, intervalSeconds())
        return
    end
    -- A fresh page: its readiness budgets start here, and until its list-update is
    -- consumed the browse frame still holds the PREVIOUS page.
    crawl.pageEvents = 0
    crawl.emptyChecks = 0
    crawl.frameWaitChecks = 0
    crawl.resolutionChecks = 0
    crawl.refusedQueries = 0
    -- And the gate refusals that preceded this query are settled by it: the patience
    -- window is the half that decides the give-up (see the gate arm above).
    crawl.gateRefusedSince = nil
    -- And the park marker, on the same rule the restart branch states: it belongs to the
    -- run that just ended.
    crawl.gateParkedAt = nil
    -- One episode of the client refusing us, ended. The chat refusal /bbb scan prints
    -- speaks once per episode rather than once per attempt (see StartScan), and this
    -- is where an episode demonstrably ends: a query went out.
    throttleNoticeGiven = false
    -- A query DID go out, so the contention detector's window opens here: if no
    -- list-update at all reaches our own frame before this page's watchdog fires, the
    -- event is being delivered somewhere we are not, which is a different failure from
    -- a frame that keeps holding the previous page. See listingContended.
    crawl.queryListUpdates = listUpdatesSeen
    crawl.responsePending = true
    scheduleResponseTimeout(generation, crawl.page)
end

-- Set up the chunked worker for the current page's batch (shared by the list-
-- update handler and the empty-page re-check tick).
--
-- `retractOnRepeat` is set by the two TAKE doors alone, and only when the frame they
-- released is the one the crawl already banked. The extraction runs either way — the
-- rows have to be read before finishScan can decide anything about them, and the
-- readiness probe is what clears the page's budgets — but finishScan then drops them
-- rather than appending them a second time. See its paged branch for the whole trade.
local function beginPageWork(numBatch, force, retractOnRepeat)
    scanWork = {
        generation = scanGeneration,
        region = pagedCrawl.region,
        phase = "probe",
        index = 1,
        numBatch = numBatch,
        pageRowCount = numBatch,
        paged = true,
        force = force,
        retractOnRepeat = retractOnRepeat and true or false,
        rows = {},
    }
    scheduleScanWork(scanGeneration)
end

-- Bounded re-read of the current page when a list-update arrived with an empty
-- batch mid-crawl (0 < seen < numTotal). An early AUCTION_ITEM_LIST_UPDATE can
-- precede the populated batch, so we must not finish (that truncates the export);
-- but a genuinely empty page may emit only one update, so we cannot merely wait
-- either. Re-read on a timer: process the batch once it populates, or after a
-- bounded number of empty checks treat the page as genuinely empty and finish.
-- Generation-guarded so yield/restart/close cancel it. SINGLE-CHAIN: exactly one
-- recheck timer may be pending per crawl (`crawl.recheckScheduled`). Callers must
-- not schedule while one is pending — AUCTION_ITEM_LIST_UPDATE is a global,
-- uncorrelated event (status changes fire it with no query), so N near-simultaneous
-- empty updates would otherwise spawn N chains, each spending the same per-page
-- recheck counters and draining the give-up budget to ~budget/N → premature finish +
-- truncated export.
--
-- `delay` overrides the inter-page interval for the one caller that knows a later
-- instant is the only useful one: a chain armed for the ordinary hop inside an open
-- step-aside window would fire, find the window still open and have to arm itself
-- again, which is a busy-wait against a deadline this file already knows. nil keeps
-- the shipped cadence, which is what every other caller wants.
schedulePagedPageRecheck = function(generation, delay)
    local seq
    if pagedCrawl then
        pagedCrawl.recheckSeq = (pagedCrawl.recheckSeq or 0) + 1
        seq = pagedCrawl.recheckSeq
        pagedCrawl.recheckScheduled = true
    end
    scheduleGuarded(delay or intervalSeconds(), function()
        pagedPageRecheck(generation, seq)
    end)
end

pagedPageRecheck = function(generation, seq)
    local crawl = pagedCrawl
    if not crawl then return end
    -- Free the single-chain guard the moment THIS chain's timer fires — BEFORE the
    -- staleness gate, as the getAll twin already does. A recheck invalidated by a
    -- generation bump that PARKS the sweep (a player search keeps the captured rows,
    -- so pagedTick's restart branch never runs) otherwise returned below with the
    -- guard still set, and every re-arm site is written `if not scheduled then`, so
    -- the whole recovery path became unreachable for the rest of the sweep. The
    -- sequence check is what keeps that early release safe: a stale timer must not
    -- free a guard a NEWER chain owns, or the single-chain property that stops N
    -- empty updates from draining the shared budget is lost.
    if crawl.recheckSeq == seq then crawl.recheckScheduled = false end
    if not scanInProgress or generation ~= scanGeneration then return end
    if crawl.parked or crawl.restartRequested then return end
    -- AN OPEN STEP-ASIDE WINDOW RE-ARMS THIS CHAIN; it does not end it. The guard
    -- above releases the single-chain latch before the staleness gate, so a bare
    -- return here left a crawl whose ONLY pending timer was this one with nothing
    -- pending at all — scanInProgress true, an empty timer queue, and /bbb scan
    -- answering "a scan is already running" until the auction house closed.
    --
    -- Only PauseScanForPlayerAction's window can reach this line, which is why
    -- re-arming here cannot double up on another recovery: a foreign park bumps the
    -- generation (the gate above owns it) and latches `parked` besides, and both of
    -- its successors arm a tick of their own. The pause bumps nothing and arms no
    -- tick, so this chain is the crawl's own and has to survive the window it is
    -- sitting out.
    local now = nowSeconds()
    if now < crawl.yieldUntil then
        schedulePagedPageRecheck(generation, math.max(0, crawl.yieldUntil - now))
        return
    end
    if scanWork then return end -- a populated update already began this page
    -- WHICH BUDGET A TURN SPENDS is decided by what the turn OBSERVES (#179), not by
    -- which caller armed the chain: one counter per wait, each bounded on its own. A
    -- frame still reading empty spends `emptyChecks`; one still holding the previous
    -- page, or a frame wider than a page, spends `frameWaitChecks`; a re-begun page
    -- whose probe stalled on an unresolved row spends `resolutionChecks`. Every turn
    -- used to spend `emptyChecks` whatever it saw, so a few empty polls ahead of a page
    -- with a slow row left the resolution wait that much shorter.
    local pageBudget = BBB.StoredBound(BBB.SCAN_MAX_PAGE_RECHECKS, 40)
    local numBatch, numTotal = auctionItemCounts("list")
    -- The RAW second return, before the defaulting below: `or numBatch` fabricates a
    -- total out of the batch size, and a fabricated total would forge a drift.
    recordListingTotal(crawl, numTotal)
    numBatch = numBatch or 0
    numTotal = numTotal or numBatch
    if numBatch > 0 then
        -- The SECOND door into the query round trip: this arm reaches beginPageWork
        -- with no frame check either, and crawl.parked is false throughout the trip,
        -- so a pending recheck consumed the stale frame exactly as the list-update
        -- handler did.
        --
        -- The width rule FIRST, ahead of all the frame-correlation machinery, because an
        -- oversized frame is a positive identification and none of that machinery applies
        -- to it: frameIsPreQuery would answer "not our answer yet" over a snapshot of a
        -- 50-row page and let the take door bank a whole-market download as this page.
        -- Refused on the same terms the event door refuses it — not consumed, framePage
        -- not advanced, responsePending left armed for the response watchdog, frameChecks
        -- not charged.
        --
        -- WHERE THE TWO DOORS DIFFER, and they have to. The event door can refuse and
        -- return bare because a pending recheck chain and the watchdog still own the next
        -- move. This door IS that chain, and the single-chain guard was already released
        -- at the top of this function, so returning bare would leave a crawl whose page
        -- was already answered — responsePending false, the probe-stall path through
        -- waitForAnotherListUpdate — with nothing scheduled at all: scanInProgress held
        -- until the auction house closed, the wedge recorded at the getAll watchdog's
        -- "any future early return that arms nothing leaves the watchdog live". So the
        -- refusal keeps polling for this page's real answer on the page-recheck budget,
        -- out of the frame-wait counter. Spending it here is safe in a way it is not at
        -- the event door: this is a TIMER, one hop per intervalSeconds, so a client
        -- sitting on an oversized frame cannot flood the budget — and when the budget
        -- does run out, the page really was never answered and the sweep settles as
        -- exactly that.
        if frameIsWiderThanAPage(crawl, numBatch) then
            crawl.frameWaitChecks = (crawl.frameWaitChecks or 0) + 1
            noteLateWholeMarketFrame(numBatch)
            if crawl.frameWaitChecks >= pageBudget then
                finishPagedSweep(false, false, true, nil, "page-unanswered")
            else
                schedulePagedPageRecheck(generation)
            end
            return
        end
        local repeatFrame = false
        if frameIsPreQuery(crawl) then
            -- ONE bounded window, whatever the frame's provenance was — see
            -- SCAN_FRAME_RECHECKS for the trade this budget accepts.
            crawl.frameChecks = (crawl.frameChecks or 0) + 1
            crawl.frameWaitChecks = (crawl.frameWaitChecks or 0) + 1
            if crawl.frameChecks >= frameRechecks() then
                -- The take is a decision about the ROWS, never evidence about the
                -- sweep: the guard was still contradicting this frame when the budget
                -- released it. Record it so sweptWholeListing refuses the wire label.
                crawl.frameTaken = true
                repeatFrame = frameIsBanked(crawl)
                -- CARRIED ON THE CRAWL, because the work table this decision is about
                -- to ride does not survive a readiness stall — see frameIsRetracted.
                if repeatFrame then
                    crawl.retractPage, crawl.retractFrame = crawl.page, crawl.preFrame
                end
                crawl.preFrame = nil
            elseif crawl.frameWaitChecks >= pageBudget then
                -- the page we asked for never replaced the frame
                finishPagedSweep(false, false, true, nil, "page-unanswered")
                return
            else
                schedulePagedPageRecheck(generation)
                return
            end
        else
            -- No live snapshot, so this is a REBEGIN rather than a first take: the
            -- readiness probe stalled on an unresolved row and dropped the work table
            -- the take door's decision was riding. Re-ask it from the crawl. A turn
            -- spent waiting on the client's item cache, which is what the resolution
            -- budget counts (a page that populated after an empty poll arrives here too,
            -- and spends one turn of it on its first begin).
            crawl.resolutionChecks = (crawl.resolutionChecks or 0) + 1
            repeatFrame = frameIsRetracted(crawl)
        end
        -- A frame we are RETRACTING is not this page's answer — it is still the last
        -- one's — so `framePage` must go on naming the page it really holds. Leaving it
        -- is what lets the compare recognise the second and later repeats of a cascade;
        -- advancing it would tell the next take the frame had moved on.
        if not repeatFrame then framePage = crawl.page end
        crawl.preFrame = nil
        -- This page IS answered, so the response watchdog no longer owns it. The
        -- refusal above deliberately leaves responsePending armed while it polls, and
        -- without clearing it here the watchdog's guard still matched an already-
        -- answered page and killed the sweep mid-extraction — a fragment out of a
        -- listing the crawl was in the middle of reading. Mirrors the list-update
        -- door, and must precede beginPageWork for the same reason it does there.
        crawl.responsePending = false
        -- FORCED once the resolution budget is spent: the probe stops waiting on rows
        -- the client has not resolved and the extract pass takes the ones it has.
        beginPageWork(numBatch,
            (crawl.resolutionChecks or 0)
                >= BBB.StoredBound(BBB.SCAN_MAX_RESOLUTION_RECHECKS, 40),
            repeatFrame)
        return
    end
    crawl.emptyChecks = (crawl.emptyChecks or 0) + 1
    -- The twin of OnPagedListUpdate's empty-batch terminal test, and it carries the
    -- same emptyListing guard for the same reason — see the comment there.
    local emptyListing = numTotal == 0 and (crawl.pagesSeen or 0) == 0
    -- Held apart from the spent recheck budget for the reason the twin states.
    local reachedEnd = emptyListing or (numTotal > 0 and crawl.seen >= numTotal)
    if reachedEnd or crawl.emptyChecks >= pageBudget then
        -- An empty auction house and a page past the end both mean we hold every
        -- advertised row; only the spent recheck budget is a give-up. A zero or
        -- unreadable total counts as the first of those only for a crawl holding
        -- nothing, and settles the sweep honestly — as a fragment rather than as an
        -- authoritative empty market. A page past the end IS the end, so this is a
        -- walk however the total drifted.
        finishPagedSweep(reachedEnd and sweptWholeListing(crawl),
            reachedEnd and walkedWholeListing(crawl),
            -- The empty-page give-up parks a cursor; the end of the listing has
            -- nothing to come back for. See the twin in finishScan.
            not reachedEnd, reachedEnd and takenFrameAlone(crawl),
            reachedEnd and "listing-end" or "empty-page")
        return
    end
    schedulePagedPageRecheck(generation)
end

-- Bounded automatic-start retry. If AUCTION_HOUSE_SHOW fired but the query
-- throttle was momentarily busy, the automatic start would drop the whole visit.
-- Re-attempt at the RAW SCAN_PAGE_INTERVAL (intervalSeconds, never
-- pageIntervalSeconds — a recovery chain the pace tier must not lengthen; pinned by
-- test_scan_pace) until the throttle frees or the attempt budget
-- (SCAN_MAX_START_RETRIES) is spent. The captured generation is the cancel token:
-- OnAuctionHouseClosed bumps scanGeneration unconditionally, so a close kills the
-- pending retry; a scan that starts (manual /bbb scan or a prior retry) also bumps
-- it and flips scanInProgress, so the retry stands down. Silent throughout.
scheduleStartRetry = function(generation, attempt, delay)
    scheduleGuarded(delay or intervalSeconds(), function()
        autoStartRetry(generation, attempt)
    end)
end

autoStartRetry = function(generation, attempt)
    -- A STALE timer (its generation no longer current — e.g. a fast close→reopen
    -- left the previous visit's retry queued) MUST return without touching the
    -- shared flags: it does not own the current chain, and clearing autoStartPending
    -- here would clobber the NEW visit's pending state and re-open the yield gap. So
    -- the generation guard runs FIRST, before any flag mutation.
    if generation ~= scanGeneration then return end -- AH closed, or a scan already started
    -- This timer is current, so it owns the retry chain. Clear the pending flag now;
    -- only the reschedule paths below re-arm it, so every give-up path (a scan won
    -- the slot, consent off, budget spent) leaves it false with no per-branch
    -- bookkeeping. Placed AFTER the generation guard (see above).
    autoStartPending = false
    if scanInProgress then return end               -- a scan won the slot; stand down
    if not BBB:ScanSweepAllowed() then return end
    -- Read like pagedTick's: this closure runs inside scheduleGuarded's pcall, whose
    -- answer to a raise is abandonScan — the visit silently lost, and OnScanStateChanged
    -- announcing the end of a sweep that never began — instead of just standing the
    -- retry down. A corrupt truthy scalar and an unreadable section both land as nil.
    local sc = BBB:ProfileTable("scanner")
    if not sc or not sc.enabled then return end
    -- ATTEMPTS, not list-update events: the start budget of its own since #179.
    local budget = BBB.StoredBound(BBB.SCAN_MAX_START_RETRIES, 40)
    -- A foreign query during the retry window armed a user-yield: the player owns the
    -- slot, so defer the retry's FIRST query past the window rather than racing the
    -- freed throttle. A yield-deferral spends one attempt from the SAME budget as a
    -- throttle-busy retry, so continued browsing can postpone the retry only up to
    -- SCAN_MAX_START_RETRIES times before it gives up — bounded, never indefinite.
    local now = nowSeconds()
    if now < autoStartRetryYieldUntil then
        if attempt >= budget then return end -- budget spent; give up
        autoStartPending = true
        scheduleStartRetry(generation, attempt + 1,
            math.max(autoStartRetryYieldUntil - now, intervalSeconds()))
        return
    end
    -- Route through the real start so getAll-vs-paged is re-evaluated at fire time.
    -- StartScan silently no-ops if the throttle is still busy (automatic path).
    BBB:StartScan(false)
    if scanInProgress then return end               -- started successfully
    if attempt >= budget then return end            -- budget spent; give up
    autoStartPending = true
    -- The LIVE generation, never the one this turn was called under. StartScan above
    -- legitimately advances it on the path that reaches here: its commit block bumps
    -- once, and a query that RAISES out of the client then bumps again through
    -- abandonScan, so on return the captured token is two behind. Re-arming with it
    -- scheduled a timer its own generation guard refuses on sight — and that guard
    -- deliberately returns WITHOUT clearing autoStartPending, because a stale timer must
    -- not clobber a newer visit's flags. The 40-attempt SCAN_MAX_START_RETRIES budget therefore
    -- collapsed to a single attempt, and autoStartPending latched true for the rest of
    -- the visit: every foreign query then took the classifier branch (a pcall'd
    -- debugstack over twelve frames) that the commit block's own comment says it retired.
    -- The sibling arming site in OnAuctionHouseShow already re-reads it live after the
    -- same call; the yield-deferral arm above runs BEFORE StartScan, where the guard at
    -- the top of this function still proves the two are equal.
    scheduleStartRetry(scanGeneration, attempt + 1)
end

-- Settle a download sweep whose refusal budget has run out over a frame this file has
-- POSITIVELY identified as not being its download: a frame no wider than one page,
-- after the retirement (OnAuctionListUpdate's page-bound arm).
--
-- SETTLES rather than handing the listing to a fresh crawl: the frame has been
-- identified as somebody else's, and a fresh crawl's bounded correlation guard would
-- consume it as page 0 after three re-reads — the filtered-search-as-a-market-snapshot
-- hazard these guards exist to prevent. Nothing the crawl had already read is lost by
-- refusing: it is on disk (see the retirement's commit in OnAuctionListUpdate).
local function settleRefusedDownload(stopReason)
    scanInProgress = false
    currentScanRegion = nil
    scanWork = nil
    getAllPreBatch, getAllPreTotal = nil, nil
    -- The download read nothing, but the retirement that preceded it stored the
    -- crawl's reading: the verdict is that capture where there was one. Where there was
    -- not, nothing was read by this sweep, and on the automatic path nothing is said
    -- either, so the zero-read record is its only account of itself.
    local handled, announced = settleOnRetiredCrawl(stopReason)
    if not handled then recordEmptyOutcome(stopReason) end
    -- The twin of the response watchdog's line, and for the reason stated beside it:
    -- our query was never answered. The auction house it describes is one the player
    -- can see is full.
    if scanIsManual and not announced then
        BBB:Print(BBB.LocaleLabel("SCANMSG_NO_ANSWER",
            "Scan finished: the auction house never answered; /bbb scan to retry."))
    end
    notifyScanState()
end

-- AUCTION_ITEM_LIST_UPDATE is a GLOBAL AH event with no correlation token to our
-- query, and a getAll download can fire it before every row is resolved
-- (GetAuctionItemInfo's 18th return, hasAllInfo). Route to the paged handler when
-- a crawl is active; otherwise run the getAll state machine below.
--
-- A crawl PARKED ON A DOWNLOAD is the exception, and the routing is what makes the
-- two lanes one state machine rather than two: the crawl still exists (it holds the
-- sprint's rows, its cursor, and the region every finish reads), but nothing arriving
-- in the frame belongs to it until it queries again, and what it is waiting for is a
-- whole-market answer the paged handler has no rules for. So the download's rules
-- own the event for the length of the wait, and the crawl's own presence is what the
-- rules below read to know they are inside one.
function BBB:OnAuctionListUpdate()
    -- COUNTED FIRST, ahead of every gate below, because the question it answers is
    -- "did the client deliver this event to us at all" and not "was it useful". A
    -- counter incremented only on the events we could act on would be blind to exactly
    -- the state the contention check exists to name. Monotonic and never reset; the
    -- readers take differences (see listUpdatesSeen).
    listUpdatesSeen = listUpdatesSeen + 1
    if not scanInProgress then return end
    if pagedCrawl and not pagedCrawl.awaitingDownload then
        return self:OnPagedListUpdate()
    end
    if scanWork then
        if scanWork.force then
            -- Once the bounded readiness budget is spent, another global event
            -- proves even the fallback traversal has no stable list generation.
            -- Stop instead of either restarting forever or combining live rows
            -- from two lists. The explicit command can safely begin a fresh scan.
            scanGeneration = scanGeneration + 1
            scanInProgress = false
            currentScanRegion = nil
            scanWork = nil
            readinessResume = nil
            getAllRecheckScheduled = false
            -- Nothing of the abandoned traversal survives, so the sweep ends with
            -- the retirement's capture where there was one and the zero-read verdict
            -- where there was not. Without a verdict the panel falls back to its
            -- pre-scan idle sentence over a sweep the player watched start.
            local handled, announced = settleOnRetiredCrawl("list-changed-late")
            if not handled then recordEmptyOutcome("list-changed-late") end
            -- Automatic scans give up silently; only /bbb scan surfaces the
            -- actionable retry hint (its copy refers to the manual command).
            if scanIsManual and not announced then
                self:Print(BBB.LocaleLabel("SCANMSG_LIST_CHANGED_LATE",
                    "Auction list changed while finalizing, so nothing was saved. /bbb scan to retry."))
            end
            notifyScanState()
            return
        end
        -- The event is global and carries no snapshot token. If it arrives between
        -- worker turns, the indexed list may already have changed underneath the
        -- traversal. Invalidate every scheduled turn and restart from row 1 so a
        -- single export can never mix rows from two list generations.
        scanGeneration = scanGeneration + 1
        -- Keep the row TABLES the abandoned traversal filled so the restart writes
        -- through them instead of orphaning ~144 bytes per row (a 40,000-row sweep
        -- discards ~5.5 MB here, and the readiness budget permits this up to
        -- SCAN_MAX_EVENTS times in one visit). Only the containers survive: every
        -- value is re-read from the frame.
        getAllRowPool = scanWork.rows
        scanWork = nil
        -- A cursor recorded under the OLD generation cannot speak for the listing the
        -- client just rebuilt, and a chain armed under it is dead and will not free
        -- its own guard.
        readinessResume = nil
        getAllRecheckScheduled = false
    end

    local numBatch, numTotal = auctionItemCounts("list")
    -- The RAW second return, before the defaulting below — the same distinction the
    -- paged path keeps (recordListingTotal). Only the progress read model reads it,
    -- and that one may not fabricate a total: nil here means the client published
    -- none, and a readout says so rather than showing a percentage of numBatch.
    local readableTotal = tonumber(numTotal)
    numBatch = numBatch or 0
    numTotal = numTotal or numBatch

    -- The crawl this download was bid FROM, or nil for a download that owns the sweep
    -- outright (i.e. every list-update after the crawl has been retired below). Read
    -- once: three of the rules under it differ inside a wait, and every one of those
    -- differences is a place where a budget must NOT end the visit.
    local awaiting = pagedCrawl and pagedCrawl.awaitingDownload
    if awaiting then
        -- The client answered SOMETHING, which is what tells "the frame never changed"
        -- apart from "nothing came back at all" when the wait runs out.
        awaiting.sawFrame = true
        local record = visitLog()
        if record and not record.getAllFirstEventAt then
            record.getAllFirstEventAt = BBB:ServerNow()
        end
    end

    if getAllPreBatch and numBatch == getAllPreBatch and numTotal == getAllPreTotal then
        -- The browse frame reads exactly as it did the instant we asked, so this
        -- update is not our download — it is the player's own (possibly filtered)
        -- browse, still sitting in the shared listing frame, and the client re-fires
        -- this event for status changes and late item resolution. Consuming it would
        -- write a filtered search out as a full-market getAll snapshot. Waiting
        -- costs one watchdog interval; the snapshot is dropped as soon as any frame
        -- differs, so a real download is delayed at most once.
        --
        -- Charged to the REFUSAL budget and not to the readiness one, ABOVE which
        -- this return sits deliberately: see getAllFrameChecks. The download that
        -- follows these refusals arrives with its re-read budget unspent.
        getAllFrameChecks = getAllFrameChecks + 1
        -- ONLY EVER INSIDE A WAIT. The snapshot is armed by the bid alone, which parks
        -- the crawl on the download, and it is cleared by every way that wait ends —
        -- abandonDownloadWait, unparkCrawlAfterDownload, abandonScan, and the landing
        -- itself further down this handler — so this arm cannot run once the crawl has
        -- been retired.
        -- A settle that used to follow for the no-wait case ("frame-never-moved") was
        -- unreachable for exactly that reason and is gone.
        --
        -- Inside the wait the budget records and never settles. It counts re-reads,
        -- and a re-read costs a visit that is holding six hundred rows nothing at all —
        -- while ending the visit on it would be the old failure exactly: a sweep
        -- settled by an arithmetic bound rather than by the clock the download
        -- actually needs. SCAN_GETALL_WAIT is the bound here, and it is the only one.
        --
        -- AND IT ARMS THE POLL, like the (0, 0) arm and the page-bound arm below.
        -- Nothing is armed at the bid, so on a client whose browse frame keeps the
        -- previous page across a query — rather than blanking to (0, 0) — this is the
        -- FIRST arm the wait takes, and without the chain the wait would then run on
        -- the 180 s watchdog alone. A client that fills the frame without firing
        -- another AUCTION_ITEM_LIST_UPDATE (the exact behaviour
        -- scheduleGetAllReadinessRecheck exists for) would then have its landed
        -- download go unnoticed, and the crawl's first page query at the unpark would
        -- overwrite it.
        scheduleGetAllReadinessRecheck(scanGeneration)
        return
    end
    -- THE HARD INVARIANT, and the one rule in this file that market-data integrity
    -- rests on directly: a frame no wider than ONE PAGE is never the whole-market
    -- download, whatever budget has run out over it.
    --
    -- The frame the crawl is parked over holds its own last sprint page, and the
    -- client re-fires this global event for status changes and late item resolution.
    -- Past the correlation guard above (which only catches a frame that has not moved
    -- AT ALL) such a re-fire reaches the readiness budget, and the readiness budget's
    -- terminal behaviour is to FORCE the traversal through whatever the frame holds.
    -- That path would have exported fifty listings as this realm's entire market,
    -- stamped scanType "getAll" — over the six hundred rows the crawl had already
    -- read, on a realm advertising a hundred thousand. A legacy page holds
    -- NUM_AUCTION_ITEMS_PER_PAGE rows and nothing can make it hold more, so this is a
    -- positive identification rather than an ambiguity, and there is no budget under
    -- which taking it becomes correct.
    --
    -- KEEP WAITING rather than settle: the frame says nothing about the download, and
    -- the time bound already owns the give-up.
    --
    -- SCOPED BY THE PROPERTY IT PROTECTS rather than by `awaiting`. Those were the same
    -- condition only while every download was consumed from inside a wait. Since the
    -- retirement the wait's owner is destroyed at the identification and the traversal
    -- that follows keeps consuming frames with the guard scoped out from under it — an
    -- integrity invariant switched off by the lifecycle of an object it never had
    -- anything to do with.
    --
    -- The property is "this sweep has read a page and therefore KNOWS the market is
    -- wider than one", which is exactly what a measured `lastPageBatchSeen` says: only a
    -- crawl that banked a page sets it, and a crawl only bids for a download over a
    -- listing its sprint could not finish. A sweep that has banked no page is left
    -- exempt, deliberately and unchanged — a standalone download over a realm holding
    -- thirty listings IS a page-wide frame, and refusing it would refuse the whole
    -- market of every small realm. Likewise a single-page `partial` sweep, where the
    -- page is the sweep.
    --
    -- The bound is what a page can HOLD — the client's own page size, or the widest
    -- page this SWEEP has actually been handed, whichever is larger. The second half is
    -- the same measured evidence OnPagedListUpdate's oversized-frame guard uses one
    -- function away, and for the same reason: `pageRowLimit()` falls back to a
    -- hard-coded 50 on a client that publishes no NUM_AUCTION_ITEMS_PER_PAGE, so a
    -- client delivering 60-row pages would have a re-fire of its own last page read as
    -- a whole-market download. It is read from the crawl while there is one and from
    -- the module-local that outlives it afterwards (see lastPageBatchSeen), so the
    -- measurement survives exactly as long as the rule that needs it.
    if numBatch > 0
        and (awaiting or (currentScanType == "getAll" and lastPageBatchSeen))
        and numBatch <= math.max((pagedCrawl and pagedCrawl.pageBatchSeen) or 0,
            lastPageBatchSeen or 0, pageRowLimit())
    then
        if awaiting then
            scheduleGetAllReadinessRecheck(scanGeneration)
            return
        end
        -- OUTSIDE A WAIT the same refusal needs a bound of its own, and it is the one
        -- the correlation refusal above already uses. SCAN_GETALL_WAIT owns the give-up
        -- inside a wait; after the retirement there is no wait, and the response
        -- watchdog cannot own it either — it stands down whenever a readiness chain is
        -- armed, precisely so a bounded recovery is not cut off. An arm that re-arms
        -- forever would therefore disarm the only give-up the sweep has left and hold
        -- `scanInProgress` until the auction house closed, which is the wedge that
        -- watchdog's own comment warns any future early return about.
        getAllFrameChecks = getAllFrameChecks + 1
        if getAllFrameChecks < scanMaxEvents() then
            scheduleGetAllReadinessRecheck(scanGeneration)
        else
            settleRefusedDownload("page-wide-frame")
        end
        return
    end
    -- Past the correlation guard, so this frame is one of OURS and the readiness
    -- budget it spends is measuring what its own comment says it measures: how long
    -- to wait for the client to resolve the rows of a download that has arrived.
    --
    -- NOT SPENT INSIDE A WAIT over an empty frame. The budget measures ROW RESOLUTION
    -- — how long the client takes to fill in a download it has already delivered — and
    -- there is nothing to resolve until one lands. Spending it against a (0, 0) frame
    -- is measuring the server's latency with a counter of re-reads, which is what
    -- capped the old wait at roughly eighty seconds on a realm that needed minutes.
    if not (awaiting and numBatch == 0) then
        scanEventCount = scanEventCount + 1
    end

    -- getAll completes when the whole set is present (numBatch >= numTotal); a
    -- partial scan completes on its single page. The hasAllInfo readiness probe
    -- itself runs through the chunked worker below, never as one long frame.
    if awaiting and numBatch == 0 then
        -- The download has not landed. Poll for it on the readiness chain — which is
        -- the only thing that notices a frame the client fills without firing another
        -- event — and let SCAN_GETALL_WAIT decide when the wait is over.
        scheduleGetAllReadinessRecheck(scanGeneration)
        return
    end
    if awaiting then
        -- THE DOWNLOAD. It is wider than a page, it is not the frame we asked over,
        -- and the sweep is a whole-market download from here.
        --
        -- PARKED, THEN RETIRED, and the order is the whole of it.
        --
        -- RETIRED because the crawl's rows are a strict subset of what this frame
        -- holds, and leaving it alive would leave a second finisher able to store that
        -- subset over the download afterwards — the auction house closing
        -- mid-traversal is the obvious way, and a six-hundred-row fragment replacing a
        -- forty-thousand-row market is exactly the shape of damage this lane must not
        -- be able to do.
        --
        -- PARKED FIRST because retiring is a statement about the EXPORT, not about the
        -- reading. A traversal can still die after this line — the player searches and
        -- OnForeignAuctionQuery discards it, a scheduled turn raises — and a visit
        -- that had banked six hundred rows would then end holding none of them, which
        -- is the failure this whole change exists to remove, reintroduced two seconds
        -- later. The checkpoint carries the rows as well as the cursor
        -- (saveResumePoint), so what the crawl read survives its own retirement and
        -- the next entry point picks it up.
        --
        -- Nothing about the hazard above reopens, because the two rules that close it
        -- already exist and are unchanged: finishGetAllScan drops this cursor the
        -- moment a download STORES a complete export for the key, and StoreExport's
        -- keep-better guard refuses a later smaller fragment against a stored bigger
        -- download for SCAN_KEEP_BETTER_SECONDS. A cursor is a way back, never a
        -- second writer.
        -- RECORDED, because saveResumePoint fails closed on five conditions (no
        -- server clock, unresolvable identity, a Neutral faction, a missing consent
        -- generation, a crawl already at the row cap) and the very next line destroys
        -- the crawl. Without this a silent refusal is invisible: the record says
        -- `landed`, and if the traversal then dies the visit ends holding nothing —
        -- which is the failure the park exists to remove, unobservable in the field
        -- file that exists to observe it.
        --
        -- COMMITTED FIRST, and this is the half the park cannot cover. A checkpoint is
        -- a HANDOFF, not a write: `resumePoint` lives in memory for the rest of the
        -- session, so everything that ends a session takes the sprint's rows with it —
        -- including the /reload this addon's own capture text asks the player for. And
        -- an auction house closed during the traversal below settles nothing either,
        -- because OnAuctionHouseClosed's crawl arm is guarded on the object the next
        -- line destroys. Measured on the harness (TBC, 4,000 listings, the download
        -- landed and the player closed the window mid-traversal): the visit wrote
        -- NOTHING at all to disk — not the download, and not the six hundred rows the
        -- sprint exists to guarantee. The exposure window is the whole traversal, which
        -- is ~5 s at the shipped pace and ~40 s at `background`, arriving exactly when
        -- a player who has been watching a 30-180 s wait gives up on it.
        --
        -- SAFE AGAINST THE DOWNLOAD IT PRECEDES, by the two rules that already govern
        -- this key rather than by a new one. The traversal's own write is the larger
        -- observation, so StoreExport's keep-better guard does not refuse it and it
        -- replaces this fragment on the same key. And a traversal that ends up SMALLER
        -- than the sprint — a frame the readiness budget forced through with most of
        -- its rows unresolved — is precisely the slice that guard exists to hold off,
        -- so the fragment outliving it is the right answer rather than an accident.
        --
        -- Labelled as the fragment it is: never `complete`, never `walked`, and
        -- RESUMABLE, because the very next line parks the cursor that is the way back
        -- to the rest of the listing.
        --
        -- SILENT — no reportStoreOutcome, no `lastOutcome`. The sweep is still running
        -- (the download owns it two lines down), and a verdict beside a running sweep
        -- is the one thing GetLastScanOutcome's contract forbids.
        --
        -- The same `bankedThisVisit` test finishPagedSweep makes, for the same reason:
        -- a crawl that banked no page of its own would re-date its predecessor's rows
        -- with a fresh scannedAt. It cannot be false here — the bid is made from
        -- finishScan's advance, which has just banked a page — so this is the rule
        -- being stated where it applies rather than a branch the file needs.
        local committed, why = false, nil
        if #pagedCrawl.rows > 0
            and (pagedCrawl.pagesSeen or 0) > (pagedCrawl.resumedPagesSeen or 0)
        then
            committed, why = BBB:StoreExport(pagedCrawl.rows, pagedCrawl.region, {
                pagesSeen = pagedCrawl.pagesSeen,
                listingsTotal = pagedCrawl.listingsTotal,
                complete = false,
                walked = false,
                stopReason = "superseded-by-download",
                resumable = true,
                seen = pagedCrawl.seen or 0,
                priceSummary = pagedCrawl.priceMap,
            })
            -- The keep-better guard can REFUSE this fragment (a larger, still-fresh
            -- export already holds the key), and a record showing only
            -- `parkedAtRetirement` said nothing about whether the sprint's rows
            -- reached disk — the same blind spot the park note below was added for.
            -- Absent when the branch never ran: no fragment, nothing to commit.
            -- The retirement fragment is a real write when it lands, so it prices
            -- the realm exactly like any other — and is refused here by the same
            -- keep-better guard that refuses it on disk.
            adoptScanPrices(pagedCrawl, committed)
            noteVisit("retirementStored", committed and true or false)
            if not committed then
                noteVisit("retirementRefusedWhy", why)
            end
        end
        local parked = saveResumePoint(pagedCrawl) and true or false
        noteVisit("parkedAtRetirement", parked)
        -- What the traversal's own endings have to report if it stores nothing of its
        -- own (settleOnRetiredCrawl). Counted the way finishPagedSweep counts its
        -- verdict: the export the crawl carries, and this visit's share of it.
        retiredCrawl = {
            stored = committed and true or false,
            reason = (not committed) and why or nil,
            rows = #pagedCrawl.rows,
            banked = math.max(0, #pagedCrawl.rows - (pagedCrawl.resumedRows or 0)),
            seen = math.max(0, (pagedCrawl.seen or 0) - (pagedCrawl.resumedSeen or 0)),
            pages = pagedCrawl.pagesSeen or 0,
            parked = parked,
            uniqueCount = pagedCrawl.uniqueCount,
            priceMap = pagedCrawl.priceMap,
        }
        pagedCrawl = nil
        awaiting = nil
        currentScanType = "getAll"
        -- THE CAPTURE WINDOW RE-OPENS HERE, beside the label it belongs to. What goes
        -- on the wire from this point is ONE FRAME, read at this instant; the crawl
        -- whose window scanStartedAt still held is retired two lines up and its rows
        -- were committed under their own envelope. Leaving the old stamp claimed a
        -- window as wide as the sweep that bid — 120 s measured over a single frame,
        -- and on a RESUMED crawl (restoreResumePoint carries the stamp back to the
        -- checkpoint's original window, deliberately) up to SCAN_RESUME_MAX_SPAN plus
        -- the download wait, ~33 minutes.
        --
        -- It is wrong in both directions, which is why it is worth the two lines. The
        -- desktop bounds an export against the consent floor BY scanStartedAt, so a
        -- revoke-then-regrant during the crawl silently rejected a whole-market
        -- observation read after the regrant; and the ingest service buckets by the
        -- same field, so the one genuinely coherent snapshot a visit can produce was
        -- filed as a stitch half an hour old.
        --
        -- A NIL CLOCK KEEPS THE PREVIOUS VALUE rather than writing nil. That is the
        -- documented degradation everywhere else this stamp is read — StoreExport
        -- omits the field when it cannot be read — and the crawl's own start is a
        -- closer answer than no window at all.
        local downloadReadAt = BBB:ServerNow()
        if downloadReadAt then scanStartedAt = downloadReadAt end
        noteVisit("getAllOutcome", "landed")
        noteVisit("getAllLandedAt", BBB:ServerNow())
        -- The wait ended here too, and it is stamped on every exit rather than only on
        -- the ones that failed: `getAllEndedAt - getAllIssuedAt` is how long this realm
        -- actually took to answer, which is the number the whole record exists to
        -- produce and the one nothing measured before.
        noteVisit("getAllEndedAt", BBB:ServerNow())
        noteVisit("getAllBatch", numBatch)
        noteVisit("getAllTotal", readableTotal)
        notifyScanState()
    end
    -- TWO QUESTIONS, and they shared one boolean until 2026-08-19.
    --
    -- The first is "is this frame FINISHED FILLING?", and it decides whether to
    -- re-read on the readiness chain and whether the traversal opens with the probe
    -- pass. It is asked of the defaulted `numTotal` deliberately: on a client that
    -- publishes no total the batch is all there is to compare against, and answering
    -- "not ready" there would spend the whole readiness budget on a frame that will
    -- never satisfy it and then FORCE — skipping the probe pass and extracting the
    -- unresolved rows it exists to wait for. Worse data for a client that is merely
    -- quiet about its total.
    --
    -- THE `currentScanType ~= "getAll"` DISJUNCT IS GONE from it. It made this
    -- unconditionally true for a non-getAll sweep, and it has been unreachable since
    -- the pre-0.16 getAll-first era: the only site that builds a non-paged scanWork is
    -- this function's own, reached either inside a download wait or after the
    -- retirement, both of which have already stamped "getAll". The download lane is
    -- now the ONLY non-paged traversal, so the disjunct could only ever have fired for
    -- some future entry point — which would have inherited "the frame is finished"
    -- whatever the frame held.
    local frameHoldsAdvertisedSet = numBatch >= numTotal
    -- The second is "may this export CLAIM the whole market?", and it is the one the
    -- wire reads. It requires a READABLE total: measuring against the defaulted one
    -- made the claim vacuously true over an arbitrary frame, which is the same
    -- fabrication the paged lane refuses in exactly these words (pagedPageRecheck:
    -- "`or numBatch` fabricates a total out of the batch size, and a fabricated total
    -- would forge a drift"; recordListingTotal: "a nil total is UNREADABLE, not
    -- zero"). A quiet client is walked exactly as before and simply does not get to
    -- certify what it walked.
    local complete = readableTotal ~= nil and numBatch >= readableTotal
    local force = scanEventCount >= scanMaxEvents()
    -- This frame differs from the one the player left behind, so it is ours.
    getAllPreBatch, getAllPreTotal = nil, nil
    framePage = nil -- a getAll fills the frame with the whole listing, not a page
    -- Both arms below hand the visit back to the client with NOTHING pending: they
    -- are the two "not ready yet" answers, and the only recovery they used to have
    -- was an AUCTION_ITEM_LIST_UPDATE the client does not owe us. The response
    -- watchdog cannot cover them either — it is disarmed by the bounded chain, which
    -- is precisely what has to be armed here. Re-read on that chain instead: it
    -- spends the same SCAN_MAX_EVENTS readiness budget and, once spent, forces the
    -- traversal through with whatever resolved. On a realm above the ~42,554-item
    -- getAll batch cap the frame reports numBatch < numTotal FOREVER, so this arm is
    -- the difference between exporting 40,000 rows and exporting nothing all visit.
    if numBatch == 0 and not force then
        -- early list-update notifications can precede the populated batch
        scheduleGetAllReadinessRecheck(scanGeneration)
        return
    end
    if not frameHoldsAdvertisedSet and not force then
        -- not ready; re-read on the bounded budget rather than waiting on an event
        scheduleGetAllReadinessRecheck(scanGeneration)
        return
    end
    -- Resume the readiness probe where it stalled, but ONLY when this call is our own
    -- bounded re-read of a frame whose shape has not moved. A real list-update means
    -- the client rebuilt the listing under us.
    local probeFrom = 1
    local resume = readinessResume
    if resume and inReadinessRecheck and resume.generation == scanGeneration
        and resume.numBatch == numBatch and resume.numTotal == numTotal then
        probeFrom = math.min(math.max(resume.resumeAt, 1), numBatch)
    end
    readinessResume = nil
    scanWork = {
        generation = scanGeneration,
        region = currentScanRegion,
        -- The READINESS question, not the wire one: a frame still filling has no
        -- business being probed row by row, and a quiet client's frame is as finished
        -- as it is going to get.
        phase = (frameHoldsAdvertisedSet and numBatch > 0) and "probe" or "extract",
        index = (frameHoldsAdvertisedSet and numBatch > 0) and probeFrom or 1,
        numBatch = numBatch,
        -- The total the client advertised, DEFAULTED to the batch. Kept because the
        -- readiness re-read correlates on it (readinessResume above) — never read for
        -- the envelope, which takes `listingsTotal` below.
        numTotal = numTotal,
        -- Its READABLE twin, nil when the client published no total at all. The
        -- crawl keeps the same field under the same name and the same rule, so
        -- GetScanProgress reads one field for both sweep kinds.
        listingsTotal = readableTotal,
        -- Whether the whole advertised set was present in this frame. `force` means
        -- the readiness budget ran out and unresolved rows will be skipped, so a
        -- forced traversal is a slice however complete the frame looked.
        complete = complete,
        force = force,
        rows = {},
    }
    scheduleScanWork(scanGeneration)
end

-- Per-page handler for the paged crawl. Each list-update corresponds to the page
-- we just queried; set up the chunked worker for it, accumulate on finish, and
-- advance. A foreign query (yield/restart) is honoured by ignoring stale updates.
function BBB:OnPagedListUpdate()
    local crawl = pagedCrawl
    if not crawl then return end
    if crawl.parked or crawl.restartRequested or nowSeconds() < crawl.yieldUntil then
        return -- stepping aside for the player; the resume tick re-queries our page
    end
    -- Not a page's answer but the late whole-market download: frameIsWiderThanAPage
    -- owns the rule, the bound and the reasoning, for this door and for the recheck
    -- timer alike.
    --
    -- REFUSED, never consumed and never settled, and nothing is spent: responsePending
    -- stays armed, so the page the crawl is waiting on is still owned by the response
    -- watchdog and the sweep settles on that budget if the real answer never comes; if
    -- no query is outstanding, pagedTick's next one is untouched. Deliberately NOT
    -- charged to frameChecks either — that budget bounds a PRE-ANSWER AMBIGUITY, a
    -- frame this code cannot tell from the one already there, and past it the crawl
    -- TAKES the frame rather than refusing forever. This is the opposite fact: a
    -- positive identification, where taking the frame is precisely the harm. It cannot
    -- wedge the sweep, because a crawl advances on TIMERS and never on this event —
    -- the watchdog or the tick always owns the next move — so a client re-firing an
    -- oversized frame costs one frame read apiece and nothing else.
    --
    -- Leaving a pending recheck chain armed is part of that "disarms nothing", and is
    -- exactly why the timer door has to carry the guard too: this refusal hands it the
    -- same frame, ~intervalSeconds() later.
    if not scanWork then
        local batch = auctionItemCounts("list")
        if frameIsWiderThanAPage(crawl, batch) then
            noteLateWholeMarketFrame(batch)
            return
        end
    end
    -- This update is ours: the page query we issued has been answered, so the browse
    -- frame now holds THIS page and the response watchdog stands down.
    local repeatFrame = false
    if frameIsPreQuery(crawl) then
        -- Not our answer (yet). Leave responsePending armed — the watchdog still owns
        -- this page — and poll on the SAME bounded chain an early empty update uses.
        -- ONE bounded window, whatever the frame's provenance was: see
        -- SCAN_FRAME_RECHECKS for why refusing a KNOWN different page forever is worse
        -- than the duplicate it was avoiding.
        crawl.frameChecks = (crawl.frameChecks or 0) + 1
        if crawl.frameChecks >= frameRechecks() then
            -- The twin of the recheck door's take, and it carries the same reservation:
            -- the rows are consumed, the wire label is not earned. See sweptWholeListing.
            crawl.frameTaken = true
            repeatFrame = frameIsBanked(crawl)
            if repeatFrame then
                crawl.retractPage, crawl.retractFrame = crawl.page, crawl.preFrame
            end
            crawl.preFrame = nil
        else
            crawl.pageEvents = (crawl.pageEvents or 0) + 1
            if crawl.pageEvents >= scanMaxEvents() then
                finishPagedSweep(false, false, true, nil, "page-unanswered")
            elseif not crawl.recheckScheduled then
                schedulePagedPageRecheck(scanGeneration)
            end
            return
        end
    else
        -- The twin of the recheck door's rebegin arm: a real list-update can arrive
        -- while scanWork is nil for the same reason a timer can, and reaches
        -- beginPageWork one door earlier. See frameIsRetracted.
        repeatFrame = frameIsRetracted(crawl)
    end
    crawl.responsePending = false
    if scanWork then
        -- A fresh list-update arrived mid-traversal: the listing shifted beneath us,
        -- so the page under extraction is untrustworthy. Re-read the CURRENT page
        -- rather than the whole sweep: the pages already accumulated are no more
        -- stale here than they are on the foreign-query path, which for the strictly
        -- STRONGER signal (the player actually re-queried the frame) deliberately
        -- keeps them. Discarding them unconditionally let a single uncorrelated
        -- status update throw away a whole realm's crawl, and on a busy auction
        -- house could livelock the sweep at page 0.
        --
        -- BOUNDED, which it was not. Nothing here spent a budget: pagedTick resets
        -- the per-page budgets after every query that goes out, the restart
        -- counter needs pagesSeen == 0 (which a crawl past its first page never has
        -- again), the response watchdog stands down each time the re-read is
        -- consumed, and the yield budget counts only FOREIGN queries — these are
        -- ours. Demonstrated at 3000 interrupts and 1001 queries with one page banked
        -- and the sweep still running. It is pre-existing, but the pacing tiers widen
        -- the window an interrupting update has to land in from a single ~16 ms turn
        -- to a per-page extraction of ~1.75 s at `background` and the governor's
        -- floor — reached precisely on the machines that are slow at everything — so
        -- the change that widened it is the change that owes it a bound.
        --
        -- midPageChecks is that bound, spending the same frameRechecks() budget the
        -- pre-answer refusals do but out of a counter of its OWN. Sharing frameChecks
        -- was tried and is wrong: the wait for a page's answer and the reading of that
        -- answer are consecutive halves of one round trip, so on one shared budget of
        -- three, two pre-answer refusals leave a SINGLE interruption enough to settle
        -- the sweep and export a page read halfway. Each half gets the whole budget
        -- because each is measuring a different failure — a server that will not answer
        -- versus a listing that will not hold still — and neither is evidence for the
        -- other. Reset where a page is genuinely new to the crawl (finishScan's advance
        -- and pagedTick's restart), never on the re-query this bounds, because a
        -- counter the retry itself zeroes bounds nothing.
        --
        -- At the budget the sweep settles with everything banked so far, which is what
        -- every other per-page give-up in this file does — and RESUMABLE, which none of
        -- the others are. The contract withholds a checkpoint from a give-up that would
        -- recur on the way back in (the response timeout, the empty-page budget, the
        -- refused-query budget, the row cap); this one is uncorrelated client noise on
        -- a busy auction house — a status change, a late item resolve — against a page
        -- nothing has said is unreadable. On a 40,000-row realm dropping the cursor
        -- here would mean re-reading from page 0 on exactly the busy houses and slow
        -- machines this bound was added for.
        --
        -- At the SHIPPED budget of 3 this is only ever reached past the first banked
        -- page: below it every interruption requests a restart instead, which zeroes
        -- this counter, and SCAN_MAX_RESTARTS settles those. A budget of 1 does reach
        -- it with nothing banked, and needs no special case — saveResumePoint refuses a
        -- checkpoint with no rows and no pages walked, so the resumable finish degrades
        -- to exactly the unresumable one there rather than parking an empty cursor.
        crawl.midPageChecks = (crawl.midPageChecks or 0) + 1
        if crawl.midPageChecks >= frameRechecks() then
            scanGeneration = scanGeneration + 1
            scanWork = nil
            -- this page can never be read without interruption
            finishPagedSweep(false, false, true, nil, "frame-taken")
            return
        end
        scanGeneration = scanGeneration + 1
        scanWork = nil
        -- Pages walked, not rows exported — see the twin decision in
        -- OnForeignAuctionQuery for why a crawl can be six pages deep with an empty
        -- export and must still resume rather than restart.
        crawl.restartRequested = (crawl.pagesSeen or 0) == 0
        -- Nothing is ours until that re-query goes out.
        crawl.parked = true
        releasePageRecheck(crawl)
        schedulePagedTick(scanGeneration, 0)
        return
    end
    crawl.pageEvents = (crawl.pageEvents or 0) + 1
    local force = crawl.pageEvents >= scanMaxEvents()

    local numBatch, numTotal = auctionItemCounts("list")
    -- The RAW second return, before the defaulting below (see pagedPageRecheck).
    recordListingTotal(crawl, numTotal)
    numBatch = numBatch or 0
    numTotal = numTotal or numBatch

    if numBatch == 0 then
        -- An empty batch is terminal ONLY when (a) the AH is empty, (b) we already
        -- hold every advertised row (a page past the end, including a listing that
        -- shrank), or (c) the per-page event budget is spent. Mid-crawl
        -- (0 < seen < numTotal) an empty batch is almost always an early
        -- AUCTION_ITEM_LIST_UPDATE preceding the populated batch — finishing here
        -- would TRUNCATE the export. Re-read the page on a bounded timer instead:
        -- a genuinely empty page may emit only this one update, so waiting for
        -- another event alone could hang.
        --
        -- (a) is available ONLY to a crawl that has banked nothing, and that is the
        -- whole of the difference between an empty market and a browse frame nobody
        -- has answered yet. On a live client the frame reads (0, 0) from the moment
        -- the query goes out until the server replies — the harness's own standing
        -- divergence is that it keeps the frame populated — and `numTotal == 0` was
        -- the FIRST disjunct here, so an early AUCTION_ITEM_LIST_UPDATE at the start
        -- of a visit settled the sweep as "the listing ended". That was harmless
        -- while a visit-start crawl always held zero rows. The resume made it
        -- destructive: measured, it re-dated three rows read minutes earlier with a
        -- fresh scannedAt, rewrote listingsTotal from 20 to 0 beside them, and
        -- dropped the cursor, so the very feature meant to save the realm's crawl
        -- sent the next visit back to page 0.
        --
        -- Note `crawl.seen >= numTotal` could not have told the two apart either: it
        -- is vacuously true for numTotal 0. Pages banked is the discriminator, and
        -- the emptyChecks/pageEvents budgets still bound what happens instead — a
        -- market that really did empty mid-crawl settles here through `force` a few
        -- re-reads later, which is the give-up that case has always been.
        local emptyListing = numTotal == 0 and (crawl.pagesSeen or 0) == 0
        -- (a) and (b) — the two ways this branch reaches the END of the listing —
        -- named apart from (c), so the labels below can be conjoined with them.
        local reachedEnd = emptyListing or (numTotal > 0 and crawl.seen >= numTotal)
        if reachedEnd or force then
            -- Complete on (a) and (b); `force` alone is the per-page budget running
            -- out, which is a give-up. A frame that reads 0/0 to a crawl holding
            -- nothing settles the sweep exactly as it always did — honestly, as the
            -- fragment it is rather than as an authoritative empty market that may
            -- evict a fresh full scan. (b) is a walk of the listing even when the
            -- total drifted getting there; `force` is not.
            --
            -- Which is why all three predicates are CONJOINED with reachedEnd rather
            -- than computed on their own: a give-up may not borrow a success label,
            -- or the shorter keep-better window, from a predicate that happens to
            -- answer true — and with listingsTotal 0 and an empty row array the label
            -- pair does exactly that whenever no hole flag is set (reachedListingEnd's
            -- total == 0 case reaches walkedWholeListing, then sweptWholeListing's own).
            -- A hole flag makes them answer false one line earlier instead, which
            -- changes which wrong answer the conjunction is guarding against, not
            -- whether it is needed.
            -- Nothing renders that today — finishPagedSweep gates StoreExport on
            -- `#crawl.rows > 0`, and ScanOutcomeText answers the 0-row sentence
            -- before it consults `complete` — so the branch was resting on an
            -- invariant held two functions away, by accident, on both sinks. Every
            -- other give-up in this file passes the label literally.
            finishPagedSweep(reachedEnd and sweptWholeListing(crawl),
                reachedEnd and walkedWholeListing(crawl),
                -- The empty-page give-up parks a cursor; the end of the listing has
                -- nothing to come back for. See the twin in finishScan.
                not reachedEnd, reachedEnd and takenFrameAlone(crawl),
                reachedEnd and "listing-end" or "empty-page")
        elseif not crawl.recheckScheduled then
            -- Single-chain: only arm a recheck if one is not already pending, so a
            -- burst of empty updates spawns ONE chain, not one per update.
            schedulePagedPageRecheck(scanGeneration)
        end
        return
    end

    -- The twin of the recheck door's rule: a retracted frame still holds the page it
    -- always held, and `framePage` must keep saying so.
    if not repeatFrame then framePage = crawl.page end
    crawl.preFrame = nil
    beginPageWork(numBatch, force, repeatFrame)
end

-- Write a protocol-shaped export, keyed by data key. A re-scan REPLACES the prior
-- export for that key (dedup: one envelope per region/realm-faction, latest wins) —
-- unless a FRAGMENT would replace a materially larger, still-fresh one; see below.
-- `stats` is optional {pagesSeen, listingsTotal, complete, walked, takenFrameOnly,
-- stopReason, resumable, seen, priceSummary, packer}. Returns whether the export was
-- stored, plus WHY not — "identity", "ruleset", "no-clock" or "kept-better" — so a
-- caller reports the refusal that actually happened.
--
-- Two signals, deliberately: `complete` is the WIRE label (one coherent snapshot of
-- one listing) and is recorded in the envelope; `walked` is retention-only (the sweep
-- reached the end of the listing) and is never written. They differ on DRIFT — a sweep
-- whose advertised total moved while it crawled, which is the common case, or one
-- stitched across a resume gap. Those pages are not one snapshot, so the label must stay
-- false; but they ARE a whole-market observation, and on any populated realm the total
-- essentially never holds still, so answering retention with the label meant the paged
-- lane could never replace anything and kept re-publishing a stale larger export for up
-- to SCAN_KEEP_BETTER_SECONDS.
--
-- They AGREE on a PROVEN HOLE, and that is the other half of the same reasoning. A spent
-- frame-recheck or readiness budget is not drift: it is the crawl's own record that it
-- read less of the listing than `seen` counted, so walkedWholeListing withholds retention
-- there too and the guard below sees the sweep for what it is. Until it did, a hole-y
-- 32-row sweep evicted a 40-row export banked minutes earlier — in memory, before any
-- SavedVariables flush, so the desktop never saw the better observation at all.
--
-- A third signal, `takenFrameOnly`, rides with them and changes no label at all: it picks
-- WHICH keep-better window the refusal uses, because a taken frame is the one hole this
-- file infers rather than counts and the market shape that produces a false one is a
-- standing property of a realm. See the guard below.
function BBB:StoreExport(rows, region, stats)
    region = region or BBB:GetUploadRegionKey()
    if not region then return false, "identity" end
    -- THE WOW FOREVER RULESET, re-read at the write (Bridge.lua `ConfirmRulesetKey`).
    -- The region a caller hands in was read when its sweep OPENED — a replicate visit
    -- carries the one it began under — and Forever's scans are its canonical price
    -- feed, so a visit that opened on a normal reading and settles after the client
    -- reports Hardcore would bank Hardcore listings under the normal market's key. The
    -- write is refused, and a contradiction re-keys the session on its way out; under
    -- the strict rule (Constants.lua `FOREVER_RULESET_FAIL_CLOSED`) an unreadable
    -- reading refuses too, because the key cannot be confirmed. Off Forever the check
    -- always passes.
    if type(BBB.ConfirmRulesetKey) == "function" and not BBB:ConfirmRulesetKey(region) then
        return false, "ruleset"
    end
    -- Fail closed on identity, exactly as the region key does. The realm is part of
    -- the export key AND an uploaded field, so a placeholder would key the envelope
    -- under a realm the ingest service cannot map.
    local realm = BBB:GetUploadRealmName()
    if not realm then return false, "identity" end
    -- The wire enum is {Alliance, Horde}; the desktop drops a Neutral envelope
    -- outright. Storing one anyway spends a slot in the retention budget and can
    -- evict an uploadable export through PruneExports's oldest-first eviction.
    -- Bridge:RecordRealm already refuses Neutral for the same reason.
    local faction = BBB:GetFactionKey()
    if faction ~= "Alliance" and faction ~= "Horde" then return false, "identity" end
    -- THE STORE, decided here and nowhere upstream: the upload export, or — on an
    -- install running without the desktop app (Bridge.lua `IsStandalone`) — the local
    -- store the helper never reads (LOCAL_SCAN_STORE above). Every guard below applies
    -- to both, so a standalone sweep is refused, kept-better and stamped exactly as a
    -- consented one is; only what is written and where differs, at the foot. Decided at
    -- the WRITE rather than trusted from the sweep's opening, because this is the line
    -- between a reading the helper may upload and one it must never see.
    local standalone = BBB:IsStandalone()
    local exports = self:GlobalTable(standalone and LOCAL_SCAN_STORE or "exports")
    if not exports then return false, "identity" end
    local key = region .. "/" .. BBB:GetRealmKey()
    local now = BBB:ServerNow()
    -- Fail closed on the CLOCK too, exactly as the sibling lanes do (BlackMarket
    -- refuses the write outright when ServerNow answers nil). An envelope with no
    -- scannedAt is one the desktop parser already rejects, so writing it destroys the
    -- realm's previous export and puts nothing usable in its place — and the same nil
    -- short-circuits the keep-better comparison below, so it is precisely the write
    -- that is guaranteed to be unusable that would sail past the guard protecting a
    -- larger recent scan.
    if not now then return false, "no-clock" end
    local prior = exports[key]
    -- Whether this install's helper reads the packed shape: it decides what this write
    -- stores (below) and what the incumbent is worth to it.
    local packed = exportPackingOpen()
    -- The incumbent may be any shape: packed or flat as this build writes them, or a
    -- legacy nested one an older build left on disk. The shared accessor counts all three
    -- in O(1); `nil` (no readable row array) folds to 0, as the inline guard here used to.
    local priorRows = exportRowCount(prior) or 0
    -- A PACKED INCUMBENT UNDER A HELPER THAT CANNOT READ IT PROTECTS NOTHING. The guard
    -- below holds a larger, fresh export against a fragment because the helper uploads
    -- whatever the file holds; a helper that skips packed envelopes whole (the design's
    -- downgrade row) would upload nothing for this realm until the window passed, so
    -- the fragment it CAN upload replaces it.
    if not packed and type(prior) == "table" and type(prior.auctionsPacked) == "table" then
        priorRows = 0
    end
    -- A STANDALONE INCUMBENT carries no row array at all — only its stamped count of
    -- the listings its sweep banked — so the guard below reads that count, held to the
    -- shape every count off disk is: a whole, non-negative, finite number, or nothing.
    -- The guard protects the same thing there: the scan-fresh source follows the store
    -- wholesale, so a two-page fragment would otherwise shrink a whole market's
    -- prices to its own.
    if standalone then
        local count = type(prior) == "table" and prior.rowCount or nil
        priorRows = (type(count) == "number" and count >= 0 and count < 2 ^ 53
            and count == math.floor(count)) and count or 0
    end
    -- FRAGMENTS only. A sweep that reached the end of the listing is the authoritative
    -- current state of that market and must ALWAYS replace, however few rows it holds:
    -- when auctions sell or are cancelled the honest snapshot is the smaller one, and
    -- refusing it would keep republishing listings that are gone. The hazard this
    -- guard exists for is the opposite case — a sweep the yield budget, an empty page,
    -- the restart bound, a response timeout or the row cap cut short, which is a
    -- fragment of a market, not a smaller market. The desktop uploads whatever the
    -- file holds and cannot tell the two apart, so the distinction has to be made
    -- here, by the code that knows how the sweep ended. A caller that declares neither
    -- signal is treated as cut short.
    local complete = stats and stats.complete or false
    -- `complete` implies the walk, so it stays sufficient on its own for the getAll
    -- lane, which has no drift to be blind to and declares no `walked`.
    local walked = complete or (stats and stats.walked or false)
    -- HOW LONG the incumbent is protected depends on what withheld the walk, because the
    -- give-ups do not all rest on the same quality of evidence. A yield budget, an empty
    -- page, the restart bound, a response timeout, the row cap and a forced page all
    -- COUNT something the sweep did not read. A taken frame does not: it records that the
    -- correlation guard could not tell this frame from the previous one, and the run that
    -- most often produces that reading is a mass-posted one, which is a standing property
    -- of a realm rather than a transient (see SCAN_TAKEN_FRAME_KEEP_BETTER_SECONDS and
    -- takenFrameAlone). Refused either way — nothing upstream can tell a true take from a
    -- false one — but held for a window sized to the hazard rather than to the worst case.
    --
    -- The SHIPPED default behind the read, on the same rule scanMaxRows and
    -- scanMaxEvents state: AppData.lua is desktop-written, is executed as ordinary
    -- addon Lua and is last in every TOC that carries it, so it outlives this file's
    -- load-time default. `or 0` was not a shorter window but NO window — the
    -- comparison below collapses to "was the incumbent stamped in the future", which
    -- nothing ever is — so a value nobody could read switched this guard off and let
    -- the next fragment destroy a larger, still-fresh export. Every other unreadable
    -- input in this file fails closed; this is that.
    local keepBetter = BBB.StoredBound(BBB.SCAN_KEEP_BETTER_SECONDS, 6 * 60 * 60)
    if stats and stats.takenFrameOnly then
        keepBetter = BBB.StoredBound(BBB.SCAN_TAKEN_FRAME_KEEP_BETTER_SECONDS, keepBetter)
    end
    -- The INCUMBENT's stamp is read through BBB.NormalizeStamp, the same shared rule
    -- PruneExports uses forty lines up on these very envelopes — and the distinction
    -- from the tunable above is the whole point. The tunable is an EXTERNAL input, so
    -- an unreadable one fails closed and protects the data. This stamp is PART OF THE
    -- RECORD BEING JUDGED, so its unreadability is evidence about that record, and the
    -- addon already decided what that evidence means: NormalizeStamp resolves every
    -- infinity, NaN, unparseable scalar and missing field to 0, i.e. sorts oldest.
    --
    -- `tonumber(...) or 0` already agreed with that on four of the five unreadable
    -- shapes. It disagreed on `math.huge`, where `inf > anything` is true forever — so
    -- one corrupt stamp pinned an unuploadable envelope against every later fragment,
    -- permanently, on a guard whose entire design is an AGE window. That is precisely
    -- the corruption NormalizeStamp was introduced for, and on a listing too large to
    -- walk in one visit the realm would then contribute nothing again, ever.
    --
    -- A FRAGMENT THAT EARNS THE PRICE WINDOW IS NOT HELD BACK. The server grants the
    -- Classic window to an honest partial of at least SCAN_PARTIAL_GRANT_MIN_ROWS
    -- listings and renews it per valid scan, but it can only renew from what the helper
    -- uploads, and the helper uploads what this file holds. On a realm too large for
    -- one visit to finish, every visit past SCAN_RESUME_MAX_AGE restarts at page 0, so a
    -- later visit that banked fewer rows than an earlier one was refused here for the
    -- whole six hours: the delivered window lapsed three hours in, and the scan-fresh
    -- source, which follows this store, shut with it while the player kept scanning.
    -- Below the floor the guard stands, because that fragment earns nothing and is the
    -- two-page give-up the guard exists for.
    --
    -- NOT ON WOW FOREVER, where neither price source has a window to renew (both are
    -- continuous) and a complete sweep is the realm's canonical feed. There the
    -- exemption would buy nothing and could evict a larger sweep before it was ever
    -- flushed to the helper, so the guard holds as it did.
    --
    -- AND ONLY WHERE A WINDOW CAN BE EARNED AT ALL. The fragment renews the grant through
    -- an upload and nothing else, so the market lane must be armed by the desktop app's
    -- policy, on a (version, region) the Classic grant covers: TBC, MoP and Season of
    -- Discovery, which is what ScanCollectionAllowed answers once Forever is set aside
    -- above. With no helper to upload it, or on plain Era or Hardcore (no scan lane, no
    -- pool), the fragment renews nothing, and replacing a larger export there only lost
    -- the listings it never reached, so the guard holds as it always did. The sweep
    -- entry points already refuse to start in those states; the gate is asked again at
    -- the write for the reason ReplicateScan re-asks its own there, because an
    -- exemption that must never widen does not rest on a check made in another function.
    local grantFloor = BBB.StoredBound(BBB.SCAN_PARTIAL_GRANT_MIN_ROWS, 500)
    local earnsWindow = grantFloor > 0 and #rows >= grantFloor
        and BBB:GetGameVersion() ~= "forever"
        and BBB:ScanCollectionAllowed(region)
    -- NOR OVER A WHOLE-MARKET EXPORT THAT NEEDS NO RENEWAL YET. Such an export earns
    -- the window itself and prices every item it saw, and the scan-fresh source follows
    -- this store wholesale (adoptScanPrices), so a short visit that banked the cheapest
    -- 600 listings twenty minutes after a whole sweep shrank that source to those 600
    -- and renewed nothing the sweep had not. It is held until it is within
    -- SCAN_WINDOW_RENEWAL_MARGIN_SECONDS of the scan-fresh window's end, and the next
    -- visit renews it from there. Only a fragment incumbent gives way at once, since
    -- the newer of two fragments is the better reading.
    --
    -- WHOLE is the incumbent's own record: the wire label, or the retention arithmetic
    -- (`seen` reached `listingsTotal`, reachedListingEnd's test) the envelope keeps,
    -- because on a populated realm a sweep that walked the listing almost never holds
    -- the label (the total drifts). A window switched off (zero or less) protects no
    -- source, so the exemption then stands as it is.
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
    if not walked and not earnsWindow and priorRows > #rows and now
        and BBB.NormalizeStamp(prior, "scannedAt") > now - keepBetter
    then
        -- Keep the better one while it is still fresh; past the window even a fragment
        -- is better than a stale export nothing has refreshed.
        return false, "kept-better"
    end
    -- THE STANDALONE WRITE: the summary the scan-fresh source reads, into the store the
    -- helper never selects, and NOTHING of the upload envelope — no listing tuples, no
    -- generation, no wire scan type, no client-build tripwire, no digest. The fields are
    -- the ones the price source and the status surfaces read back (identity for the
    -- key's sake, `gameVersion` for Forever's continuous arm, the stamp, the banked
    -- count for the guard above and GetLastScanRows) and nothing else.
    --
    -- The pairs come from the sweep's own map where it handed one (both lanes do), so
    -- this costs one pass over at most one pair per distinct item — the same pass the
    -- packed export's own summary costs — and never a second walk of the rows.
    --
    -- BOUNDED BY COUNT, oldest first and never the key just written: four markets'
    -- summaries, which is what a player who plays a handful of realms reads back, and a
    -- few constant-table slots an envelope (one per chunk string and a dozen scalars).
    -- A scan re-creates any of them, so the eviction loses nothing that cannot be read
    -- again at the auctioneer.
    if standalone then
        local envelope = {
            region = region,
            realm = realm,
            faction = faction,
            gameVersion = BBB:GetGameVersion(),
            addonVersion = BBB.version,
            scannedAt = now,
            complete = complete,
            rowCount = #rows,
            priceSummaryPacked = packSummaryPairs(
                buildPriceSummary(rows, stats and stats.priceSummary)),
        }
        exports[key] = envelope
        sessionWrites[key] = envelope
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
        return true
    end
    -- THE SHAPE, decided at the write by `packed` above (the row-store section says what
    -- each costs): PACKED when this install's helper has advertised a parser that reads
    -- it, FLAT otherwise. The flat envelope is built by the SAME constructor, field for
    -- field, as every build since svSchema 2 built it, so a helper that never learned the
    -- packed shape meets the file it always read, plus the build stamp below that it
    -- skips; the packed one takes that envelope without its two flat fields and gains its
    -- own five below.
    local envelope = {
        region = region,
        realm = realm,
        faction = faction,
        gameVersion = BBB:GetGameVersion(),
        addonVersion = BBB.version,
        collectionGeneration = BBB:CollectionGeneration(),
        -- On-disk shape version, so a future tuple-arity change is a readable
        -- difference rather than a silent all-rows-dropped parse. NAMED field: the
        -- desktop's row parsers are exact-length by design. A packed envelope is
        -- restamped BBB.SCAN_SV_SCHEMA_PACKED by packExportEnvelope.
        svSchema = BBB.SV_SCHEMA,
        scanType = currentScanType,
        -- server epoch (matches protocol Scan.scannedAt "server epoch (seconds)");
        -- always positive, never a 0/nil that would fail the schema's .positive() —
        -- enforced by the fail-closed guard above, not merely asserted here.
        scannedAt = now,
        -- OPTIONAL capture-window start (server epoch), for the desktop's consent
        -- bound. Same clock as scannedAt; nil for a getAll with no server-time API,
        -- in which case the field is omitted and the desktop falls back to scannedAt.
        scanStartedAt = scanStartedAt,
        -- Completeness signal. scanType alone cannot tell a finished sweep from one
        -- the yield budget, an empty page or a row cap cut short — all four write
        -- "partial" — so a three-page slice and a full crawl looked identical on the
        -- wire and could not be weighted or rejected downstream. NAMED fields, both
        -- optional: pages whose rows were actually read, and the row total the
        -- client last advertised for the listing.
        pagesSeen = stats and stats.pagesSeen or nil,
        listingsTotal = stats and stats.listingsTotal or nil,
        -- The signal the two above could only approximate, and the one this
        -- envelope's own retention rule branches on: did the sweep walk the whole
        -- listing, or was it cut short? Recorded so the decision is auditable here
        -- and usable downstream, rather than re-derived from row arithmetic.
        complete = complete,
        -- WHY the sweep ended, and what follows from it. `complete` says a sweep was
        -- cut short; these three say by WHAT, whether the realm carries on, and how
        -- much listing was walked to produce the rows beside them. Thirteen give-up
        -- paths wrote an identical envelope before this — a field failure (16 pages
        -- of a 135,670-listing realm, 2026-08-17) took a whole diagnosis wave to
        -- narrow to two candidates the file still could not separate, because the
        -- record that names the cause is session-scoped and in memory
        -- (see `lastOutcome`).
        --
        -- LOCAL-ONLY, exactly like pagesSeen/listingsTotal above: the wire contract
        -- is strict and `crowdsource_scans` has no column for any of them
        -- (packages/protocol/src/index.ts). They cost THREE SCALARS PER ENVELOPE,
        -- and the constant-table budget the row-budget header above
        -- defaultScanMaxRows measures is about per-ROW data — 40,000 rows is 60% of
        -- MAXARG_Bx; a scalar beside them is not the quantity that argument bounds.
        --
        -- `stopReason` is the finisher's own label, one per give-up site, listed at
        -- finishPagedSweep. `resumable` is the finisher's REQUEST, not proof a cursor
        -- was written — saveResumePoint runs after this call and fails closed on
        -- seven conditions, so a reader gets "the sweep believed there was more to
        -- come back for", which is the fact that separates an auction-house close
        -- from a response timeout. `seen` is RAW listings walked, CUMULATIVE like
        -- `pagesSeen` and like the row array itself: a resumed crawl's envelope
        -- carries its predecessors' pages and rows, so a visit-local count would not
        -- divide by the same thing. Against the exported row count it is the
        -- extraction drop rate, which nothing on disk could show.
        stopReason = stats and stats.stopReason or nil,
        resumable = stats and stats.resumable or false,
        seen = stats and stats.seen or nil,
        -- FLAT (svSchema 2) when the gate is closed, never the nested `auctions` array
        -- again: flattenExportRows preserves the exact [itemId, quantity, unitBuyout,
        -- minBid, timeLeft] positional order, and the desktop parser and every reader
        -- in this file decode it through the shared accessors. Absent when packed.
        auctionsFlat = not packed and flattenExportRows(rows) or nil,
        -- The sweep's own map where it handed one (see buildPriceSummary), so the rows
        -- are walked once here rather than twice. Absent when packed.
        priceSummary = not packed and buildPriceSummary(rows, stats and stats.priceSummary)
            or nil,
    }
    -- THE CLIENT BUILD THAT READ THESE ROWS, from GetBuildInfo: its version string, build
    -- and interface number. The helper compares them with the install the file came from
    -- (the spec's C4, docs/superpowers/specs/2026-09-25-scan-tamper-detection.md), and a
    -- contradiction stops the envelope — a tripwire for a scan copied in from another
    -- client, not proof of anything. Each is written only when it is the shape a real
    -- client answers (a dotted three-part version of at most 16 characters; a build and
    -- an interface that are integers in 1..2^31-1), and a missing, throwing or junk
    -- answer omits the key rather than guessing: an envelope without it uploads as an
    -- older addon's does.
    --
    -- SCALARS, not a nested table, on BOTH shapes, and assigned after the constructor so
    -- the fields above keep the order they have always been built in. Every helper that
    -- reads either shape skips a key it does not name (savedvars.rs parse_scan_cursor's
    -- catch-all arm, there since the flat reader shipped; `resumable` and `seen` already
    -- ride past it). Their cost, with the packed shape's `rowsDigest`: four key literals
    -- once per file, one distinct digest string per envelope, and three build values
    -- every envelope one client build writes shares — at most ~1,000 constant-table slots
    -- even at 250 envelopes (the helper's read cap), under 0.4 % of MAXARG_Bx, and eight
    -- parser values an envelope against 8,000,000. Like the three local-only scalars
    -- above, they are not the per-row quantity the row-budget header bounds. The budget
    -- model (tests/support/savedvars_budget.lua) bills all four on ceilings 2 and 3 —
    -- SCAN_ENVELOPE_SCALARS and PACKED_ENVELOPE_SCALARS count them, and the desktop's
    -- parity file writes them — while its measured slot and instruction terms predate
    -- them, and the 85 % gate's headroom covers the literals above.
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
    -- PACKED: svSchema 3, `rowCount`, `packRows`, `auctionsPacked`,
    -- `priceSummaryPacked` and `rowsDigest`, from the lane's own packer when it handed one
    -- that mirrors these rows (the replicate lane packs as it banks), else packed from the
    -- rows here in one pass (the legacy lanes, once per sweep).
    if packed then packExportEnvelope(envelope, rows, stats) end
    exports[key] = envelope
    -- Not on disk until the next flush, which is what the prune's order reads.
    sessionWrites[key] = envelope
    -- A STANDALONE SUMMARY OF THIS MARKET IS SUPERSEDED by the export just written: an
    -- install the desktop app has since connected to keeps its standalone readings, and
    -- this is the newer reading of the same market, which the login rebuild prefers. So
    -- the older one leaves the file rather than spending the helper's parse budget on a
    -- table nothing will read again.
    local held = self.db.global[LOCAL_SCAN_STORE]
    if type(held) == "table" then held[key] = nil end
    self:PruneExports(key)
    for i = 1, #exportStoredListeners do pcall(exportStoredListeners[i], key, envelope) end
    return true
end

-- ── THE RECORD-WRITER SEAM (ReplicateScan.lua's only route to disk) ─────────
--
-- `BBB:StoreExport` above is the one writer of a scan envelope, and it stays the one
-- writer. What it could not previously take from OUTSIDE this file are the three
-- facts it reads off module state rather than off its arguments — the query
-- MECHANISM the sweep used, the instant the capture window opened, and whether the
-- player asked — because until Forever there was exactly one producer and that
-- producer set them on its way in.
--
-- So this is a second ENTRY, not a second writer: it stamps those three, calls
-- StoreExport, and then runs the two things every finisher in this file runs beside
-- it — the scan-fresh price adoption (`adoptScanPrices`, which is what makes the
-- player's own sweep price their tooltips immediately) and the stored/refused chat
-- report. A copy of any of that in `ReplicateScan.lua` would be a second answer to
-- "what did this sweep put on disk", and the envelope is read by a parser
-- (`savedvars.rs`) and a `.strict()` wire schema that admit exactly one shape.
--
-- IT IS NOT A PUBLIC WRITE SURFACE. Nothing outside this addon reaches it, and the
-- only caller is the Forever lane; the legacy lanes keep their own call sites,
-- unchanged, so nothing about the crawl or the download moves.
BBB.ScanRecords = BBB.ScanRecords or {}

-- The protocol's 1..4 time-left band, shared rather than re-derived. Both producers
-- must clamp identically or one of them puts a 0 on the wire that the ingest
-- service rejects for the whole upload.
BBB.ScanRecords.timeLeftBand = clampTimeLeft

-- The export ceiling every lane caps on, per edition, through the one function the
-- crawl and the download already read (scanMaxRows over defaultScanMaxRows), so the
-- replicate lane cannot come to answer a different cap for the same client.
BBB.ScanRecords.maxRows = scanMaxRows

-- Whether this session writes the scan export PACKED — the same gate StoreExport applies
-- at the write, published so a lane can ask it once per visit.
BBB.ScanRecords.packing = exportPackingOpen

-- A packer for one visit's rows (`:add(itemId, quantity, unitBuyout, minBid, timeLeft)`,
-- `:count()`, `:finish()`, and rule d1's `:digestState()` and `:digest(envelope)`), or
-- nil when the gate is closed. A lane that banks rows one at a time adds each as it
-- banks it and hands the packer to `store`, which then takes the finished chunks — and
-- the digest folded as each closed — instead of packing the whole market again inside
-- one call.
function BBB.ScanRecords.newPacker()
    if not exportPackingOpen() then return nil end
    return newExportPacker()
end

-- Store `rows` as this market's export.
--
-- NAMED `store` RATHER THAN `commit`, and not by preference: `commit` is the action
-- program's word for performing a player-confirmed, economically consequential act,
-- and `test_action_adapter_contract.lua` fails any shipped file that calls one
-- without registering the click behind it. A scan record is an OBSERVATION, so it
-- must not wear that name — and `store` is what it actually fronts (`StoreExport`).
--
-- `opts` carries what StoreExport cannot read off the rows:
--   region        — the upload region key; defaults to the live one.
--   scanType      — "getAll" | "partial", the wire enum. A whole-market answer is
--                   "getAll", which is what the legacy download records for the
--                   same fact.
--   startedAt     — the capture window's lower bound (server epoch), for the
--                   desktop's consent bound. Omitted means "same instant as the
--                   stamp", which is what StoreExport already does with a nil.
--   manual        — whether a player asked, which decides whether a refusal is
--                   reported to chat at all (reportStoreOutcome owns that split).
--   priceMap      — the sweep's itemId -> lowest unit buyout map, adopted ONLY where
--                   the write landed.
--   uniqueCount   — distinct items, for the capture sentence.
--   packer        — the visit's packer (`newPacker` above), when it packed as it banked;
--                   StoreExport takes its chunks only where its count matches `rows`.
--   stats         — passed through to StoreExport (complete, pagesSeen,
--                   listingsTotal, stopReason, resumable, seen), with `priceSummary`
--                   filled from `priceMap` and `packer` from `packer` when the caller
--                   set neither.
--
-- Returns StoreExport's own pair — `stored` and, when it refused, its refusal enum —
-- so the caller reports the same verdict the surfaces will.
function BBB.ScanRecords.store(rows, opts)
    opts = opts or {}
    if type(rows) ~= "table" then return false, "identity" end
    -- The three module facts, stamped for this write. Safe to assign from here
    -- because the two producers are mutually exclusive by construction: the legacy
    -- lanes refuse a Forever client at both entry points (legacyAuctionClient), and
    -- the Forever lane exists only on one.
    currentScanType = opts.scanType == "partial" and "partial" or "getAll"
    scanStartedAt = tonumber(opts.startedAt) or nil
    scanIsManual = opts.manual and true or false
    local stats = opts.stats or {}
    -- The visit's own map is the summary, so the store does not walk the rows twice.
    if stats.priceSummary == nil then stats.priceSummary = opts.priceMap end
    -- And its packer is the packed rows, for the same reason.
    if stats.packer == nil then stats.packer = opts.packer end
    local stored, reason = BBB:StoreExport(rows, opts.region, stats)
    -- Beside the write and only where it landed, exactly as both finishers do: a
    -- refusal (kept-better, no clock, unresolvable identity) leaves the incumbent
    -- snapshot describing the incumbent envelope.
    adoptScanPrices({ priceMap = opts.priceMap }, stored)
    reportStoreOutcome(stats.complete and true or false, stored, reason, #rows,
        opts.uniqueCount)
    -- The in-memory verdict every surface reads through GetLastScanOutcome. Built
    -- here rather than by the caller so a Forever visit renders through the same
    -- accessor, in the same fields, as a crawl or a download does — the panel, the
    -- status line and the chat report all match on this shape.
    lastOutcome = {
        complete = stats.complete and true or false,
        resumable = stats.resumable and true or false,
        parked = false,
        stored = stored and true or false,
        reason = reason,
        rows = #rows,
        banked = #rows,
        seen = tonumber(stats.seen) or #rows,
        pages = tonumber(stats.pagesSeen) or 0,
        manual = scanIsManual,
    }
    notifyScanState()
    return stored, reason
end

-- The verdict for a visit that ended holding NOTHING — no rows, no export. The
-- Forever twin of `recordEmptyOutcome`, published for the same reason `store` is:
-- a settle that writes no `lastOutcome` leaves every surface rendering its PRE-SCAN
-- idle sentence over a visit the player watched start and die.
--
-- `manual` decides only whether the record says a player was waiting on it; the
-- record itself is written either way. `reason`, when given, is one of StoreExport's
-- refusal values for a visit refused before it reached the store — "ruleset" when a
-- WoW Forever ruleset reset cleared the region the visit opened under — so the
-- surfaces name that refusal rather than an auction house that answered nothing.
function BBB.ScanRecords.settleEmpty(manual, reason)
    scanIsManual = manual and true or false
    lastOutcome = {
        complete = false, resumable = false, parked = false,
        stored = false, reason = reason, rows = 0, banked = 0, seen = 0, pages = 0,
        manual = scanIsManual,
    }
    notifyScanState()
end
