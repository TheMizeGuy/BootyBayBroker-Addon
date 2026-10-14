-- Collectors.lua — shared helpers for the character-data collectors.
--
-- Loaded on EVERY flavor, in every TOC. The upload-only collectors are what a TOC
-- drops (BlackMarket.lua loads on MoP and Retail alone), while Gold rides the
-- flavor-agnostic local-only tier and the /bbb printers below have to answer on a
-- client that collects nothing — so this file's own load is unconditional and the
-- gating lives in the predicates it calls, not in the TOC. Provides:
--   * the character key / identity upsert every collector writes through,
--   * a small AUCTION_HOUSE_SHOW event fan-out (AceEvent binds one handler per
--     (addon,event), but both Scanner and OwnedAuctions need that event), and
--   * the /bbb characters and /bbb bmah status printers.
--
-- Character-scoped captures land in BootyBayBrokerDB.global.characters keyed by
-- "<regionToken>/<normalizedRealm>/<charName>". regionToken retains SoD-/HC-
-- prefixes (via Constants:GetUploadRegionKey) so an isolated economy never collides
-- with the base realm. The helper matters: GetRegionKey carries a display "US"
-- fallback, GetUploadRegionKey fails closed to nil, and a key that authorizes a
-- capture must never inherit the fallback. Market-scoped BMAH snapshots land in
-- .global.bmah.

local ADDON_NAME, BBB = ...

-- AGGREGATE BUDGET — read this before changing any cap.
--
-- THREE independent ceilings bound what this addon may leave on disk, and all three
-- are all-or-nothing: none truncates a table, each loses every collector's data at
-- once. All three are now DERIVED AND GATED, in
-- addon/tests/test_savedvars_budget.lua, which prints the three numbers on every
-- suite run; this block is the record those derivations are tied back to.
--   1. PUC LUA 5.1's CONSTANT TABLE — the TIGHTEST of the three. WoW runs PUC 5.1,
--      whose LOADK indexes a function's constant table with the 18-bit Bx operand
--      (MAXARG_Bx = 262,143; lcode.c raises "constant table overflow"). A
--      SavedVariables file is ONE chunk = one function, so every DISTINCT literal in
--      the whole file — every localized item name, every distinct copper amount —
--      takes a slot in that single table, and crossing it makes the file fail to
--      COMPILE. Repetition is free: a million occurrences of one literal cost one
--      slot. Measured below, and the documented caps do not currently fit under it.
--   2. The DESKTOP PARSER. desktop/src-tauri/src/luaval.rs reads these files with
--      its STREAMING cursor, which bounds the WHOLE FILE at
--      MAX_STREAMING_VALUE_NODES = 8,000,000 and MAX_STREAMING_TABLE_FIELDS =
--      8,000,000 (the 4,000,000 pair is its tree path's, over AppData chunks); past
--      either it returns "too many values" / "too many table fields", and that error
--      propagates through every reader (scans, characters, BMAH, the realm registry
--      AND the item-name index stop together). It is deliberately not cached, so it
--      re-fails every sync cycle with no user-visible cause and no recovery short of
--      deleting SavedVariables. That cap is a security bound on an attacker-writable
--      file, so the addon side is what has to fit inside it. Repetition is NOT free
--      here, which is why this ceiling and the one above RANK THE TABLES IN OPPOSITE
--      ORDERS.
--   3. BYTES, twice. WoW itself: an oversized account-wide SavedVariables file fails
--      to save SILENTLY on logout/reload (SAVED_VARIABLES_TOO_LARGE). Its BOUND is the
--      one number here that cannot be measured from this repo — no client publishes
--      it — so the budget states the bound it holds itself to, 16 MiB per file, and
--      marks it hypothesis-grade in the capability matrix's sense: falsifiable only in
--      a live client, and stated at the conservative end because being wrong high
--      costs a file that never saves. And the desktop: savedvars.rs reads a file under
--      MAX_SV_BYTES = 160 MiB and refuses a larger one WHOLE, before a node is counted.
-- Beside them, one bound on the DESKTOP'S MEMORY rather than the file: the helper reads
-- the whole account file under luaval.rs's MAX_STREAMING_PARSE_BYTES, 64 MiB, and reads
-- the scans last, so the scan-export aggregate gets what the documented caps leave. The
-- reader lane measured it on the production reader, and the two charges are NAMED terms
-- in the budget model (HELPER_PARSE_BYTES_AT_CAPS, HELPER_PARSE_BYTES_PER_SWEEP) for the
-- lane that changes them to move: the caps without a scan take 32,179,464 B (the mailbox
-- reading's rows included) and each packed 120,000-row sweep 9,601,461 B, so WoW
-- Forever's three-sweep aggregate bills 60,983,847 B (90.9 %) and a fourth sweep would
-- reach 105.2 % — past the budget, the oldest sweep left unread on every pass. That is
-- why Forever's aggregate is three sweeps; this bound is held to fitting, not to the
-- 85 % gate.
--
-- TWO HELPER CASES FOR EVERY FILE WITH A SCAN EXPORT. Scanner.lua writes the export
-- PACKED (svSchema 3: decimal chunk strings, `auctionsPacked` beside
-- `priceSummaryPacked`) only when APP_INFO.maxSvSchema says the helper reads that
-- shape, and FLAT (svSchema 2: `auctionsFlat` beside `priceSummary`) for every helper
-- that never said so. So a player's file depends on their helper, and every figure
-- below that carries an export is stated for both: an OLD helper's file (flat — the
-- shape and the numbers this block carried before) and a NEW helper's (packed). The
-- aggregate SCAN_EXPORT_MAX_TOTAL_ROWS is WEIGHT — a packed row one, a flat row
-- EXPORT_FLAT_ROW_WEIGHT (4) — set to whole packed sweeps: four on the loading clients
-- (160,000 rows, which is one flat sweep of 40,000) and three on WoW Forever (360,000;
-- one flat Forever sweep weighs 480,000 and the store keeps its latest one whole, since
-- PruneExports never evicts the key it just wrote — so an old helper's Forever file
-- holds 120,000 flat rows). A packed chunk string is ONE slot and ONE value however many
-- rows it holds, which is what the shape buys; what it costs is bytes, below.
--
-- THE TWO FILES. `BootyBayBrokerDB` is the account-wide file every collector writes.
-- `BootyBayBrokerCharDB` is the second file ruling ESC-01 created
-- (`## SavedVariablesPerCharacter:` in every TOC) for the economy suite's
-- per-character data — the ledger rows, the professions store and the gold series.
-- Each is its own Lua chunk with its own constant table and each is parsed under its
-- own node budget, so every figure below names which file it is about. And each
-- FLAVOR has its own WTF tree and therefore its own pair of files: the Black
-- Market loads on two flavors, Retail carries no scan export and WoW Forever keeps
-- three times the loading clients' export rows. So the worst-case account-wide file
-- depends on the ceiling AND on the helper: under an OLD helper WoW Forever's, on
-- ceilings 1 and 2 alike (its 120,000 flat rows); under a NEW helper MoP Classic's —
-- the only build that loads every collector, the Black Market included — on both.
-- Each block below names the file it measures.
--
-- Node arithmetic for ceiling 2. luaval counts TWO things and they do not move
-- together: a VALUE per value — every scalar and every table — plus one per bracketed
-- key (WoW writes every string key as `["k"]` and every integer key outside the array
-- part as `[123]`), and a FIELD per table entry. So a keyed entry is 2 values and 1
-- field, an array cell 1 and 1, and a table one more value for itself: a positional
-- row of N cells in an array is N+1 of each, and nothing keyed is.
--
-- ONE SCOPE PER FIGURE, and every figure a PAIR, `values / fields`. Every ITEMIZED
-- term below is a whole section of the ACCOUNT-WIDE file on WoW Forever — the worst
-- case on this ceiling under an old helper: 120,000 flat export rows and no Black
-- Market — header included. The export is itemized TWICE, packed then flat: the
-- new-helper TOTAL re-adds the list with the packed line, the old-helper total with the
-- flat one, and neither adds to anything else. The second file gets its OWN total
-- underneath, against its OWN copy of the ceilings, because each file is a separate
-- chunk parsed under a separate budget — so the file totals are never added: their sum
-- would be a quantity no ceiling here bounds. The derivations are in
-- addon/tests/test_savedvars_budget.lua, whose
-- `the_recorded_ceiling_two_terms_add_up_to_the_derived_totals` re-adds this list
-- term by term; desktop/src-tauri/src/savedvars.rs's
-- `the_forever_account_file_at_its_caps_is_what_the_budget_model_bills` writes the NEW
-- helper's file in WoW's serialization — the three packed sweeps below, each of 120,000
-- rows and 120,000 summary pairs — counts it with luaval, and holds the count to the
-- first account-wide TOTAL line below, the one it searches for by name.
--   file scaffolding      — BootyBayBrokerDB and its ["global"] table    = 3 / 1
--   db.global.characters  — CHARACTERS_MAX (120) records: 70 / 35 of
--                           header, seventeen scalars and the three
--                           containers, then INVENTORY_MAX_ITEMS (3,000)
--                           rows x 5 of each, OWNED_AUCTIONS_MAX (500)
--                           entries x 7 of each and MAIL_ITEMS_MAX (500)
--                           mailbox rows x 3 of each       = 2,408,402 / 2,404,201
--   db.global.locations   — LOCATIONS_MAX_CHARACTERS (20) x (195 / 102 for
--                           the record and its nine blocks, 3,000 triples
--                           x 4 of each, and 5 blocks x 64 ambiguous ids)
--                                                          =   250,302 / 248,441
--   db.global.itemNames   — MAX_NAME_LOCALES (8) x (8 / 4 + ITEM_NAMES_MAX
--                           (20,000) ids x 4 / 2: a keyed name and a keyed
--                           sell price per id)             =   640,066 / 320,033
--   db.global.exports     — PACKED, a new helper's file: three sweeps of
--                           SCAN_MAX_ROWS (120,000) rows, SCAN_EXPORT_MAX_
--                           TOTAL_ROWS (360,000) as whole sweeps, each 180
--                           chunk strings at 1 / 1 (120 of 1,000 rows, 60 of
--                           2,000 summary pairs at a pair a row) and 50 / 25
--                           of its own, twenty-two scalars and two arrays
--                                                          =       692 / 616
--   db.global.exports     — FLAT, an old helper's file: its latest sweep
--                           whole, 120,000 rows x 7 / 6 (five flat cells and
--                           a priceSummary entry, every row a distinct item)
--                           + REALMS_MAX (50) envelopes x 44 / 22
--                                                          =   842,202 / 721,101
--   db.global.realms      — REALMS_MAX (50) x 16 / 8       =       802 / 401
--   workflow receipts     — 2,000 rows x 27 / 14 (nine keys and an
--                           action_result_observed payload) + the store's
--                           twelve scalars, 24 fault and 10 block marks
--                                                          =    54,100 / 28,050
--   db.global.professions — PROFESSIONS_MAX_OBSERVED_SCHEMATICS (2,000) x
--                           4 / 2, one keyed string in each of two maps
--                                                          =     8,012 / 4,006
--   db.global.verify      — one replaced readout, 14 adapter families
--                                                          =       371 / 198
--   db.global.record      — 200 transcript rows x 13 / 7   =     2,610 / 1,405
--   profileKeys + profiles.Default.ui — one key per character (120, a model
--                           bound) and the sixteen-key ui  =       280 / 140
--   ACCOUNT-WIDE FILE TOTAL, BootyBayBrokerDB on Forever, 42.1 % = 3,365,640 / 3,007,492
--   OLD HELPER TOTAL, the same file with the export flat, 52.6 %  = 4,207,150 / 3,727,977
--   SECOND FILE TOTAL, BootyBayBrokerCharDB, 0.2 %               =    19,515 / 17,299
-- The first total is a NEW helper's file; the second is the same file under an OLD
-- helper, and the two differ by the export line alone. The last figure is the ledger
-- (7,580 / 6,322, its 128-entry retired set among them), the professions store (1,780 / 998) and the gold series (10,152 /
-- 9,978), read against that file's own copy of the ceilings rather than added to the
-- first. The new-helper Forever reading is inside the 85 % budget (6,800,000) with
-- 3,434,360 values to spare, the old-helper one with 2,592,850. MoP Classic's file
-- carries the Black Market and a third of the export: 3,771,552 values under an old
-- helper and 3,489,792 under a new one — which makes it, and no longer Forever's, the
-- worst file on this ceiling once the export is packed. The second file is nowhere
-- near its own. The mailbox readings (Mail.lua, the owner's 2026-09-25 reversal of
-- ruling ESC-04) are 180,960 / 180,480 of the characters line, and turning the mail
-- block observing moved the location line by 80 / 40.
--
-- WHY THE CEILINGS ARE 8,000,000. The previous reading of this section billed
-- every row "N+1 of each" and one figure against both counters, which is right for an
-- array of positional rows and wrong for every keyed entry: the item-name index is 4
-- values and 2 fields per id where it was billed 2 of each, a receipt row 27 values
-- where it was billed 8, and the export's priceSummary was not billed at all. Counted
-- the way luaval counts, the Forever file at its documented caps is past the
-- 4,000,000 the streaming reader used to share with the tree path — every reader of
-- that account failed together — and at 81 MiB by the byte bill it was past the
-- desktop's old 64 MiB read cap too. Both were raised on the desktop side, where the
-- streaming reader allocates nothing per node.
--
-- NOT BILLED, and named rather than hidden: ~10,000 values across small bounded
-- bookkeeping tables (scanner visits, the probe record, the plan scan cursor,
-- workflowSupport, AH action logs, pending shopping rows, the action-mechanism map, the
-- logout safety net's own record); and six maps that now carry a cap of their own —
-- shopping progress (AHBuy.lua, AH_BUY_PROGRESS_MAX = 500 task rows, oldest first and
-- never a row the resident plan carries: at most 3,002 / 1,501 and 1,500 slots),
-- shopping's stockOffset and marks (UI/Shopping.lua, SHOPPING_STOCK_OFFSET_MAX and
-- SHOPPING_MARKS_MAX = 500 task rows each under that same rule, every row stamped with
-- its write: at most 3,002 / 1,501 each, and 1,500 and 1,001 slots), the markets
-- behind mailAllowedRecipients (MailAdapter.lua, MAIL_ALLOWED_RECIPIENT_MARKETS_MAX =
-- 20 markets of 24 names, refusing a write past either cap rather than dropping one:
-- at most 1,042 / 521 and 1,000 slots) and the logistics skip list in `db.profile`
-- (Logistics.lua, LOGISTICS_MAX_IGNORED_MARKETS = 16 markets of LOGISTICS_MAX_IGNORED
-- = 200 skips, refused past either cap: at most 6,436 / 3,218 and 6,418 slots, every
-- key and write stamp distinct) and the receipt store's delivered-acknowledgement marks
-- (WorkflowReceipts.lua, MAX_WORKFLOW_ACK_MARKS = 200 task ids keyed to the revision
-- answered, dropped with their task from the resident plan: at most 402 / 201 and 401
-- slots). Also unbilled, each bounded where it lives: the three identity cells every
-- AHBuy consumed mark now carries (the mail's expiry, realm-faction key and character,
-- under that store's own cap and 31-day retention), the receipt store's one
-- reclaimed-prior-refs memo string, and the per-character ledger store's storeRef,
-- owner and legacyUploadedThru (three values per character file). The flat-shape
-- replicate price summary is bounded by the market's distinct items, not SCAN_MAX_ROWS:
-- a capped read now prices items past the rows it keeps. None of them is in the totals,
-- and the 85 % gate's headroom covers them.
-- (The location store's key cap holds per RECORD across sweeps since Locations.lua's
-- fitToKeyCap, so the 3,000 a character billed above is what it holds.)
--
-- Constant-table MEASUREMENT for ceiling 1 — and what it settles.
--
-- RE-MEASURED 2026-09-05 at every documented cap, and the scan export re-measured
-- 2026-09-22 in both of the shapes Scanner.lua writes today. What stood here before the
-- first run was a LOWER BOUND that said so: it generated two tables, took bidCopper as
-- 0, and left the scan export, the 120 x 3,000 inventory rows, the BMAH snapshots and
-- the realm registry ungenerated, with the workflow-receipt queue never billed at all.
-- Read as a total it understated this file by a third, which is how "1,881 slots left
-- for four tables" came to look like a tight budget rather than an overflowed one.
--
-- METHOD. PUC Lua 5.1.5 built from source, every table emitted at its documented cap
-- in WoW's serialization shape, and the chunk's own constant count read straight off
-- `luac -p -l` (its first line names "N constants") — a direct count, where the
-- previous run bisected a filler. Number pools are disjoint BY CONSTRUCTION where a
-- real account's values would be (every money cell: an overlapping pool dedupes and
-- quietly understates the total) and SHARED where a real account's would be (item
-- ids, small counts). The generator, every run and the additive model's verification
-- are recorded in docs/research/savedvars-constant-table-20260905.md; it reproduces
-- the previous measurement's own figures to within 4 slots, which is what makes the
-- two runs comparable. The export's 2026-09-22 run, its own generator and the
-- calibration that reproduces the first run's base and export exactly are in
-- docs/research/savedvars-constant-table-20260922-packed-export.md.
--
-- The ceiling was measured the same way rather than read off lcode.c: 262,143
-- distinct constants compile, the 262,144th raises "constant table overflow", nesting
-- is irrelevant (a SavedVariables-shaped file is one chunk = one function = one
-- constant table) and repetition is free (1,000,000 occurrences of one literal cost
-- one slot).
--
-- THE ACCOUNT-WIDE FILE (BootyBayBrokerDB) AT THE DOCUMENTED CAPS, MoP Classic:
--
--   item-name index, 8 buckets x 20,000 names                     200,018   76 %
--   characters, 120 x (identity + 3,000 inventory rows
--     + 500 auction entries), bidCopper DISTINCT                  120,993   46 %
--   scan export under an OLD helper: the aggregate's 40,000 flat
--     rows, every price distinct, in today's envelope — #429's
--     80,019 plus the eleven the envelope's later fields cost      80,030   31 %
--   Black Market, 200 keys x 50 listings                           30,406   12 %
--   realm registry, 50 records                                        161    0 %
--   workflow receipts, 2,000 rows (the structural ceiling), the
--     generator's 6,016 plus ES-WIRE-37's two-slot prune mark      6,018    2 %
--   location store, 20 characters x 3,000 keys                        297    0 %
--   SUBTOTAL, the baseline under an old helper: issue #429's
--     437,613, plus ES-LOG-13's location store, the prune mark and
--     the envelope's eleven, all measured after that issue        437,923  167 %
--   db.profile.ui, 6 free numbers per stored profile                  768    0 %
--   db.global.record, 3 distinct cells x 200 transcript rows          640    0 %
--   db.global.verify, one replaced readout                            164    0 %
--   THIS PROGRAM'S OWN ACCOUNT-WIDE ADDITION                        1,572    1 %
--   ... and ES-CRAFT-15's observed-schematic store, below            6,006    2 %
--   TOTAL, OLD HELPER                                             445,501  170 %
--   the same file, handed to `luac`                      constant table overflow
--
--   scan export under a NEW helper: the aggregate's four sweeps of
--     40,000 rows packed — 160 row chunks, 80 summary chunks at a
--     pair a row, and each sweep's scaffolding; no per-row literal     295    0 %
--   SUBTOTAL, the same baseline under a new helper                 358,188  137 %
--   TOTAL, NEW HELPER                                             365,766  140 %
--
-- So the documented caps do not fit under either helper: by 183,358 slots under an
-- old one and 103,623 under a new one — an overrun that PREDATES this program (issue
-- #429 recorded 437,613 of it) and is filed as a follow-up rather than fixed here (the
-- economy-suite rulings, ESC-01). The three terms the old run never generated are
-- 110,597 slots between them in today's shapes and the bidCopper cells it zeroed are
-- 60,000 more; nothing about the shape changed, only what was counted. This program's
-- own 1,572 is a hundredth of the shortfall it did not cause, which is the gate
-- test_savedvars_budget.lua actually enforces on this file: the account file cannot be
-- held to a percentage of a ceiling it is already past, so what is gated is the
-- ADDITION, under the program's own 5,000-literal bound.
--
-- THE EXPORT'S TWO SHAPES, which is where the helpers part company. A FLAT row costs a
-- slot per DISTINCT price, so the flat term is how many distinct prices the MARKET
-- holds: the real Forever beta file carried ~2,104 constants at 40,000 rows, every
-- price distinct is 80,030, and nobody chooses where in that range a market sits. The
-- budget bills the top, and at WoW Forever's 120,000 flat rows that top is 240,030 —
-- the export alone past the whole file's 85 % gate, and the reason an OLD helper's
-- Forever file (575,095) is the worst account-wide file on this ceiling. A PACKED row
-- costs nothing: the term is the chunk count, set by the row count and the two chunk
-- sizes Scanner.lua ships, and repetition can only merge chunk strings, never add one
-- (the 2026-09-22 run: 480,000 packed rows over four envelopes, 564 slots with every
-- price distinct and 74 with every price repeated). At Forever's three sweeps (360,000
-- packed rows) it is 588, and a NEW helper's Forever file is 335,653 — under MoP
-- Classic's.
--
-- THE SECOND FILE (BootyBayBrokerCharDB) AT THE SHIPPED CAPS:
--
--   gold series, GOLD_SERIES_MAX_CHARACTERS (19) x 258 buckets      9,892    4 %
--   ledger rows, 1,000 x (stamp, ordinal, one packed string)
--     + the store's keys + ES-WIRE-32's market table                3,029    1 %
--   observation seen-set, 600 pre-images and stamps                 1,205    0 %
--   retired set over those pre-images, its name and one `true`          2    0 %
--   professions, one character x 24 skill lines                       129    0 %
--     (81 of it the recipe string and the clock; 48 the two
--      annotation strings ES-CRAFT-14 added, billed below)
--   shared field names, counted once                                  -15
--   TOTAL                                                          14,232    5.4 %
--
-- which fits its own chunk with 247,911 slots unspent — the whole of the argument
-- for the second file, restated with the shipped stores rather than the planned
-- ones. Keyed by character in the account-wide file instead, the same tables are
-- 25,775 slots, added to a file that has none left. Three corrections since the
-- planned model: the ledger's fixed term is 19 rather than 10 (ES-WIRE-32's
-- store-level `market` table is four field names, four values and its own key, none
-- of them among the field names the shared-key deduction already covers), and the
-- gold series is billed at its store's OWN character cap rather than at one
-- character — `pruneCharacters` bounds `store.chars` at GOLD_SERIES_MAX_CHARACTERS,
-- and a per-character file inherits whatever an account rotation left in that slot;
-- and the professions line is FOUR strings rather than two (ES-CRAFT-15, below).
--
-- EVERY MONEY-BEARING TABLE THIS PROGRAM ADDED IS LITERAL-BOUNDED BY CONSTRUCTION,
-- which is ceiling 1's binding acceptance criterion and the reason the second file
-- is 5.4 % rather than 40 %. Two of the six new tables carry money at all:
--   * the LEDGER packs thirteen cells — four of them money — into ONE comma-joined
--     string per row, so a row's whole money tuple is a single literal and the table
--     contributes exactly its 1,000-row cap however large the amounts are;
--   * the GOLD SERIES stores one closing balance per bucket, so it contributes
--     19 characters x 258 buckets = 4,902 — a week of hours since the graph's four
--     ranges (owner 2026-09-25) and the ninety days the store always kept, which the
--     30-day range reads the newest month of and the upgrade must not delete. The
--     week is why the store keeps nineteen characters rather than thirty (7,740).
-- Both are under the 5,000-literal bound, and the other four (professions, verify,
-- record, `db.profile.ui`) carry no money cell at all. A later story that adds a
-- copper field to any of them comes back through this budget first; that is what
-- test_savedvars_budget.lua's literal-bound test is for. The packed scan export is the
-- same construction applied to the oldest money table in the file: a thousand rows'
-- prices ride one string.
--
-- THE LOCATION STORE (db.global.locations, Locations.lua), re-measured 2026-09-05 by
-- the same method against the same PUC 5.1.5 luac, as a MARGINAL over a base holding
-- the shared 20,000-id universe: 297 slots at LOCATIONS_MAX_CHARACTERS x
-- LOCATIONS_MAX_KEYS_PER_CHARACTER, which is 0.1 % of the ceiling. Measured at four
-- scales (1, 20 and 40 characters; 9, 300 and 3,000 keys) the slope is EXACTLY 13
-- slots per character and ZERO per row: a character costs its store key, its name,
-- its record clock, its ordinal and the nine per-block clocks, while its rows cost
-- nothing at all — their item ids come from the universe the name index already pays
-- for, their variants are almost always 0 and their quantities are small repeated
-- integers. That is why banking NUMERIC {id, variant, qty} triples rather than
-- "i:2589" key STRINGS is a budget decision and not a style one: the string form
-- would add up to 60,000 fresh literals to a file that has none to give. The run and
-- its generator are recorded in
-- docs/research/savedvars-constant-table-20260905.md section 9. On ceiling 2 the
-- same store is 250,222 values / 248,401 fields, one of the larger terms in the file,
-- which is the clearest single illustration of why one ceiling could never stand in
-- for three.
--
-- THE TWO CRAFTING STRING TERMS (ES-CRAFT-15), counted off the shapes
-- `Professions.lua` and `CraftSchematics.lua` actually write rather than generated,
-- and the one place this program's own account-wide addition stops fitting its own
-- bound.
--
--   1. THE ANNOTATION STRINGS, per captured skill line. ES-CRAFT-14 gave every line
--      two strings beside `recipes` — `qty` (`<key>:<n>` pairs) and `slots` (the
--      keys whose reagent slots are not all pinned). Each is ONE literal per line
--      however many keys it names, which is exactly what PROFESSIONS_MAX_QTY_CHARS
--      (40,000) and PROFESSIONS_MAX_SLOT_CHARS (20,000) buy: both are DERIVED from
--      PROFESSIONS_MAX_RECIPE_CHARS rather than picked beside it, and a 105-key
--      line measured 1,049 `qty` characters, well inside the bound. Raising a
--      bound moves bytes and no slots at all — which is what let
--      PROFESSIONS_MAX_RECIPE_CHARS widen from 840 to the per-CHARACTER id cap in
--      bytes (20,000) without touching this term: one line holds a whole
--      profession off Retail, and the 840 was that cap divided by the line cap.
--      Two literals x 24 lines x one character = 48, and the professions store is
--      in the PER-CHARACTER file, so 48 is where they land. Spec 05 section 12's
--      A12 billed the same strings at 5,760 — 120 characters' worth — because it
--      was written before ruling ESC-01 moved that store out of the account-wide
--      file.
--
--   2. THE OBSERVED-SCHEMATIC STORE (db.global.professions, CraftSchematics.lua) is
--      ACCOUNT-WIDE by construction: four flavors publish no catalog, so a recipe id
--      alone can never be costed there, and a bill of materials has to outlive the
--      character whose profession window published it. THREE literals a row, not the
--      two ES-CRAFT-23's planning note carried — the key, the encoded
--      `<resultItemId>:<qty>|<reagentId>:<n>,...` value, and the recency stamp
--      `<generation>@<characterKey>` in `schematicsSeen`. That third is one string
--      per SWEEP, shared by every row that sweep touched, but a row keeps the stamp
--      of the sweep that last WROTE it and the table holds one entry per stored key,
--      so an account whose rows were refreshed by different sweeps carries up to one
--      distinct stamp per row. Floor: a single stamp. Ceiling: one per row. This is
--      a worst-case budget and bills the ceiling. At
--      PROFESSIONS_MAX_OBSERVED_SCHEMATICS = 2,000 that is 6,006 slots, and 8,012
--      values / 4,006 fields on ceiling 2 (96,144 B at 24 B a field): each row is a
--      keyed string in two maps, and luaval counts the key as a value too, so the
--      store's VALUE count is above its slot count while its FIELD count is below it.
--
-- THE RECOMPUTED TOTAL, stated against ES-WIRE-01's re-measurement rather than the
-- plan's superseded baseline. A12 expected ~239,220 <= 262,143 with both terms in
-- one file; neither half of that survives. Ruling ESC-01 split the terms across the
-- two files, and the account-wide baseline is 437,923 on its own under an old helper
-- (WIRE-01's 437,912 plus the scan envelope's eleven). So the per-character file is
-- 14,232 (5.4 %, fits with 247,911 to spare) and the account-wide file is 443,929 with
-- this store on it — 181,786 past the ceiling. That shortfall splits four ways, one
-- scope each: 175,767 is the overrun issue #429 records (with ES-LOG-13's location
-- store), two more are ES-WIRE-37's prune mark and eleven the envelope's later fields
-- (so the baseline's own current shortfall is 175,780), and 6,006 is this term. The
-- overshoot against the plan is 204,709, and this term is 3 % of it.
--
-- THE GIVE IS PROFESSIONS_MAX_OBSERVED_SCHEMATICS, named here because it is the only
-- lever this program owns on that file and because Constants.lua already reads it at
-- call time so that lowering it is a value change rather than a code change. Its
-- slope is three slots a schematic. The store alone (6,006) is past the program's own
-- 5,000-literal bound on its account-wide addition: 1,664 is the largest cap that
-- bound admits for the store by itself, and 1,140 the largest once verify, record and
-- `db.profile.ui` (1,572 together) are counted with it. What the give CANNOT do is
-- close the pre-existing overrun — zeroing the cap returns 6,000 of 181,786. Whether
-- the cap moves or the bound does is an owner decision and is deliberately not taken
-- here; test_savedvars_budget.lua asserts the gap rather than absorbing it.
--
-- The failure ceiling 1 describes is the worst one in this file: a SavedVariables
-- file that will not compile loses exports, characters, BMAH, the realm registry and
-- the item-name index TOGETHER, with no recovery short of deleting it. That is why a
-- LOGOUT SAFETY NET exists for it (SavedVarsBudget.lua): at PLAYER_LOGOUT, after every
-- collector's flush, it counts the account-wide file's distinct literals exactly the
-- way the compiler does and, past 85 % of 262,143, evicts by a fixed ladder — foreign
-- locale name lists, then flat exports, then packed ones, then the current locale's
-- names — and records and says what it dropped. It moves no cap and touches no
-- consented table; it turns the silent loss of everything into the told loss of the
-- cheapest thing to re-create.
--
-- POOL MODEL, stated because it is the one place this number could be argued. The
-- inventory rows cost NOTHING PER ROW — their item ids come from the same universe
-- the name index already pays for and their counts are small repeated integers — so
-- a character costs eight slots of identity (its key, its name, its gold balance and
-- five stamps) whether it carries 0 rows or 3,000. That is the FLOOR. The ceiling is
-- an account whose 120 alts hold 360,000 DISTINCT item ids between them, which adds
-- 360,000 slots (measured at three scales; the slope is exactly 3,007 per character)
-- and takes the file to 799,185. Both bounds are worst cases AT the caps, not
-- expected states: eight filled buckets needs an account played in eight client
-- languages that met ITEM_NAMES_MAX distinct items in each, and 60,000 live auctions
-- needs 120 alts holding 500 apiece. At realistic volumes nothing overflows. The
-- rule this block states — treat these caps as ONE budget and change them against
-- the sum — is a worst-case rule.
--
-- Still UNVERIFIED, and deliberately not claimed: that WoW's own loader compiles a
-- SavedVariables file as a single chunk the way `luac` does. The client is not
-- testable from here; Scanner.lua asserts it and every measurement above assumes it.
--
-- The location store is the one economy-suite table that is NOT in the second file,
-- and the reason is that it is account-wide by construction: the helper drains it
-- per character out of one account file, keyed exactly as db.global.characters is,
-- and the ruling moves PER-CHARACTER data. At 297 slots it also does not need the
-- lever.
--
-- THE LOCAL-FIRST STORES (the in-game overhaul, owner 2026-09-25). Ten stores the
-- in-game menus keep so they work on their own, each bounded by a cap in Constants.lua's
-- local-first block and none read by the helper, and the two a STANDALONE install keeps
-- (owner 2026-09-29: `localLedger`, Ledger.lua, at MAX_LEDGER_LOCAL_ROWS, and
-- `global.localScanPrices`, Scanner.lua's LOCAL_SCAN_KEEP sweep summaries at WoW
-- Forever's per-sweep cap, a pair a row), which the helper skips unread. MEASURED, not
-- sloped:
-- test_savedvars_budget.lua builds each at its caps in the shape its module writes,
-- every literal distinct, and counts it with the exact counters — the logout net's own
-- Estimate for slots, luaval's rule for values and fields, WoW's own layout for bytes
-- (support/savedvars_budget.lua's `localFirstStores`). Each figure is standalone, its
-- entry key included: an upper bound on what the store adds to its file. A `player`
-- store is never evicted and refuses a write past its caps; a `cache` is re-creatable.
-- Beside them, billed the same way, the post lane's own `bookkeeping` (AHPost.lua's
-- pending log and running totals, AH_ACTION_LOG_MAX and AH_POST_LISTED_MAX rows): not
-- the player's and not re-creatable, bounded by that lane and never a rung. And the live
-- lanes' four (owner 2026-10-14), none read by the helper either: a guildmate's scan
-- (`global.peerPrices`, PeerPrices.lua), PEER_KEEP_MARKETS markets of the most pairs one
-- transfer carries — PEER_MAX_PARTS parts of PEER_PART_BYTES at two bytes a row, 92,000
-- — a re-creatable cache on the net's rung 6; the screen lane's record of what it drew
-- (`global.screenSent`, ScreenExport.lua, SENT_KEEP stamps), its own bookkeeping; and
-- the two switches the player sets, `/bbb peers` and `/bbb screen`.
--
--   store                       file       class    slots     values / fields       bytes
--   global.shopping.lists       account    player   1,713      2,062 / 1,806      131,140
--   profile.warehouse           account    player     765      2,508 / 1,304       32,751
--   profile.auctioning          account    player      17         18 / 9              268
--   global.auctioningTerms      account    cache    6,023      6,062 / 3,031      208,031
--   global.ahActions            account    bookk.   1,814      4,210 / 2,205       68,429
--   global.dashboard            account    cache      153        206 / 103      3,690,572
--   profile.dashboard           account    player       5          6 / 3               96
--   global.localScanPrices      account    cache      272        322 / 281      9,605,131
--   global.peerPrices           account    cache      107        118 / 105      3,865,983
--   global.screenSent           account    bookk.      17         18 / 9              542
--   global.peerPricesEnabled    account    player       2          2 / 1               33
--   global.screenExportEnabled  account    player       2          2 / 1               35
--   craftQueue                  character  player     332        906 / 503         11,249
--   craftKnown                  character  cache       77        194 / 97         482,064
--   vendorPrices                character  cache      604        606 / 303         12,361
--   vendorHistory               character  player   1,974      1,978 / 1,971      168,472
--   localLedger                 character  player   5,935      7,800 / 6,932      907,471
--
-- WITH THEM, file by file. The per-character file is 23,154 slots (8.8 %), 30,999 /
-- 27,105 nodes and 1,996,793 B (11.9 % of the stated 16 MiB): inside every gate. The
-- account-wide file gains 15,534 / 8,858 nodes and 17,603,011 B, 9,605,131 of them the
-- standalone sweep summaries and 3,865,983 a guildmate's scan — WoW Forever's is
-- 4,222,684 values under an old helper (52.8 %) and 3,381,174 under a new one, and
-- 108,142,819 B under a new helper (64.5 % of the desktop's read cap): inside both gates.
-- On ceiling 1 the account-wide addition is 10,890 slots, 2,504 of them the player's own
-- (never dropped), 6,555 re-creatable caches the logout net drops LAST
-- (SavedVarsBudget.lua's rungs 6 and 7) and 1,831 the post and screen lanes'
-- bookkeeping, which it never drops; the pre-existing overrun above is unchanged in kind.
-- These figures sit BESIDE the file totals itemized in the ceiling-2 block, never in
-- them: desktop/src-tauri/src/savedvars.rs's parity test generates the file those
-- totals name, and the helper reads none of these keys.
--
-- LEVERS, COSTED AGAINST THE MEASUREMENT ABOVE so the choice is a decision rather
-- than a search:
--   A  MAX_NAME_LOCALES 8 -> 6 (Names.lua)      -40,002  (20,001 per surplus bucket)
--   B  ITEM_NAMES_MAX, per 1,000 ids cut        -10,000  (MAX_NAME_LOCALES + 2 per id)
--   C  the second SavedVariables file           -18,533  (this program's whole share)
--   D  the packed scan export (a new helper)    -79,735  (the flat term less its sweeps)
-- A and B are twins of desktop constants (savedvars.rs MAX_NAME_LOCALES /
-- MAX_ITEM_NAMES) and have to move with them, and both cost the player shipped data:
-- A needs a one-time bounded prune of the surplus buckets, B keeps only the lowest
-- ids. C and D cost neither — D costs a helper that reads the shape, and an install
-- whose helper has not said so keeps the flat line. And the honest reading of the
-- four: NEITHER locale lever reaches the overrun — closing the baseline's 175,780 with
-- B alone means keeping 2,422 item names of 20,000 — and D, the largest, closes under
-- half of it, because the overrun's other drivers are the owned-auction money pools
-- (60,000 buyouts, 60,000 bids) and the name index, which no export shape touches.
-- A follow-up that means to fix it has to bucket those money literals or lower a
-- money-bearing cap; that decision is the owner's and is not taken here.
--
-- The generator is not committed as a gate, because the measurement cannot be one:
-- the Lua suite runs on LuaJIT, whose bytecode format and limits are not these, and
-- the run compiles a 30 MB file. What IS committed is the record beside it and two
-- tripwires: test_collectors.lua's
-- the_constant_table_terms_the_scan_measurement_omitted re-derives every ceiling-1
-- term above from the LIVE caps through the per-unit slopes the runs established,
-- and addon/tests/test_savedvars_budget.lua does the same for ceilings 2 and 3 and
-- gates all three — so neither a moved cap nor a stale comment survives a suite run.
-- Both read one model, addon/tests/support/savedvars_budget.lua, because two copies
-- of a budget is the drift they exist to catch.
--
-- BYTE SIDE, for ceiling 3, against the stated 16 MiB bound. WoW serializes one cell
-- per line, so a file's size tracks its field count at a conservative 24 B per line
-- (the numeric rows measure ~17 B; the item-name and packed-ledger lines run 40-90) —
-- EXCEPT the packed export's chunks, one field and a thousand rows of text each, which
-- are billed per ROW: 33 B of row text and 18 B of summary pair, measured on the
-- 2026-09-22 run's widest values. MoP Classic's account-wide file is 80,884,272 B at
-- the documented caps under an old helper and 83,266,032 B under a new one; WoW
-- Forever's is 89,471,448 B and 90,539,808 B, the largest reading here and 54 % of the
-- desktop's read cap. The mailbox readings are 4,331,520 B of each. THE PACKED EXPORT TRADES BYTES FOR SLOTS AND NODES: Forever's
-- aggregate holds three packed sweeps where an old helper's file holds one flat one, so
-- at the billed worst case the three are 18,374,784 B against the flat sweep's
-- 17,306,424 — while they are 408 times smaller in slots and 1,217 times in values. On
-- the run's realistic market (20,000 items a sweep, 29.99 B a row) three packed sweeps
-- measure 11.7 MB against one flat sweep's 14.8 MB. The second
-- file is 377,880 B (2.3 % of the bound). A fully populated character is ~310 KB, and
-- ~336 KB with a full mailbox reading beside it, so 120 of them are ~40 MB of any of
-- those totals on their own. The account-wide file is
-- therefore past this ceiling too under either helper, for the same pre-existing
-- reason it is past ceiling 1, and this program's own account-wide addition is
-- 137,976 B of it, ES-CRAFT-15's schematic store included. This is the ceiling that
-- fails with NO message at all, which is why it is estimated and gated rather than
-- described.
--
-- INSTRUCTIONS, the assumed working budget the scan export is held to
-- (test_savedvars_budget.lua's ceiling-4 cases; 262,143, a budget and not a PUC limit):
-- the flat shape's 40,000 rows of cells measure 207,500, and billing its summary at an
-- item a row adds three instructions an item, 327,500 in all — over the budget on an
-- old helper's worst case; the packed shape at Forever's three sweeps is 749.
--
-- So a raised cap anywhere spends headroom the others are also spending.
-- Evicting ACROSS collectors would bound the sum properly, but it is a policy
-- choice about whose data to sacrifice; it is deliberately not attempted here,
-- beyond the logout safety net's fixed ladder of re-creatable tables above.
-- Until then, treat these caps as ONE budget and change them against the sum.

-- Distinct characters retained in db.global.characters: the table grows a key per
-- <regionToken/normalizedRealm/charName> for every alt ever logged in (across
-- realms, factions and special modes). Beyond the cap the least-recently-captured
-- alts are pruned, never the current character.
BBB.CHARACTERS_MAX = BBB.CHARACTERS_MAX or 120

-- Distinct market keys retained in db.global.bmah. This was the one table with no
-- eviction path at all: listings were capped per key, the KEY SET was not, and
-- nothing but an explicit market revocation ever removed one — so an account that
-- plays many realms accumulated snapshots until the parser ceiling above stopped
-- every lane. Pruned oldest-snapshot-first by PruneBmahKeys, mirroring
-- PruneCharacters.
BBB.BMAH_MAX_KEYS = BBB.BMAH_MAX_KEYS or 200

-- Market lines /bbb bmah prints before it summarises the rest. Not a storage cap —
-- every key stays on disk and in the count above the list; this bounds one chat
-- BURST, since 200 lines is a scrollback wipe rather than a diagnosis.
BBB.BMAH_STATUS_MAX_LINES = BBB.BMAH_STATUS_MAX_LINES or 10

-- The twin of the cap above, for /bbb characters. Same job and the same reason:
-- CHARACTERS_MAX retains 120 alts, and a printer that named one line each would
-- answer a diagnostic question by wiping the player's scrollback.
BBB.CHARACTERS_STATUS_MAX_LINES = BBB.CHARACTERS_STATUS_MAX_LINES or 10

-- Fail-closed, like the region and realm identities beside it: a capture keyed
-- "<region>/<realm>/Unknown" would upload as though it were a real character, and
-- would also make two different characters share one RAM-state owner key inside the
-- collectors. An unnameable character is an unresolved identity boundary.
--
-- Through Constants' GetPlayerName, like the region and realm halves of the same key,
-- and it is `/bbb characters` that paid for the truthiness probe this replaces.
-- GetCharacterKey reaches here for its third component, and PrintCharacterStatus
-- resolves that key AFTER printing its tracked-count line — inside Core's slash
-- handler, which AceConsole does NOT wrap. So a client where another addon had left
-- a table over UnitName printed exactly one line and then died, giving a truncated
-- answer to the player asking why nothing had been captured. A name this client
-- cannot read is the unresolved boundary below, reached the same way whether the
-- global is absent, uncallable or throwing.
local function playerName()
    local name = BBB:GetPlayerName()
    if type(name) ~= "string" or name == "" then return nil end
    return name
end

-- Display realm name (with spaces), distinct from the normalized realm that
-- Constants:GetRealmName returns and that keys the price data — falling back to the
-- normalized spelling when the client cannot answer, so a caller always gets a name.
--
-- The spelling comes from Constants.lua's GetDisplayRealmName, the shared accessor
-- over `_G.GetRealmName` (feature-detected, pcall'd, empty-or-blank refused), and
-- deliberately not from a local probe of the global: this helper used to read it on
-- truthiness, so a non-callable or raising global — another addon assigning over it,
-- the same accident the clock accessors guard against — raised out of `/bbb bmah` and
-- out of the Black Market snapshot write. Two accessors with the same job and
-- different hardening is how that regenerates, so this one composes over the other.
-- Feature-detected all the same: Constants.lua loads first in every TOC, but a
-- scoped copy of the addon table in the tests may not carry it.
function BBB:GetRealmDisplayName()
    local r = self.GetDisplayRealmName and self:GetDisplayRealmName()
    return r or self:GetRealmName()
end

-- "<regionToken>/<normalizedRealm>/<charName>", or nil when any of the three parts
-- is unresolved. Every part is fail-closed and for the same reason: a key that
-- authorizes a capture must never inherit a display placeholder. regionToken comes
-- from GetUploadRegionKey (never GetRegionKey, which carries a display "US"
-- fallback) and keeps SoD-/HC- prefixes so Season-of-Discovery / Hardcore
-- characters key separately; the realm comes from GetUploadRealmName (never
-- GetRealmName, which renders "UnknownRealm").
--
-- `name` is an optional pre-resolved third component, for the ONE caller that also
-- has to store the value: EnsureCharacterEntry read the name twice — once through
-- here for the key, once for `entry.name` — and two independent client reads of the
-- same fact can disagree. The desktop requires a bounded non-empty name and drops the
-- WHOLE character record without one (savedvars.rs character_identity), so a second
-- read that came back empty produced a correctly-keyed record the helper silently
-- refuses. Same single-read doctrine EnsureCharacterEntry already states over
-- UnitLevel, where a second call could disagree with the one the decision was made
-- on. Every other caller passes nothing and this resolves it, exactly as before.
function BBB:GetCharacterKey(region, name)
    region = region or self:GetUploadRegionKey()
    if not region then return nil end
    local realm = self:GetUploadRealmName()
    if not realm then return nil end
    name = name or playerName()
    if not name then return nil end
    return region .. "/" .. realm .. "/" .. name
end

-- Whether a stored character record belongs to a character that was deleted and
-- recreated under the same name: its stored level is above the live one, and WoW has no
-- de-levelling. EnsureCharacterEntry states the rule and its two caveats where it
-- replaces the record; it is published here so every other store keyed the same way
-- (Locations.lua's record, which a login sweep reads before any collector has replaced
-- this one) applies the SAME test rather than a copy of it. `level` is the live
-- UnitLevel the caller already read. Inert where either level is absent.
function BBB.CharacterRecordRecreated(entry, level)
    local storedLevel = type(entry) == "table" and tonumber(entry.level) or nil
    level = tonumber(level)
    return (storedLevel and level and level > 0 and level < storedLevel) and true or false
end

-- Upsert the identity block for the current character and return the entry so a
-- collector can set its own field(s). Every collector calls this first, which
-- also stamps capturedAt from the server clock.
--
-- `allowLocalOnly` (Gold.lua passes true): when full character collection is off
-- but local-only gold capture is on, the entry is still created so a MINIMAL gold
-- row (identity + gold + timestamp) can be written. Inventory/OwnedAuctions call
-- WITHOUT the flag, so they stay gated on full collection — a local-only row never
-- gains inventory/itemId/auction payload fields.
function BBB:EnsureCharacterEntry(allowLocalOnly)
    local region = self:GetUploadRegionKey()
    -- The WoW Forever ruleset re-check every persisted key takes (Bridge.lua
    -- `ConfirmRulesetKey`). The region above is read live, so what this catches is the
    -- SESSION keyed under an earlier reading: a Hardcore character first read as a
    -- normal ruleset has its collectors wired and its realm registered as normal
    -- Forever, and the first capture after the client reports Hardcore is where that
    -- is noticed and the session re-keyed. Refused on this call either way; the next
    -- capture writes under the identity the reset settled.
    --
    -- AHEAD OF THE CONSENT GATE, so every capture asks, not only one this tier would
    -- write: a Hardcore region opens no character lane, and a check placed after that
    -- refusal would never see the flip it exists for. Feature-detected like the other
    -- cross-file reads here.
    if region and type(self.ConfirmRulesetKey) == "function"
        and not self:ConfirmRulesetKey(region) then
        return nil
    end
    local fullCollection = self:CharacterCollectionAllowed(region)
    local allowed = fullCollection
        or (allowLocalOnly and self:LocalGoldCaptureAllowed(region))
    if not region or not allowed then return nil end
    -- Identity is fail-closed on all three axes; GetCharacterKey returns nil unless
    -- region, realm AND character name all resolve, so a record can never be keyed
    -- or stamped with a display placeholder.
    --
    -- Through `self`, like the consent gate above and the normalized realm below.
    -- These reads used to go through the file upvalue while the decision that
    -- AUTHORIZED them went through the dispatched object, which is one table only
    -- because Core registers BBB itself as the AceAddon object — the coincidence
    -- OwnedAuctions already refuses to rest its own store on. Namespace CONSTANTS
    -- (BBB.SV_SCHEMA, BBB.version) stay on BBB: they are the addon's statics, not
    -- answers about the character in front of it.
    --
    -- Read ONCE and reused for both the key and the stored field. Two reads could
    -- disagree, and the failure was asymmetric: the key resolved from the first while
    -- `entry.name` took the second, so a client that stopped answering between them
    -- wrote a correctly-keyed record with no name — which the desktop drops entirely
    -- (savedvars.rs requires a bounded non-empty `name`), silently, for as long as the
    -- record is never rewritten. Failing closed here instead costs the capture, which
    -- is what an unnameable character has always cost: GetCharacterKey refuses the
    -- same value on the same grounds.
    local name = playerName()
    if not name then return nil end
    local key = self:GetCharacterKey(region, name)
    if not key then return nil end
    local realm = self:GetUploadRealmName()
    -- GlobalTable, not `or {}`: AceDB's copyDefaults fills a MISSING key but leaves
    -- a pre-existing truthy non-table scalar (a hand-edited or partially recovered
    -- file) uncoerced, and the write below then throws inside a safecalled handler
    -- that swallows it — the lane just stops, with no error and no in-game signal.
    local chars = self:GlobalTable("characters")
    if not chars then return nil end
    local entry = chars[key]
    -- Through the accessor, which validates the value against the wire contract
    -- (positive safe integer) rather than copying whatever AppData.lua assigned.
    local generation = self:CollectionGeneration()
    -- Read live ONCE, before the replace decision, and reused by the level stamp
    -- below: the recreated-character check needs it and a second UnitLevel call could
    -- disagree with the one the decision was made on.
    --
    -- Through ClientCall, whose single-value form matters HERE specifically: the probe
    -- it replaces passed every return UnitLevel made straight into tonumber, so a
    -- client answering a second value would have it read as tonumber's base. And a
    -- raise cost far more than a level — this line sits above the whole identity
    -- stamp, so an uncallable global took capturedAt, faction, gameVersion and the
    -- gold row with it and left no record at all. Unreadable now means the record
    -- lands without a level, which is what an absent UnitLevel already meant.
    local level = tonumber(BBB.ClientCall(_G.UnitLevel, "player"))
    -- A character can be deleted and RECREATED under the same name on the same realm,
    -- and this key carries no identity token — so the new character lands on the dead
    -- one's record and INHERITS its bank rows: every live-read field is overwritten,
    -- but seedBankCacheFromStored keys only on `includesBank`, so the dead
    -- character's bankCount cells are reconstructed and re-emitted as fact. WoW has no
    -- de-levelling, so a level that went DOWN is the cheapest proof available that
    -- this is a different character — and it needs no new stored identifier, unlike a
    -- UnitGUID stamp, which would put an account-linked id into a file the desktop
    -- uploads from. Inert where `entry.level` is absent (a first capture, or a record
    -- downgraded to the local-only gold tier, which nils it below), so it cannot
    -- false-positive there.
    --
    -- THE BLAST RADIUS IS THE WHOLE RECORD, not the bank cache this check is aimed at.
    -- The reset below replaces `chars[key]` outright, so `gold`, the mail-gold trio
    -- (Mail.lua — refreshable only at a mailbox), `inventory` and the owned-auction
    -- ledger (only at an auction house) go with it, and only the fields the CALLING
    -- collector rewrites on this same upsert come back at once. `capturedAt` is
    -- re-stamped on that same call, so nothing downstream can see that a record just
    -- lost fields — it reads as freshly dated.
    --
    -- That is the deliberate direction rather than an oversight: on a TRUE positive
    -- every one of those fields belongs to the character that was deleted, and
    -- narrowing the reset to the bank cells would hand the new character the dead
    -- one's gold and ledgers — corruption the desktop and the server cannot detect,
    -- where the full wipe is loss each collector repairs at the surface it needs.
    --
    -- Two caveats remain: a global level squish would trip it, paying that cost across
    -- an account's alts; and a level-1 character recreated at level 1 is not caught,
    -- which by construction has no bank stock to inherit.
    local recreated = BBB.CharacterRecordRecreated(entry, level)
    -- `type(entry) ~= "table"`, not `not entry`: a hand-edited or partially recovered
    -- file can leave a truthy SCALAR under this key, and indexing a number or a
    -- boolean throws inside a safecalled handler that swallows it — the whole
    -- character lane then stops with no error and no in-game signal. Same heal
    -- GlobalTable applies one level up.
    if type(entry) ~= "table" or entry.collectionGeneration ~= generation or recreated then
        -- The location record under the same key (Locations.lua) is the dead
        -- character's too, and it is the one reading a login sweep carries forward
        -- without a live read: its bank blocks would be re-published as this
        -- character's stock until it first opened a bank. Locations.lua applies the
        -- same rule while this record still carries the dead level; this is the half
        -- for a collector that replaces it first, and Locations decides whether the
        -- stored record is still the dead one's. Contained, because a raise here
        -- would cost the capture that called. A generation change needs no twin: a
        -- location record from another grant is never seeded.
        if recreated and type(self.DropInheritedLocationRecord) == "function" then
            pcall(self.DropInheritedLocationRecord, self, key)
        end
        -- A generation is the account/consent boundary granted by the helper.
        -- Replace the whole record before a partial collector writes so fields
        -- captured under an older grant cannot be relabeled and uploaded.
        entry = {}
        chars[key] = entry
    end
    entry.region = region
    entry.realm = self:GetRealmDisplayName()
    entry.normalizedRealm = realm
    entry.name = name
    -- Through the UPLOAD accessor, which answers nil where the key-component one
    -- substitutes "Neutral" (Constants.lua states the pair). A genuine Neutral is a
    -- fact worth uploading; an unreadable UnitFactionGroup is not a faction at all,
    -- and on a pre-MoP Classic client it is an impossible one that the wire enum
    -- (Alliance|Horde|Neutral) accepts without a murmur and the server then ingests.
    --
    -- WRITTEN ONLY WHEN THE CLIENT ANSWERED, the shape the level stamp below uses,
    -- and not `entry.faction = <maybe nil>`: assigning nil in Lua DELETES the key, so
    -- the unreadable case would erase a faction the record had already established
    -- correctly — and the desktop drops a character record with no faction outright
    -- (savedvars.rs matches the enum). A faction does not change under a player, so
    -- the last readable answer is the best available evidence; a record that has never
    -- had one carries none, which is the same fail-closed refusal the region, realm
    -- and name axes produce. Either way the next readable capture overwrites it, so a
    -- real faction change lands on the first capture that can see it.
    local faction = self:GetUploadFaction()
    if faction then entry.faction = faction end
    entry.gameVersion = self:GetGameVersion()
    entry.collectionGeneration = generation
    -- On-disk shape version, a NAMED field so a helper that predates it ignores it.
    -- The positional tuples inside this envelope are read with an exact-length
    -- parser, so without this an arity change would drop every row silently and the
    -- reader could not tell "an older addon omitted this" from "a newer addon
    -- changed it".
    entry.svSchema = BBB.SV_SCHEMA
    -- Which ADDON build produced this record (#143), at the same envelope level
    -- Scanner.lua stamps it on a scan export. Client metadata rather than
    -- character data, so — like gameVersion — it is stamped under BOTH tiers: a
    -- minimal local-only gold row still came from a specific addon build.
    -- Helpers that predate the field ignore it; every SavedVariables reader pulls
    -- keys by name, so an unread key is inert rather than an error.
    entry.addonVersion = BBB.version

    -- Level/class are FULL-collection metadata only: the local-only gold tier is
    -- a MINIMAL row (identity + gold + timestamp), so under it they are skipped —
    -- and cleared, in case this entry was downgraded from a full-collection grant
    -- within the same generation. The inventory/auction PAYLOADS are cleared for the
    -- same reason and with the same two lines. Core's ApplyCollectionPolicy already
    -- strips them, but it is a single STARTUP step: a downgrade whose policy apply was
    -- skipped, threw, or ran before the record existed left a full-collection payload
    -- sitting under a row the tier says is identity + gold + timestamp. This is the one
    -- funnel every collector goes through, so clearing here makes the minimal row
    -- minimal by construction rather than by a startup step having run, and costs
    -- nothing on a row that never held them.
    --
    -- WHAT THE ELSE-ARM DELIBERATELY DOES NOT CLEAR: the mail-gold trio
    -- (mailGold/mailGoldAt/mailGoldTruncated). Mail gold IS gold (#325) — the copper
    -- waiting in a mailbox is the same character's money as the copper in their bags —
    -- so it belongs to the tier this arm DEFINES rather than to the payload the arm
    -- strips, and Mail.lua passes allowLocalOnly exactly as Gold.lua does. Core's
    -- ApplyCollectionPolicy makes the same omission for the same reason. Said out loud
    -- because the arm below is an ENUMERATION, and an enumeration is precisely where a
    -- field goes missing silently: reading it, "mailGold is absent" and "mailGold was
    -- forgotten" look identical. The mailbox's ITEM reading (`mail`, Mail.lua) is the
    -- opposite case and IS cleared: items are inventory, not gold.
    if fullCollection then
        if level and level > 0 then entry.level = level end
        -- One of two probes in this addon whose answer is not the global's FIRST
        -- return (Names.lua's build stamp is the other) —
        -- UnitClass answers (localized, token, id) and only the token is portable — so
        -- it takes ClientCallAll and destructures position 2 where it really is,
        -- rather than selecting past a wrapper. `ok` is deliberately not tested: a
        -- refusal yields no returns at all, so `class` is nil and the type guard below
        -- (which has to stand anyway, for a client answering a non-string) refuses it
        -- on the same line it always did. A raise here used to abort between the level
        -- stamp above and capturedAt below — a half-written record, which is worse
        -- than the classless one an absent UnitClass has always produced.
        local _, _, class = BBB.ClientCallAll(_G.UnitClass, "player")
        if type(class) == "string" then entry.class = class end
    else
        entry.level = nil
        entry.class = nil
        entry.inventory = nil
        entry.auctions = nil
        entry.mail = nil
    end

    -- OMIT rather than store a 0. The wire requires a positive integer, and the
    -- desktop skips the WHOLE character record on a non-positive capturedAt — so an
    -- `or 0` fallback did not fail loudly, it deleted the character from the lane.
    -- Cleared (not left stale) when the clock is unavailable: a timestamp from the
    -- previous capture would label data captured now, which is a worse record than
    -- none. Both GetServerTime and time() exist on every supported client, so this
    -- is a shape guarantee rather than a reachable path.
    entry.capturedAt = self:ServerNow()

    self:PruneCharacters(key)
    return entry
end

-- Withdraw this character's records under the NORMAL WoW Forever key once the client
-- positively reports Hardcore (Constants.lua `ForeverRulesetHardcore`): the account
-- record (`characters`) and its locations block (`locations`, Locations.lua), both
-- keyed `<REGION>/<Realm>/<Name>`.
--
-- THE WHOLE RECORD, not only what this session wrote, and the game is why that is
-- safe. A Forever name is unique within its region across every ruleset (Blizzard,
-- "Create a Name of Your Own"), and a character never moves INTO Hardcore — it can
-- only leave it on death. So a record under this name's normal key, on a client now
-- reporting Hardcore, is this Hardcore character's data filed under the normal
-- market: its gold, bags and locations captured while the reading said normal, which
-- the helper would upload as a normal Forever character. The Hardcore-keyed record is
-- never withdrawn; no lane reads one. Published for Core's `ResetRulesetIdentity`.
function BBB:RetractRulesetCharacter()
    if type(self.ForeverRulesetHardcore) ~= "function" or not self:ForeverRulesetHardcore() then
        return
    end
    local region = self:GetUploadRegionKey()
    local base = type(region) == "string" and region:match("^HC%-(%u%u)$") or nil
    if not base then return end
    local key = self:GetCharacterKey(base)
    if not key then return end
    local g = self.db and self.db.global
    if type(g) ~= "table" then return end
    if type(g.characters) == "table" then g.characters[key] = nil end
    if type(g.locations) == "table" then g.locations[key] = nil end
end

-- A record's observation stamp as an ORDERABLE number, with the whole non-finite set
-- normalized to the oldest position (0). Every one of these comes straight off disk,
-- where a hand-edited or partially recovered file can leave `0/0` or `1/0`: tonumber
-- hands both straight back, so the bare `or 0` the pruners used to carry never fired
-- for either. NaN then compares false in both directions — it reports itself EQUAL to
-- every real stamp — and an infinity compares greater than all of them.
--
-- The two PRINTERS over these same tables have applied this rule for a while (see
-- PrintCharacterRoster and PrintBmahStatus, which call it out at each site); the two
-- PRUNERS did not, which is the path where the value decides what is DELETED. An
-- infinity there can only ever be chosen as the eviction victim by being the first key
-- `pairs` happens to yield, so it pinned its slot permanently and a genuine record was
-- evicted in its place. Sorting an undatable record oldest puts it where both printers
-- already show it and where the retention rule can reach it.
--
-- SHARED, not a file local, and that is the correction rather than a convenience. The
-- rule was introduced here because four of its six sites are here, and the comment above
-- was written as though it covered all six — while Scanner's PruneExports and Bridge's
-- PruneRealms, out of reach of a local, kept the bare `or 0` it replaces. PruneExports is
-- the worse of the two: it feeds the value to a `table.sort` comparator, where a NaN is
-- not merely mis-ordered but reports itself EQUAL to every real stamp while those are
-- strictly ordered among themselves — a non-transitive comparator, which is arbitrary
-- eviction at best and `invalid order function for sorting` at worst. Bridge's twin uses
-- a linear min-scan (milder: the poisoned row pins its slot rather than mis-ordering the
-- others) and is still to be converted. Dot-declared like BBB.LocaleLabel, since it
-- reads a record passed to it rather than the addon table.
--
-- Declared ABOVE its four in-file call sites: a `local` referenced from a function
-- defined earlier in the file resolves to a nil global instead.
local function normalizeStamp(record, field)
    local at = tonumber(type(record) == "table" and record[field])
    if not at or at ~= at or at >= math.huge or at <= -math.huge then return 0 end
    return at
end
BBB.NormalizeStamp = normalizeStamp

-- Bound db.global.characters to BBB.CHARACTERS_MAX entries, evicting the
-- least-recently-captured alts first and NEVER the current character (`keepKey`).
-- Runs on every capture upsert so the table can never grow without limit.
function BBB:PruneCharacters(keepKey)
    local chars = self:GlobalTable("characters")
    if not chars then return end
    -- A CEILING, so an unreadable one reads as the shipped 120 (BBB.StoredBound,
    -- Constants.lua). This note used to say the read was deliberately unhardened, on
    -- the argument that a NaN here is reachable only by an actor who can already
    -- replace any function in this file, so a per-site guard was not worth its lines.
    -- The shared reader retired the cost half of that argument; the hazard half was
    -- always real — `n > nan` is false, so the eviction loop never runs and the table
    -- grows without limit, into the all-or-nothing parser and constant-table ceilings
    -- the AGGREGATE BUDGET block above describes. Same reader now at PruneBmahKeys and
    -- at both status-line bounds.
    local cap = BBB.StoredBound(BBB.CHARACTERS_MAX, 120)
    local n = 0
    for _ in pairs(chars) do n = n + 1 end
    while n > cap do
        local oldestKey, oldestAt
        for k, v in pairs(chars) do
            if k ~= keepKey then
                local at = normalizeStamp(v, "capturedAt")
                if not oldestKey or at < oldestAt then
                    oldestKey, oldestAt = k, at
                end
            end
        end
        if not oldestKey then break end -- only the current character remains
        chars[oldestKey] = nil
        n = n - 1
    end
end

-- Bound db.global.bmah to BBB.BMAH_MAX_KEYS market keys, evicting the
-- least-recently-scanned snapshot first and NEVER the key just written
-- (`keepKey`). Runs on every BMAH capture, the same shape PruneCharacters uses on
-- every character upsert, so the key set can never grow without limit.
function BBB:PruneBmahKeys(keepKey)
    local bmah = self:GlobalTable("bmah")
    if not bmah then return end
    -- A CEILING, read through the shared rule for the reason PruneCharacters states.
    local cap = BBB.StoredBound(BBB.BMAH_MAX_KEYS, 200)
    local n = 0
    for _ in pairs(bmah) do n = n + 1 end
    while n > cap do
        local oldestKey, oldestAt
        for k, v in pairs(bmah) do
            if k ~= keepKey then
                local at = normalizeStamp(v, "scannedAt")
                if not oldestKey or at < oldestAt then
                    oldestKey, oldestAt = k, at
                end
            end
        end
        if not oldestKey then break end -- only the current market remains
        bmah[oldestKey] = nil
        n = n - 1
    end
end

-- ── AUCTION_HOUSE_SHOW event fan-out ────────────────────────────────────────
-- AceEvent stores exactly one callback per (addon, event); Scanner (manual hint)
-- and OwnedAuctions both need AUCTION_HOUSE_SHOW. Collectors owns the single
-- AceEvent registration and dispatches to any number of listeners.
-- Listener LISTS persist across a disable/enable cycle on purpose: they are the
-- addon's own data, not a claim about AceEvent's state. Nothing here caches WHETHER
-- a registration is live — see AddEventListener for why that distinction is the
-- whole point.
BBB._eventListeners = BBB._eventListeners or {}

-- `priority` (default 0) makes dispatch ORDER contractual rather than a side effect
-- of the order Core:OnEnable happens to wire the collectors in. Lower runs first;
-- equal priorities keep registration order. It exists because ordering here is
-- load-bearing: on a Classic auction-house visit the SCANNER is the
-- throttle-sensitive consumer — it must reach CanSendAuctionQuery before anything
-- else spends the visit's first auction-query slot, or its automatic crawl misses
-- and falls into a retry on every single visit — while the owner list is not
-- time-critical at all. OwnedAuctions therefore registers at 10 even though
-- Core wires it first.
function BBB:AddEventListener(event, method, priority)
    local list = self._eventListeners[event]
    if not list then
        list = {}
        self._eventListeners[event] = list
        -- The modern-auction-house cue rides this fan-out rather than registering an
        -- event of its own, and it is seeded HERE — when the list is created —
        -- deliberately.
        --
        -- It belongs to no collector, so it has no Init to be wired from; a file-load
        -- registration would be the alternative, and that is wrong: a registration
        -- asserted ONCE at file load never re-asserts. AceAddon's :Disable()
        -- unregisters every event the addon holds while these tables survive in
        -- memory, which is precisely the failure the comment below
        -- AddEventListener's dedupe describes.
        --
        -- Riding the list fixes that. Whichever lane creates this list, every such call
        -- re-asserts the registration through the line at the bottom of this function,
        -- and one creates it on every flavor: the post lane, the dock, the coordinator
        -- and the cancel lane all listen for AUCTION_HOUSE_SHOW on all of them.
        --
        -- WHERE THE CUE SAYS NOTHING. On Retail the list IS created, this cue IS
        -- seeded and the event IS dispatched, and the cue stays inert one line down in
        -- OnAuctionHouseModernCue: the predicate it opens on, IsAuctionHouseScannable,
        -- ships with Scanner.lua, which that client does not load, so the cue returns
        -- before it says anything.
        --
        -- Priority 30 puts it behind AuctionTab's 20, so the panel has had its chance
        -- to build before anything is said about its absence.
        if event == "AUCTION_HOUSE_SHOW" then
            list[1] = { method = "OnAuctionHouseModernCue", priority = 30 }
        end
    end
    -- The LIST is deduped — a repeated Init* (an AceAddon enable cycle, or a
    -- defensive re-init) must not append the same method again, or one event runs
    -- the handler twice: two owner-list requests per auction-house visit, two logout
    -- flushes at VM teardown.
    --
    -- A repeat that names a DIFFERENT priority is HONOURED, not discarded. Priority is
    -- the whole reason this list is not registration-ordered, so keeping the first
    -- value silently would make dispatch order depend on which call site ran first —
    -- the exact accident the argument exists to remove, and it would fail in the
    -- quietest possible way (the scanner losing its claim on the visit's first query
    -- slot looks like a flaky client, not like a bug). A changed priority is a remove
    -- and a fresh sorted insert, so the ordering rule below stays the single source of
    -- truth for placement. Same-priority repeats stay a no-op, so a disable/enable
    -- cycle still cannot reshuffle anything.
    local wanted = tonumber(priority) or 0
    local listed = nil
    for i, listener in ipairs(list) do
        if listener.method == method then
            listed = i
            break
        end
    end
    if listed and list[listed].priority ~= wanted then
        table.remove(list, listed)
        listed = nil
    end
    if not listed then
        local entry = { method = method, priority = wanted }
        local at = #list + 1
        for i = 1, #list do
            if list[i].priority > entry.priority then
                at = i
                break
            end
        end
        table.insert(list, at, entry)
    end
    -- The REGISTRATION is re-asserted unconditionally, including when the method was
    -- already listed. This addon does not get to decide when its AceEvent
    -- registrations die: AceAddon's :Disable() unregisters every event the addon
    -- holds while these module tables survive in memory, so any cached "already
    -- registered" belief is stale the moment that happens — and a dedupe that
    -- returned early on list-presence alone never reached the registration at all.
    -- The combination silently killed the whole fan-out on a :Disable() -> :Enable()
    -- cycle without a /reload: auto-scans, owned-auction queries, the login gold and
    -- bank-flag resets and the logout flushes all stayed dead, with the listener
    -- lists still fully populated so nothing looked wrong.
    --
    -- Re-asserting is free and, unlike a cached flag, cannot disagree with reality:
    -- AceEvent stores one callback per (addon, event), so registering the same
    -- handler again is an idempotent assignment rather than a second subscription.
    -- Deriving liveness from a table we own was the whole mistake; the fix is to
    -- stop deriving it.
    self:RegisterEvent(event, "DispatchEvent")
end

-- One report per (event, method): a handler that throws on a repeated event must
-- name itself once, not once per dispatch.
BBB._eventListenerFaults = BBB._eventListenerFaults or {}

-- Each listener runs inside its own pcall. AceEvent's safecall wraps only the
-- OUTER dispatch, so a bare loop lets the first throw end the fan-out and every
-- later listener is silently skipped — dispatch order then decides whose data
-- survives. That is worst on PLAYER_LOGOUT, where Gold runs before Inventory
-- and there is no retry after the VM tears down, and on AUCTION_HOUSE_SHOW, where
-- a throw in one listener would stop the scan starting for the whole visit.
function BBB:DispatchEvent(event, ...)
    local list = self._eventListeners and self._eventListeners[event]
    if not list then return end
    for _, listener in ipairs(list) do
        local method = listener.method
        local fn = self[method]
        if fn then
            local ok, err = pcall(fn, self, event, ...)
            if not ok then
                local faultKey = event .. "/" .. method
                if not self._eventListenerFaults[faultKey] then
                    self._eventListenerFaults[faultKey] = true
                    self:Print(BBB.FormatLabel("CMD_FAULT_LISTENER",
                        "%s listener %s failed: %s",
                        event, method, tostring(err))
                        .. BBB.LocaleLabel("CMD_FAULT_REPORT",
                            " — please report it at bootybaybroker.com."))
                end
            end
        else
            -- A listener registered under a name the addon does not define — a typo
            -- or a rename that shipped — produced no pcall, no fault record and no
            -- print, so the logout flush or the automatic scan simply never ran and
            -- nothing anywhere said so. A missing handler is a louder failure than a
            -- throwing one, not a quieter one; report it on the same
            -- once-per-(event, method) budget.
            local faultKey = event .. "/" .. method
            if not self._eventListenerFaults[faultKey] then
                self._eventListenerFaults[faultKey] = true
                self:Print(BBB.FormatLabel("CMD_FAULT_LISTENER_MISSING",
                    "%s listener %s is not defined", event, method)
                    .. BBB.LocaleLabel("CMD_FAULT_REPORT",
                        " — please report it at bootybaybroker.com."))
            end
        end
    end
end

-- A Classic realm running the MODERN auction house, said once per session.
--
-- AuctionTab's ensureTab stands down on such a realm — correctly: there is no legacy
-- AuctionFrame to attach to, the scanner has no lane, and attaching to
-- AuctionHouseFrame is taint-sensitive and out of scope. But the stand-down was
-- SILENT: AUCTION_HOUSE_SHOW still fires, the player sees Blizzard's three tabs and
-- nothing of ours, and that is indistinguishable from "the addon is broken" or "the
-- addon is not installed". The addon already owns the sentence for this state and
-- renders it on the two surfaces that DO exist — but the panel's copy is unreachable
-- on a realm that was modern from the start, because the panel is never built.
--
-- This also covers a second, independent way to lose the tab: a progression client
-- rolling over to a flavor whose TOC omits Scanner.lua and AuctionTab.lua. There the
-- predicate is absent rather than false, the cue stays quiet, and /bbb status's
-- game-version rung is what explains the change.
--
-- A MESSAGE, not a surface: nothing here attaches to any frame, and nothing here
-- touches the scanner.
function BBB:OnAuctionHouseModernCue()
    if self._modernAuctionCueSaid then return end
    -- Feature-detected on the SCANNER's own predicate, and its absence means this
    -- client ships no scanner at all — a flavor with nothing to say here rather than
    -- a realm with a modern house. pcall for the reason every read on a listener has
    -- one: this runs inside the fan-out's per-listener pcall, and a raise would cost
    -- the fault budget a report about a cosmetic line.
    if not self.IsAuctionHouseScannable then return end
    local ok, scannable = pcall(self.IsAuctionHouseScannable, self)
    if not ok or scannable then return end
    self._modernAuctionCueSaid = true
    local state = (self.NotScannableText and self:NotScannableText())
        or BBB.LocaleLabel("STATUS_NOT_SCANNABLE",
            "This realm's auction house is not scannable by this addon version")
    self:Print(state .. BBB.LocaleLabel("CMD_AH_MODERN_CUE",
        ". /bbb status shows what is still collected here."))
end

-- ── /bbb subcommand status printers ─────────────────────────────────────────

-- An account ledger, or nil when this client cannot read one. THE SHAPE /bbb status
-- already uses (Core.lua's collection block), and for the same reason: the cell both
-- printers below reach through is `db.global` itself, which a hand-edited or
-- partially recovered SavedVariables can leave as a truthy scalar, and AceDB raises
-- while that section is being EVALUATED — before Bridge:GlobalTable's own `type`
-- guard holds a value it could check. AceConsole does not wrap a slash handler, so
-- the unwrapped read that stood here took the WHOLE of /bbb characters and /bbb bmah
-- down with no output at all, on exactly the install whose problem is that its saved
-- data is unreadable and whose player is being asked for a diagnostic.
--
-- Feature-detected as well as pcall'd, matching the status arm: this file loads on
-- clients (and in harness fixtures) where Bridge.lua did not.
local function globalSection(self, name)
    if not self.GlobalTable then return nil end
    local ok, section = pcall(self.GlobalTable, self, name)
    if ok and type(section) == "table" then return section end
    return nil
end

-- One age cell, for all three surfaces this file prints one on, and the ONLY place
-- the ladder is reached from here.
--
-- Feature-detected AND pcall'd, which is the same posture globalSection above takes to
-- the same class of read. ScanAgeText is Core's, and its ladder consults the CLIENT
-- CLOCK (`self:ServerNow()`); every global that reaches is a foreign surface. A leaked
-- non-callable global over the clock API — another addon assigning `GetServerTime = {}`
-- — is TRUTHY, and Constants' accessor used to call it on truthiness alone, so it
-- raised, and the raise came straight back out through a bare age cell into a slash
-- handler AceConsole does not wrap: `/bbb characters` printed its opening line and then
-- died mid-command, on exactly the install whose problem is that its environment is
-- broken and whose player is being asked for a diagnostic.
--
-- The named-function pcall form (`pcall(self.Method, self, …)`), matching
-- OnAuctionHouseModernCue's probe below. A non-string answer is refused as well as a
-- raise, since what this returns is concatenated into a chat line.
--
-- Defense in depth, deliberately: ServerNow is total at the source now (feature-
-- detected and pcall'd over both clock globals) and Core pcalls its own call sites.
-- Neither is a reason for this surface to hand a foreign ladder an unguarded call — a
-- printer that cannot print is worth less than one that prints "unknown", which is
-- the rule every other read in this file already follows.
local function ageText(self, at)
    if not self.ScanAgeText then
        return BBB.LocaleLabel("STATUS_AGE_UNKNOWN", "unknown")
    end
    local ok, text = pcall(self.ScanAgeText, self, at)
    if not ok or type(text) ~= "string" then
        return BBB.LocaleLabel("STATUS_AGE_UNKNOWN", "unknown")
    end
    return text
end

-- Why the two PAYLOAD lanes — inventory and owned auctions — are not being
-- collected on this client, or nil when they are.
--
-- The populated branch of PrintCharacterStatus used to render both cells as a bare
-- "—" whenever they were missing, and then RETURN before the ladder that would have
-- explained it. The local-gold-only tier makes them permanently missing — it
-- actively nils both payloads on every upsert — so the player read
-- `inventory — · auctions —` for the life of the install with no rung of the
-- addon's careful "name the axis that is actually closed" ladder ever reached.
--
-- CONSENT first, capability as the qualifier — the same order and the same wording
-- the no-record ladder below uses, because it is the same question asked about a
-- client that happens to have a row. Blaming the game version outright is what the
-- no-record path deliberately stopped doing: it sends a plain-Era player to change
-- the one thing they cannot while the switch that would open their lane sits in the
-- desktop app.
local function payloadLanesClosedText(self)
    if self:CharacterCollectionAllowed() then
        -- Consent and capability are both open, so anything still missing is the
        -- FILE. Every TOC ships both collectors, so only a build where neither
        -- loaded reaches this, which is exactly why it is a rung rather than an
        -- assumption.
        if self.InitInventory or self.InitOwnedAuctions then return nil end
        return BBB.LocaleLabel("CMD_CHAR_NO_PAYLOAD_COLLECTORS",
            "Only gold is collected on this game version.")
    end
    -- A STANDALONE install (Bridge.lua `IsStandalone`: no helper has ever written here)
    -- is not waiting for a sync and has no switch to turn on: the lane belongs to the
    -- desktop app, so the sentence says that and asks for nothing (owner 2026-09-25: no
    -- copy sends the player anywhere to set something up). Ahead of the capability
    -- qualifier too, whose sentences name a setting in an app this install runs without.
    if self:IsStandalone() then
        return BBB.LocaleLabel("CMD_CHAR_STANDALONE",
            "Characters are recorded only when the desktop app is"
            .. " in use, and this install runs without it.")
    end
    local region = self:GetUploadRegionKey()
    local localOnly = ""
    if region and not self:IsCharacterUploadSupported(region) then
        -- The identical probe the no-record ladder makes, for the identical reason:
        -- IsCharacterUploadSupported is a version x REGION predicate, and blaming
        -- the version alone told a Retail CN or MoP CN player to change the one
        -- thing that is not the reason. Every game version a shipped manifest loads
        -- uploads in some region (plain Era and Hardcore through `SoD-`), so the
        -- REGION is the axis to name; the game-version twins of both sentences
        -- answered only a 3.x or 4.x build, and they went with those two retired
        -- manifests (Wrath's on 2026-09-24, owner: China only, not supported).
        --
        -- BOTH ARMS USED TO CLAIM LOCAL CAPTURE OUTRIGHT — "keeps gold locally and
        -- uploads nothing" — while asking nothing of `LocalGoldCaptureAllowed`, the
        -- lane that performs it and the same probe the no-record ladder below already
        -- makes. That lane reads a missing `localGoldCaptureEnabled` as OFF by design,
        -- which is the shape every helper written before it emits, so on plain Era and
        -- Hardcore the addon told the player their gold was being kept a command
        -- before /bbb dashboard said nothing had ever been recorded. The closed local
        -- lane is itself a switch in the desktop app, so the second arm names it
        -- rather than going quiet.
        local localOpen = self:LocalGoldCaptureAllowed(region)
        localOnly = localOpen
            and BBB.LocaleLabel("CMD_CHAR_LOCAL_ONLY_REGION",
                " This realm's region keeps gold locally and uploads nothing.")
            or BBB.LocaleLabel("CMD_CHAR_LOCAL_SHUT_REGION",
                " This realm's region uploads nothing, and local gold capture is"
                .. " off in the desktop app.")
    end
    -- RUNG 1 — the lane closed by CAPABILITY over a consent the player GRANTED, which
    -- is the shape the dashboard's auction cell already ships three rungs for
    -- (Core.lua's `unsupported` / `consent` / pending). Read through the RAW consent
    -- bit rather than `CharacterCollectionAllowed`, which folds capability in and is
    -- therefore false for every consent state on a client with no lane: composing the
    -- consent sentence from it told a Wrath, Cataclysm or plain-Era player that they
    -- had switched off a lane they had switched on. The capability sentence carries a
    -- leading space because it normally rides a consent claim; standing alone it is
    -- the whole answer, so the space comes off rather than a fifth spelling going in.
    if localOnly ~= "" and self:CharacterCollectionConsented() then
        return (localOnly:gsub("^%s+", ""))
    end
    -- RUNGS 2 AND 3 — the character lane's half of the same discrimination /bbb status
    -- makes for the market lane (Core.lua's ScanStatusText). A clobbered AppData.lua
    -- closes BOTH, and both used to answer it by telling the player to enable
    -- something that is already enabled. The capability qualifier still rides either
    -- sentence: it answers a different question (this realm's region / this game
    -- version) and stays true whichever of the two closed the lane.
    local closed = self:CollectionPolicyUnwritten()
        and BBB.LocaleLabel("CMD_CHAR_POLICY_UNWRITTEN",
            "The desktop app has not written its settings to this install yet (an addon manager"
            .. " may have replaced AppData.lua). /reload after the desktop app's next sync.")
        or BBB.LocaleLabel("CMD_CHAR_SYNC_OFF",
            "Character sync is off. Enable it in the BootyBayBroker desktop app, then /reload.")
    return closed .. localOnly
end

-- How much of a character's own auction ledger this record represents, or nil when
-- the payload came off disk unreadable and the caller should render its own
-- placeholder.
--
-- PROMOTED onto BBB because it now has THREE renderers — the current character's
-- line below, the alt roster beside it, and the auction panel — and it is already
-- the shared rule the desktop applies to the same record
-- (`holdings::auction_completeness`). A ladder with more than one hand-maintained
-- copy is how two surfaces come to answer one snapshot differently, which is the
-- whole reason the four formatters in Core.lua were promoted before it.
--
-- The completeness claim keys on the SHORTFALL, not on `truncated`. `truncated`
-- (OwnedAuctions.lua) says the stored rows are a slice of a larger ledger, but it is
-- only one of the ways rows go missing: all three row-DROP paths — a modern
-- zero/nil/non-numeric quantity, a legacy row neither source could name, a legacy
-- zero count — leave it false while listingsTotal still counts the row the client
-- answered for. Keying "N listings" on `not truncated` therefore asserted a complete
-- ledger of 2 for a character with 3 auctions, the exact misreading the flag was
-- added to prevent. `listingsTotal > stored` covers every one of them, including the
-- zero-count drop that records nothing else at all.
--
-- Say "at least" only when NO usable total exists: an exact total the stored rows
-- fully cover outranks the flag — both readers set `truncated` at exactly
-- OWNED_AUCTIONS_MAX, so a ledger of precisely the cap's size would otherwise read
-- "500+" about a complete list.
--
-- Type-guarded to its OWN depth, because the value came straight off disk: `#`
-- throws on a number or a boolean, and a raise here comes out of a slash handler
-- AceConsole does not wrap.
function BBB:AuctionCompletenessText(auctions)
    if type(auctions) ~= "table" or type(auctions.entries) ~= "table" then return nil end
    -- `stored`, not `n`: the character COUNT this printer opens with is also `n`, and
    -- a cell that shadows the figure printed one line earlier is a rename away from
    -- printing the wrong number in the wrong place.
    local stored = #auctions.entries
    -- BOUNDED, not merely finite. `listingsTotal` comes straight off disk, and
    -- `< math.huge` admits every finite absurdity: LuaJIT's %d saturates rather than
    -- raising, so a corrupt `1e300` renders "3 of 9223372036854775807 listings" — the
    -- same failure Bridge.lua's money ceiling documents ("reads like a real market
    -- price") and the same one Core's shareCount already bounds with
    -- SCAN_SHARE_MAX_COUNT. This formatter is the PROMOTED one with three renderers
    -- (/bbb characters, the alt roster, the auction panel's holdings cell), so one
    -- corrupt row would put that number on three surfaces instead of one.
    --
    -- INTEGRALITY is the quiet half. LuaJIT's %d truncates a float, so a
    -- `listingsTotal` of 7.5 renders "3 of 7 listings" — a wrong number with nothing
    -- about it that looks wrong. A total that is not a whole count is not a count,
    -- and the ladder's other rungs are a better answer than a confident false one.
    local total = tonumber(auctions.listingsTotal)
    local cap = BBB.StoredBound(BBB.SCAN_SHARE_MAX_COUNT, 1e9)
    local usable = total and total == total and total >= 0 and total <= cap
        and total == math.floor(total)
    if usable and total > stored then
        -- The floor is provably a no-op under the guard above and stays as belt and
        -- braces: %d is the one conversion that would hide a relaxation of it.
        return BBB.FormatLabel("CMD_CHAR_LISTINGS_OF", "%d of %d listings",
            stored, math.floor(total))
    end
    if auctions.truncated and not usable then
        return BBB.FormatLabel("CMD_CHAR_LISTINGS_AT_LEAST", "%d+ listings", stored)
    end
    if stored == 1 then
        return BBB.FormatLabel("CMD_CHAR_LISTINGS_ONE", "%d listing", stored)
    end
    return BBB.FormatLabel("CMD_CHAR_LISTINGS_MANY", "%d listings", stored)
end

-- The stored inventory count, or nil for an unreadable payload. Singular at one, like
-- the auctions cell beside it: the two counts sit on the SAME line and were rendered
-- by two different rules, so a character holding one of each read "1 items · 1
-- listing" — which looks like the line itself is broken rather than like a small
-- stash. Promoted alongside the ladder above and for the same reason: the roster
-- below renders it for every alt.
function BBB:InventoryCountText(inventory)
    if type(inventory) ~= "table" or type(inventory.items) ~= "table" then return nil end
    local items = #inventory.items
    local text = items == 1
        and BBB.FormatLabel("CMD_CHAR_ITEMS_ONE", "%d item", items)
        or BBB.FormatLabel("CMD_CHAR_ITEMS_MANY", "%d items", items)
    -- Tracks the COVERAGE claim, not the presence of bank stock in the rows. A capture
    -- INVENTORY_MAX_ITEMS cut short folds in whatever bank stock shared a row or fit
    -- under the cap and still withholds includesBank, so this cell drops the suffix over
    -- a count that does contain some bank — understating rather than overstating, which
    -- is the only one of the two the format can do honestly (see Inventory.lua). Naming
    -- the partial case needs a third state the tuple has no room for.
    if inventory.includesBank then
        text = text .. BBB.LocaleLabel("CMD_CHAR_ITEMS_BANK", " (+bank)")
    end
    return text
end

-- The mailbox's ITEM reading (Mail.lua's `entry.mail`) as one cell WITH ITS AGE, or nil
-- for a record that holds no readable reading. Distinct items, singular at one, like the
-- inventory cell it sits beside — the same unit, so the two numbers read as one kind of
-- count. The age is owed rather than decorative, for the reason mailGoldAt exists: a
-- mailbox is read only when the player opens one, so an alt's reading is routinely days
-- older than a record another lane re-stamped this minute, and a count with no age
-- reads as current. A reading that did not cover every mail or attachment says so,
-- because "3 items" over half a mailbox is a floor, not a total.
function BBB:MailboxCountText(mail)
    if type(mail) ~= "table" or type(mail.items) ~= "table" then return nil end
    local items = #mail.items
    local text = items == 1
        and BBB.FormatLabel("CMD_CHAR_MAIL_ITEMS_ONE", "%d item in the mail", items)
        or BBB.FormatLabel("CMD_CHAR_MAIL_ITEMS_MANY", "%d items in the mail", items)
    if mail.truncated == true then
        text = text .. BBB.LocaleLabel("CMD_CHAR_MAIL_PARTIAL", " (not every mail was read)")
    end
    return text .. BBB.FormatLabel("CMD_CHAR_MAIL_SEEN", ", seen at the mailbox %s",
        ageText(self, mail.at))
end

-- The one fact both printers owe a player who has just been shown a count: none of
-- it is on disk yet. WoW flushes SavedVariables on /reload, logout and quit and at no
-- other moment, so a player who captures a BMAH snapshot, reads "Black Market
-- snapshots: 1" in chat and then finds nothing in the desktop app has been shown a
-- true statement that leads to a wrong conclusion. The scanner's completion line has
-- always said this; neither of these two ever did.
--
-- BBB:SyncHintText, feature-detected like every other Core formatter this file
-- renders. Deliberately NOT a "/bbb sync writes this to disk" variant, tempting as
-- the command name is on a surface the player reached BY typing a command: a second
-- sentence for one action is exactly what the promotion of this one deleted.
function BBB:PrintSyncHint()
    if not self.SyncHintText then return end
    self:Print(self:SyncHintText())
end

-- The OTHER characters, newest capture first. `/bbb characters` is a plural command
-- that named one: a player with eight alts was told the number 8 and nothing about
-- seven of them, while the desktop reads exactly that per-character data.
--
-- The shape is `/bbb bmah`'s, deliberately and line for line, because that printer
-- had already solved this problem and this one never got the same treatment: bounded
-- to a chat BURST rather than the storage cap, sorted newest-first so the answer is
-- near the top, a key tiebreak so two captures in one second stay deterministic, the
-- whole non-finite set normalized to the oldest position, and a "… and N more" tail.
--
-- COUNTS AND AGES ONLY — no gold. A character's own balance is the player's own
-- money and is printed for the CURRENT character on the line above, but a roster
-- that named every alt's balance is a different thing on a shared screen: this
-- command is typed in chat, and chat is what a streaming player has on camera.
-- Answers whether it printed anything, so the caller can decide what to say after it.
function BBB:PrintCharacterRoster(chars, currentKey)
    if type(chars) ~= "table" then return false end
    local rows = {}
    for key, entry in pairs(chars) do
        if key ~= currentKey and type(entry) == "table" then
            -- Every stamp comes off disk, and a hand-edited or partially recovered
            -- file can leave `0/0` or `1/0` there. NaN compares false in both
            -- directions, so the comparator below reports it EQUAL to every real
            -- stamp and the sort may leave it anywhere; an infinity compares greater
            -- than every real one and would take the lead line outright. One rule for
            -- the whole non-finite set, never two — the posture PrintBmahStatus takes
            -- to the same class of value, and now literally one rule: normalizeStamp
            -- is the single implementation both printers and both pruners share.
            rows[#rows + 1] = {
                key = tostring(key),
                at = normalizeStamp(entry, "capturedAt"),
                entry = entry,
            }
        end
    end
    if #rows == 0 then return false end
    table.sort(rows, function(a, b)
        if a.at ~= b.at then return a.at > b.at end
        return a.key < b.key
    end)
    -- max(0, …) so a NEGATIVE cap prints no lines rather than a negative remainder.
    -- That clamp is about a negative, and only a negative: a NaN defeated this
    -- expression entirely, and DIFFERENTLY on the two interpreters. On LuaJIT
    -- `math.min(#rows, nan)` is nan and `for i = 1, nan` runs zero times, so the
    -- harness showed the benign answer; on PUC-Rio — which is what the client runs —
    -- `math_max`/`math_min` keep their running operand when the comparison is false, so
    -- `shown` became `#rows` and the printer emitted EVERY row, i.e. exactly the
    -- scrollback wipe this bound exists to prevent. The cap now comes through
    -- BBB.StoredBound, so no NaN reaches either interpreter's math library and the
    -- divergence is unreachable rather than merely documented.
    local shown = math.max(0, math.min(#rows,
        math.floor(BBB.StoredBound(BBB.CHARACTERS_STATUS_MAX_LINES, 10))))
    for i = 1, shown do
        local row = rows[i]
        -- The REGION prefix is dropped: it is the same for every row a player sees in
        -- one session, and the two segments that identify an alt are its realm and
        -- its name. A key that does not split keeps its whole self rather than
        -- vanishing.
        local label = row.key:match("^[^/]*/(.+)$") or row.key
        local cells = { label }
        -- The SAME em-dash placeholder the current character's own line uses for the
        -- identical state, and it has to be spelled here: `cells[#cells + 1] = nil`
        -- is a no-op, so a gold-only alt — every Wrath or Cata character, and every
        -- character on a client under the local-gold-only tier — silently rendered
        -- two cells FEWER than the row above it. Two rows about the same two payload
        -- lanes, one showing the lanes as empty and the other not showing them at
        -- all, is a shape a reader has to reverse-engineer rather than read.
        cells[#cells + 1] = self:InventoryCountText(row.entry.inventory) or "—"
        -- The alt's mailbox beside its bags (Mail.lua), with its own age: counted in the
        -- character's holdings since the owner's 2026-09-25 answer. An alt whose mailbox
        -- was never opened under this grant carries no reading and no cell, rather than
        -- a zero nobody observed.
        local mailCell = self:MailboxCountText(row.entry.mail)
        if mailCell then cells[#cells + 1] = mailCell end
        cells[#cells + 1] = self:AuctionCompletenessText(row.entry.auctions) or "—"
        -- The normalized 0 IS folded back to nil here, deliberately, and this lane is
        -- the reason the BMAH twin below does the opposite. A character record can
        -- legitimately carry no capturedAt — EnsureCharacterEntry clears the field
        -- outright when the client publishes no clock — so "never" is a REAL state for
        -- an alt, and it is the honest answer for a row that genuinely was never
        -- stamped. The cost is that it also absorbs the unreadable-stamp case, which
        -- would need normalizeStamp to report WHY it returned 0; a BMAH row has no such
        -- ambiguity to trade against (its write refuses a missing clock), so there the
        -- 0 is passed straight through.
        cells[#cells + 1] = ageText(self, row.at ~= 0 and row.at or nil)
        self:Print("  " .. table.concat(cells, " · "))
    end
    if #rows > shown then
        local rest = #rows - shown
        -- The indent is layout and belongs beside the other rows' own, never inside a
        -- translated value: a translator's tooling strips leading spaces routinely.
        self:Print("  " .. (rest == 1
            and BBB.FormatLabel("CMD_CHAR_MORE_ONE", "… and %d more character", rest)
            or BBB.FormatLabel("CMD_CHAR_MORE_MANY", "… and %d more characters", rest)))
    end
    return true
end

function BBB:PrintCharacterStatus()
    -- The PROMOTED cell, which the auction panel renders too: the count, this
    -- character's gold, and — the half this surface never had — the qualifier naming
    -- a closed character axis. The count and the gold were spelled by hand here and
    -- by hand again on the panel, and the two copies had already answered one state
    -- two different ways ("characters tracked: 0" against "characters tracked:
    -- unknown" for an unreadable ledger).
    --
    -- FEATURE-DETECTED, and only because of the test harness: in game the dependency
    -- is structural, since the only caller of this function is Core's own slash
    -- handler, which cannot exist on a client where Core.lua did not load. The
    -- fallback therefore renders the SAME locale key the cell renders, never a second
    -- sentence — the whole point of the promotion is that one state has one spelling.
    local chars = globalSection(self, "characters") or {}
    local n = 0
    for _ in pairs(chars) do n = n + 1 end
    self:Print((self.CharacterSummaryText and self:CharacterSummaryText())
        or BBB.FormatLabel("STATUS_CHARACTERS_TRACKED", "characters tracked: %d", n))
    local key = self:GetCharacterKey()
    local me = key and type(chars[key]) == "table" and chars[key] or nil
    if me then
        -- Each payload is type-guarded to its OWN depth: `#` throws on a number or a
        -- boolean, so `#(me.inventory.items or {})` on a record whose items cell came
        -- back as a scalar takes the whole printer down, out of a slash handler
        -- AceConsole does NOT wrap. An unreadable payload renders as unknown — a
        -- diagnostic that cannot print is worth less than one that prints "—".
        local inv = self:InventoryCountText(me.inventory) or "—"
        local auc = self:AuctionCompletenessText(me.auctions) or "—"
        -- The AGE, and it is owed rather than decorative: two collectors deliberately
        -- keep a stale value rather than trust a suspicious read — Gold.lua refuses a
        -- zero balance no PLAYER_MONEY event has vouched for, Inventory.lua refuses a
        -- sweep that saw no slots — so this cell can legitimately be hours old and
        -- looked identical to a live one. `capturedAt` is stamped on every upsert and
        -- was read by nothing player-facing at all.
        --
        -- Through ageText, which is feature-detected for the reason the cell above is
        -- — and pcall'd, because its ladder reads the client clock. Its absence, and
        -- any raise from inside it, render the string that ladder itself answers for a
        -- stamp it cannot read; never a second ladder.
        --
        -- The stamp is handed over RAW here, unlike the two normalized lanes: this one
        -- comes straight off the record rather than through a sort key, so the ladder
        -- gets to apply its own rules to it (`tonumber`, `at <= 0`, a future stamp)
        -- instead of having them pre-empted.
        local age = ageText(self, me.capturedAt)
        self:Print("  " .. BBB.FormatLabel("CMD_CHAR_THIS_CHARACTER",
            "this character: inventory %s · auctions %s · updated %s", inv, auc, age))
        -- The mailbox's items, on a line of their own because they carry an age of their
        -- own (Mail.lua: read only at a mailbox). Printed whenever the inventory lane is
        -- open here, the unread case included, so a player is told the mailbox is not
        -- counted yet rather than left to read the inventory cell as the whole of it.
        local mail = self:MailboxCountText(me.mail)
        if mail then
            self:Print("  " .. mail)
        elseif self.CharacterCollectionAllowed
            and self:CharacterCollectionAllowed(self:GetUploadRegionKey()) then
            self:Print("  " .. BBB.LocaleLabel("CMD_CHAR_MAIL_UNREAD",
                "The mail is not counted yet. Open a mailbox on this character to count it."))
        end
        -- And, when the two payload cells above can never fill, the axis that is
        -- actually closed — the ladder below, which this branch used to RETURN past.
        local closed = payloadLanesClosedText(self)
        if closed then self:Print("  " .. closed) end
        -- The owner-list lane's own dead end, which had no report anywhere. It is
        -- keyed on the state OwnedAuctions records at Init rather than re-derived
        -- here: probing the client's predicate a second time would be a second copy
        -- of the dispatch decision, and the two could disagree. "none" is the only
        -- reportable value — nil means the collector never ran (no consent, or a
        -- harness that loads the file without booting Core), which is not a client
        -- defect and must not be reported as one.
        if self._ownedApi == "none" then
            self:Print("  " .. BBB.LocaleLabel("CMD_CHAR_NO_OWNED_API",
                "The game does not report your auctions here. They are not captured."))
        end
        self:PrintCharacterRoster(chars, key)
        self:PrintSyncHint()
        return
    end
    -- No row for THIS character. "characters tracked: 0" on its own has at least
    -- four different causes and named none of them, so blame the axis that is
    -- actually closed — the ladder PrintBmahStatus and /bbb status already use, and
    -- probing the SAME predicates the collectors do so it cannot drift from
    -- Constants.lua. Identity first: with no resolvable region or realm nothing
    -- downstream is diagnosable.
    --
    -- The version rung used to sit here and it blamed the wrong axis on every flavor
    -- whose only lane is local gold (Wrath, Cata, plain Era, Hardcore). That lane is
    -- deliberately FLAVOR-AGNOSTIC — LocalGoldCaptureAllowed asks for a resolvable
    -- region and the desktop's flag, nothing else — so once region and realm resolve
    -- there is no client where the answer is "your game version". Telling a Wrath
    -- player the version is at fault sent them to change the one thing they cannot,
    -- while the switch that would actually start their capture sat in the desktop app.
    -- What upload capability DOES still decide is whether anything ever leaves the
    -- machine, so it rides the consent message as the qualifier it always was — and
    -- that qualifier has to name its own closed axis too, since capability is
    -- version AND region (see below).
    local region = self:GetUploadRegionKey()
    local rulesetUnreadable = not region
        and type(self.ForeverRulesetUnreadable) == "function" and self:ForeverRulesetUnreadable()
    if rulesetUnreadable then
        -- The same nil as the region rung, from the WoW Forever ruleset rather than the
        -- region: the one sentence /bbb status gives it, so the two cannot disagree.
        self:Print(BBB.LocaleLabel("STATUS_COLLECTION_FOREVER_RULESET_UNREADABLE",
            "WoW Forever ruleset unreadable: no capture") .. ".")
    elseif not region then
        self:Print(BBB.LocaleLabel("CMD_CHAR_NO_REGION",
            "Region unresolved: no character data can be collected."))
    elseif not self:GetUploadRealmName() then
        self:Print(BBB.LocaleLabel("CMD_CHAR_NO_REALM",
            "Realm unresolved: no character data can be collected."))
    elseif not (self:CharacterCollectionAllowed(region) or self:LocalGoldCaptureAllowed(region)) then
        -- The SAME composition the populated branch renders, from one place: the
        -- consent sentence, and the capability qualifier naming its own closed axis
        -- (version AND region — blaming the version alone told a Retail CN or MoP CN
        -- player to change the one thing that is not the reason).
        self:Print(payloadLanesClosedText(self))
    else
        -- The OPEN lane, named — and it has to be named, because "bag changes record
        -- it" is false on any client that never loads Inventory.lua. This sentence
        -- was pinned on a WRATH client, i.e. the suite asserted a mechanism absent
        -- from that client. The addon's own doctrine one branch up is not to send a
        -- player to change something that cannot help; telling them to fill their
        -- bags on a client with no inventory collector is the mirror image of it.
        if self.InitInventory and self:CharacterCollectionAllowed(region) then
            self:Print(BBB.LocaleLabel("CMD_CHAR_EMPTY_FULL",
                "Nothing captured for this character yet. Gold and bag changes record it."))
        else
            self:Print(BBB.LocaleLabel("CMD_CHAR_EMPTY_GOLD",
                "Nothing captured for this character yet. A change in your gold records it."))
        end
    end
    -- The alts, on this path too: a player who has just rolled a fresh character is
    -- the one most likely to think the addon has forgotten the rest of their account.
    -- The sync hint rides with them, and only with them: on a client with nothing
    -- stored at all it would name a flush with nothing to flush, one line under a
    -- sentence explaining why there is nothing.
    if self:PrintCharacterRoster(chars, key) then self:PrintSyncHint() end
end

function BBB:PrintBmahStatus()
    -- This file ships in EVERY TOC, but BlackMarket.lua only in _Mainline/_Mists —
    -- the Black Market auctioneer does not exist in-world on Vanilla/TBC/Wrath.
    -- Without this branch those players were told to go visit one.
    if not self.InitBlackMarket then
        self:Print(BBB.LocaleLabel("CMD_BMAH_NO_VERSION",
            "The Black Market auction house does not exist on this game version."))
        return
    end
    local bmah = globalSection(self, "bmah") or {}
    local n = 0
    for _ in pairs(bmah) do n = n + 1 end
    if n == 0 then
        -- InitBlackMarket existing proves only that the FILE shipped. Whether a
        -- capture can ever happen is version AND region AND consent: InitBlackMarket
        -- returns at its first line when BmahCollectionAllowed is false, so no event
        -- is ever registered and the auctioneer visit yields nothing — on MoP KR, on
        -- Retail CN, and on any supported realm while the market lane is closed. Name
        -- the axis that is actually closed, as /bbb status does (Core.lua). Region
        -- first: with no resolvable region nothing downstream is diagnosable.
        if not self:GetUploadRegionKey() then
            self:Print(BBB.LocaleLabel("CMD_BMAH_NO_REGION",
                "Region unresolved: no Black Market data can be collected."))
        elseif not self:IsBmahUploadSupported() then
            self:Print(BBB.LocaleLabel("CMD_BMAH_REGION_CLOSED",
                "The Black Market is not collected for this realm's region."))
        elseif not self:MarketCollectionConsented() and self:IsStandalone() then
            -- An install no helper has ever written to (Bridge.lua `IsStandalone`): the
            -- Black Market lane is the desktop app's, and nothing is waiting to land.
            self:Print(BBB.LocaleLabel("CMD_BMAH_STANDALONE",
                "Black Market data is recorded only when the desktop app is in use, and"
                .. " this install runs without it."))
        elseif not self:MarketCollectionConsented() and self:CollectionPolicyUnwritten() then
            -- No policy in AppData.lua at all: the app's sync is still to land, which
            -- /bbb status and the scan refusals name the same way.
            self:Print(BBB.LocaleLabel("STATUS_POLICY_UNWRITTEN",
                "The desktop app has not written its settings to this install yet (an addon manager"
                .. " may have replaced AppData.lua); /reload after the desktop app's next sync")
                .. ".")
        elseif not self:MarketCollectionConsented() then
            -- The SHARED sentence, not a twin of it. This state is the one
            -- STATUS_SCAN_SHARING_OFF already names for /bbb status, the panel and
            -- the scanner's refusal, and the copy that stood here had ALREADY drifted
            -- by the trailing period — which is exactly why the shared value carries
            -- none and the surfaces wanting a whole chat sentence add their own.
            self:Print(BBB.LocaleLabel("STATUS_SCAN_SHARING_OFF",
                "Auction scans are not collected; open the BootyBayBroker"
                .. " desktop app and follow its prompts, then /reload") .. ".")
        else
            self:Print(BBB.LocaleLabel("CMD_BMAH_EMPTY",
                "No Black Market data captured yet. Visit the Black Market auctioneer."))
        end
        return
    end
    self:Print(BBB.FormatLabel("CMD_BMAH_SNAPSHOTS", "Black Market snapshots: %d", n))
    -- BOUNDED, and ordered newest-first. The key set is capped at BMAH_MAX_KEYS (200)
    -- and this printed one chat line per key, so an account that plays many realms
    -- answered /bbb bmah by wiping its own scrollback — with the snapshot the player
    -- is almost always checking (the most recent one) buried at a random position,
    -- because `pairs` order is arbitrary. Sorting by scannedAt puts the answer first
    -- and makes the truncation safe to apply; the key tiebreak keeps the output
    -- deterministic when two markets were scanned in the same second.
    local rows = {}
    for key, snap in pairs(bmah) do
        local listings = type(snap) == "table" and type(snap.listings) == "table"
            and #snap.listings or nil
        -- `scannedAt` comes off disk like every other stored cell, and a
        -- hand-edited or partially recovered file can leave a literal `0/0` there:
        -- valid Lua, and `tonumber` hands the NaN straight back, so `or 0` never
        -- fired. NaN compares false against everything, so the comparator below
        -- answers false in BOTH directions for every pair involving it — it reports
        -- the corrupt snapshot as EQUAL to every real one — and the sort is then
        -- free to leave it anywhere. Over a twelve-market table, across the thirteen
        -- positions `pairs` could hand it back in (identical on LuaJIT and PUC Lua):
        -- final index 1, 11, 11, 12, 8, 10, 7, 2, 2, 4, 2, 6, 13. Landing at 1 means
        -- /bbb bmah leads with an unreadable market and spends one of its ten lines,
        -- which is precisely the "the answer is buried at a random position"
        -- failure the sort above was added to end. Normalized to the oldest
        -- possible stamp instead — where an unnameable one belongs — and the
        -- listings cell still reports the snapshot as unreadable in its own right.
        --
        -- Rejecting NaN alone was half the fix. `1/0` is as reachable from the same
        -- hand-edited file, survives every "is it a number" check, and compares `>`
        -- against every real stamp — so on this descending key it sorts FIRST rather
        -- than at random, taking the lead line and one of the ten bounded slots by a
        -- second route. The whole non-finite set is one rule, never two, which is the
        -- posture the rest of this change set takes to derived scalars.
        rows[#rows + 1] = {
            key = tostring(key),
            listings = listings,
            at = normalizeStamp(snap, "scannedAt"),
        }
    end
    table.sort(rows, function(a, b)
        if a.at ~= b.at then return a.at > b.at end
        return a.key < b.key
    end)
    -- max(0, …) so a NEGATIVE cap prints no lines rather than a negative remainder;
    -- the unreadable set is StoredBound's, not this expression's. Same shape and same
    -- interpreter divergence as the roster bound above; see there.
    local shown = math.max(0, math.min(#rows,
        math.floor(BBB.StoredBound(BBB.BMAH_STATUS_MAX_LINES, 10))))
    -- The market the player is STANDING IN, so the list can be read as an answer
    -- rather than as inference. Sorting newest-first normally puts a just-taken
    -- snapshot on line one — but that is an inference, not a statement, and an
    -- account playing many realms sees ten `US/Realm · N listings` rows with nothing
    -- marking the current one. A player whose current capture silently failed reads
    -- another realm's row as success.
    --
    -- Built exactly as BlackMarket.lua builds the key it writes under, and fail-closed
    -- in the same direction: an unresolved region or realm marks nothing rather than
    -- marking the wrong row.
    local here = nil
    local region, realm = self:GetUploadRegionKey(), self:GetUploadRealmName()
    if region and realm then here = region .. "/" .. realm end
    -- And the DISPLAY-name spelling of the same market, on an install whose snapshot
    -- has not been migrated yet. BlackMarket.lua's migrateLegacyRealmKey moves a
    -- pre-normalization key onto the normalized one at the AUCTIONEER and nowhere
    -- else, so between an upgrade and the next Black Market visit this realm's row is
    -- filed under a key nothing here recognised — and the printer then said both
    -- halves of a contradiction at once: it listed the row, and one line later
    -- reported that nothing was stored for this realm.
    --
    -- The dead end below is gated on the KEY rather than on the marker exactly so it
    -- cannot claim "never captured" about a snapshot that is captured; a key pushed
    -- past the rendered bound is the other way that claim goes wrong, and an
    -- un-migrated key is the same falsehood through a key SHAPE. GetRealmDisplayName is
    -- this file's own, and it is the same derivation the migration reconstructs the old
    -- key from — one spelling of that rule per side, not a third.
    --
    -- The `not bmah[here]` PRECONDITION is what makes the whole block safe, and it is
    -- the load-bearing half: it is why exactly one row is ever marked, and why the
    -- migrated record wins the instant it exists. The `display ~= realm` test beside it
    -- is DOCUMENTARY, not a guard — on a realm whose two names match, `hereLegacy`
    -- would simply equal `here`, so the marker's `or` becomes the same test twice and
    -- the dead end's `bmah[hereLegacy]` is a cell the precondition has already proved
    -- nil. It is kept because it says out loud that only a realm with two spellings has
    -- a second key to look for, but nothing depends on it and a reader should not
    -- believe otherwise.
    local hereLegacy = nil
    if here and not bmah[here] then
        local display = self:GetRealmDisplayName()
        if display and display ~= realm then hereLegacy = region .. "/" .. display end
    end
    local marked = false
    for i = 1, shown do
        local row = rows[i]
        local label = row.key
        if here and (row.key == here or row.key == hereLegacy) then
            marked = true
            label = label .. BBB.LocaleLabel("CMD_BMAH_THIS_REALM", " (this realm)")
        end
        -- A snapshot whose listings cell is not a table came off disk corrupt; say so
        -- rather than print a fabricated 0, which reads as a market that was scanned
        -- and found empty.
        -- Singular at one, under the rule Core's ListingPhrase states, and with this
        -- lane's own key pair because the noun is this lane's.
        local listings = row.listings
            and (row.listings == 1
                and BBB.FormatLabel("CMD_BMAH_LISTINGS_ONE", "%d listing", row.listings)
                or BBB.FormatLabel("CMD_BMAH_LISTINGS_MANY", "%d listings", row.listings))
            or BBB.LocaleLabel("CMD_BMAH_UNREADABLE", "unreadable")
        -- The AGE, and on this lane it is not a nicety. Staleness here is the DESIGNED
        -- steady state: an emptied market is deliberately not allowed to overwrite a
        -- stocked snapshot until two separated empty reads AND an hour have passed
        -- (BlackMarket.lua), and BMAH listings rotate daily — so a player is SUPPOSED
        -- to keep seeing yesterday's count across a whole visit, and had no way to
        -- tell that is what they were looking at. The stamp was already computed here
        -- and used only as a sort key.
        --
        -- Handed on UNCHANGED, and the `row.at ~= 0 and row.at or nil` that used to sit
        -- here was the C3 contradiction reached through the age cell instead of through
        -- the key. `rows` normalizes the whole non-finite set to 0, so that expression
        -- converted the 0 back to nil and ScanAgeText took its `at == nil` rung —
        -- printing "never" on the same line as a listing count. "Never" cannot be true
        -- of any RENDERED market row: the row exists only because a capture wrote it,
        -- and BlackMarket.lua refuses the write outright without a server clock, so a
        -- stored snapshot was captured at some moment and only its stamp is unreadable.
        -- Passing the 0 through reaches ScanAgeText's own `at <= 0` rung, which answers
        -- "unknown" — which is what this comment claimed all along and what the ladder
        -- never actually saw.
        --
        -- The roster twin above does NOT take this treatment, and the asymmetry is the
        -- point: a character record can legitimately carry no capturedAt at all
        -- (EnsureCharacterEntry CLEARS it when the client publishes no clock), so
        -- "never" is a real state there and collapsing it into "unknown" would lose a
        -- distinction this lane does not have.
        local age = ageText(self, row.at)
        self:Print("  " .. BBB.FormatLabel("CMD_BMAH_ROW", "%s · %s · %s",
            label, listings, age))
    end
    if #rows > shown then
        local rest = #rows - shown
        self:Print("  " .. (rest == 1
            and BBB.FormatLabel("CMD_BMAH_MORE_ONE", "… and %d more market", rest)
            or BBB.FormatLabel("CMD_BMAH_MORE_MANY", "… and %d more markets", rest)))
    end
    -- The current market is absent from the list, which is a different fact from
    -- "nothing is stored" and the one a player standing at the auctioneer needs.
    -- Said only when the list was TRUNCATED-or-not but the key genuinely is not in
    -- the table: a key pushed past the bound by newer snapshots is still stored, so
    -- claiming it was never captured would be false — and neither is an un-migrated
    -- display-name key, which is the same claim reached through a key shape (see the
    -- marker above).
    if here and not marked and not bmah[here]
        and not (hereLegacy and bmah[hereLegacy]) then
        self:Print("  " .. BBB.LocaleLabel("CMD_BMAH_NOT_HERE",
            "Nothing stored for this realm's Black Market yet."))
    end
    self:PrintSyncHint()
end
