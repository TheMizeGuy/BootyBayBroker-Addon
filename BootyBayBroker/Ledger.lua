-- Ledger.lua — the local, append-only store the economy suite's money evidence
-- lands in, and the ONE admission chokepoint every producer emits through.
--
-- WHAT LIVES HERE: the store and its shape, the eight-kind admission gate, the
-- observation seen-set, the overflow policy, the store's own identity and the
-- `ledgerStoresUploadedThrough` reclamation keyed by it, the capture-floor
-- reconciliation, the retention pass, the
-- previous account generation's rows the views still read, and standalone mode's
-- local store, which no helper reads (see "Standalone mode" below). WHAT DOES
-- NOT: the producers. The mail-invoice sweep, the auction post/cancel/buy
-- adapters, the vendor bag diff, the mail send and the craft observer are their own
-- stories and reach this file only through BBB:RecordLedgerObservation. That split
-- is deliberate — one gate, one definition of "admissible", and no second opinion
-- about what a money row costs on disk.
--
-- THE SECOND SAVEDVARIABLES FILE. These rows do NOT live in `db.global`. The
-- account-wide file's constant table is already over the PUC 5.1 262,143-slot limit
-- at the documented caps (Collectors.lua records the measurement), so the economy
-- suite's per-character data got its own file: `## SavedVariablesPerCharacter:
-- BootyBayBrokerCharDB`, its own Lua chunk, its own constant-table budget. It is a
-- PLAIN GLOBAL, not an AceDB namespace — AceDB's `char` scope lives inside the
-- account-wide file and would have bought none of the headroom the split was taken
-- for. The helper reads it through `savedvars::read_character_stores`
-- (`CHARACTER_DB_GLOBAL`), and `addon/tests/test_toc.lua` pins the three spellings
-- against each other.
--
-- The global is published at FILE SCOPE with `or {}`, which is correct whichever
-- order the client loads a SavedVariables file and its addon's code in: if the file
-- loaded first, `or` keeps what it assigned; if it loads after, its own assignment
-- replaces the empty table this line made, and nothing has been written into it yet
-- because no event has fired. The store itself is created LAZILY, on the first row.
--
-- WHY A ROW IS FIFTEEN CELLS SPLIT TWO-AND-THIRTEEN. `captureOrdinal` and the frozen
-- observation stamp are distinct per row anyway, so they cost a constant each
-- whatever shape they take. The other thirteen — kind, basis, the two interning
-- indexes, the item id, the quantity, four money figures, the flag word and the two
-- frozen per-kind facts — ride ONE comma-joined ASCII string, so a row costs THREE
-- constant-table slots instead of six or more. `test_collectors.lua`'s
-- `ledgerSlots(rows) = 3 * rows + 10` is the budget's statement of that, and
-- `savedvars::parse_ledger_row_cursor` is the reader's. Nothing in this addon
-- re-parses a row's money except the display, which formats from the same string.
--
-- THE TWO FROZEN CELLS (12 and 13) ARE WIRE REQUIREMENTS, not conveniences. An
-- invoice must send the UNBUCKETED `expiryEpoch` beside its bucketed pre-image
-- component, because the server reconciles a bucket-edge straddle against the
-- instant with a +/- 600 s tolerance rather than a hard edge; and a craft must send
-- `outputQty`, because the quantity cell counts CASTS and a crafted lot's cost basis
-- has to attach to what came out. Each is present exactly on the kind that requires
-- it: a row missing its own is REFUSED rather than defaulted, and a row carrying
-- another kind's is refused too, since neither is derivable from anything else here.
--
-- THE MARKET IS A STORE-LEVEL TABLE. A per-character SavedVariables file is one
-- character on one realm, so `{gameVersion, region, realm, faction}` is a fact about
-- the FILE rather than about a row — one table beside the rows, kept current on
-- every touch (a faction can change under one file), and the helper hands a copy of
-- it to every row it projects. Its vocabulary is the WIRE's
-- (the eight-member flavour enum `WORKFLOW_FLAVORS`, the four-member region enum, the
-- three-member faction enum), not this addon's internal keys: the upload region
-- token carries the `SoD-`/`HC-` special-mode prefix, and a prefixed token would 400
-- the batch it travelled in. So the prefix is stripped and the Season-of-Discovery distinction
-- rides `gameVersion` instead, which is the field the wire has a member for.
--
-- EVERY CELL IS A FROZEN CAPTURE-TIME FACT. The helper derives this lane's
-- idempotency digest from (accountGeneration, captureOrdinal, kind,
-- clientObservedAt x 1000) and the observation digest from the stored pre-image
-- VERBATIM, so nothing here may ever be recomputed from a live clock: a "repaired"
-- field would mint a key for a sale that never happened.
--
-- THE ADDON SHIPS NO HASH PRIMITIVE, and that is a property rather than an
-- omission. The addon freezes the pre-image's components and stores the joined
-- string; the HELPER computes `sha256_hex` at upload (it already depends on
-- `sha2::Sha256`). A from-scratch SHA-256 in WoW Lua 5.1, run up to fifty times per
-- MAIL_INBOX_UPDATE against a 2 ms per-turn budget, is the alternative that was
-- refused. `addon/tests/test_ledger.lua` greps the whole shipped tree for one.
--
-- CAPTURE IS LOCAL AND UNCONSENTED; ONLY THE DRAIN IS CONSENTED. Mail invoices are
-- the one evidence source destroyed by use — `GetInboxInvoiceInfo` answers only for
-- an UNREAD mail — so every sale collected between installing the helper and the
-- player finding the new consent card would be permanently absent from the ledger
-- with no marker. The player's own transaction history on the player's own disk
-- raises no consent question, so this file writes observations ALWAYS; the `ledger`
-- grant gates only which rows the helper may read. The in-game Ledger and Dashboard
-- read local rows regardless.

local ADDON_NAME, BBB = ...

-- ── The per-character SavedVariables file ───────────────────────────────────

-- The global the `## SavedVariablesPerCharacter:` line in every TOC names.
local LEDGER_SV_GLOBAL = "BootyBayBrokerCharDB"

_G[LEDGER_SV_GLOBAL] = _G[LEDGER_SV_GLOBAL] or {}

-- ── Shipped tunables, read at CALL time ─────────────────────────────────────
--
-- `AppData.lua` loads after this file and may carry a deliberate override, so every
-- one of these is read through BBB.StoredBound at use rather than captured here —
-- and an unreadable override falls back to the shipped value rather than unbounding
-- anything. The switch is a boolean and is read as `~= false` for the same reason:
-- an override that is not the literal `false` is not a revocation.

-- The lane's kill switch. Off severs capture, storage and — because there is
-- nothing to read — the views. It GRANTS nothing when on, in the
-- IN_GAME_PRICE_DELIVERY_ENABLED tradition.
--
-- There is deliberately NO addon-side "local-only" switch beside it. The helper
-- drains `BootyBayBrokerCharDB.ledger.rows` straight from disk, and no addon switch
-- reaches that file, so one here could only ever close this file's own mirror of the
-- drain (`LedgerDrainSet`) and never the upload itself. The lever that keeps a
-- ledger local is the helper's per-lane `ledger` consent and its collector switch.
if BBB.LEDGER_ENABLED == nil then BBB.LEDGER_ENABLED = true end

-- The shipped queue cap, mirroring BBB.WORKFLOW_RECEIPT_QUEUE_MAX for the same
-- reason: a few offline days of an active seller's evidence survives, and the
-- structural ceiling below is what a hand-edited override cannot cross.
BBB.LEDGER_QUEUE_MAX = BBB.LEDGER_QUEUE_MAX or 500

-- Standalone mode's local store cap (see "Standalone mode" below). The player's own
-- history and the only copy there is, so it is never evicted to make room: at the cap
-- a new row is refused and counted, and the Ledger section's footer says so. Rows
-- leave it by age (BBB.LEDGER_RETAIN_DAYS) or by the player's own press, nothing else.
BBB.LEDGER_LOCAL_MAX = BBB.LEDGER_LOCAL_MAX or 1000

-- The seen-set cap. Above BBB.OWNED_AUCTIONS_MAX (500) on purpose, so a seller at
-- the listing cap cannot evict inside one mailbox cycle and re-mint a sale the
-- server has already booked.
BBB.LEDGER_SEEN_OBSERVATIONS_MAX = BBB.LEDGER_SEEN_OBSERVATIONS_MAX or 600

-- How long an ALREADY-ACKNOWLEDGED row is kept. Rows nobody acknowledged are never
-- pruned by age: durable history lives on the website, and a row that never reached
-- it is the only copy there is. Standalone mode's local store, which nothing ever
-- acknowledges, keeps EVERY row this long (see "Standalone mode"): there the window
-- is the ledger's own rule, not an upload's.
BBB.LEDGER_RETAIN_DAYS = BBB.LEDGER_RETAIN_DAYS or 90

-- ── Structural ceilings (file-local, deliberately) ──────────────────────────
--
-- File-local for the reason WorkflowReceipts.lua keeps MAX_WORKFLOW_RECEIPT_ROWS
-- file-local: `AppData.lua` is arbitrary Lua executed in the addon sandbox, and a
-- ceiling published on BBB is a ceiling it can raise. A tunable may lower the
-- effective cap; nothing may lift it past these.
local MAX_LEDGER_ROWS = 1000
local MAX_LEDGER_SEEN_OBSERVATIONS = 600

-- The local store's ceiling, the same thousand rows the views were measured against:
-- `BBB:LedgerSummary` unpacks every row it holds on each paint, and a store that only
-- ever grows is the one place a larger ceiling would be reached.
local MAX_LEDGER_LOCAL_ROWS = 1000

-- The mail sales a full local store refused and is still waiting to record, one
-- pre-image each (`noteRefusedInvoice`). Past one modern inbox's worth of mail
-- (BBB.MAIL_MAX_MAILS), so every invoice a sweep can see fits with room to spare for
-- the ones whose mail left without a sweep seeing it go.
local MAX_LEDGER_LOCAL_REFUSED = 128

-- Keyed rows the store may hold. The helper's reader bounds each interning table —
-- `chars`, `names` and `keys` alike — at 512 entries, and `keys` holds one entry per
-- INVOICE row. A store past this would hand the helper invoice rows whose pre-image
-- the reader had already dropped, and a keyless invoice row cannot be deduplicated
-- across a reload at all, so the row would be refused there instead of here. Bound
-- it where the write happens.
local MAX_LEDGER_KEYED_ROWS = 512

-- Interning-table bounds. `names` is the reader's stated NAMES_MAX; `chars` is
-- generous for a PER-CHARACTER file, which holds one character plus whatever an
-- account rotation left behind.
local MAX_LEDGER_ITEM_NAMES = 400
local MAX_LEDGER_CHARACTERS = 64

-- Text bounds, in BYTES. The reader admits a 64-UTF-16-unit bare player name; four
-- bytes per unit admits every UTF-8 spelling without teaching this Lua 5.1 client
-- an encoder. The other fields retain their narrower producer contracts.
local MAX_LEDGER_CHARACTER_BYTES = 256
local MAX_LEDGER_REALM_BYTES = 64

-- The pre-image, bounded in the reader's unit for the item name's reason below:
-- `savedvars.rs` holds `keys` and the seen-set to 256 UTF-16 units, and the wire
-- carries only the digest. A ruRU sale spells every text component in Cyrillic at
-- two bytes a character, so 256 BYTES refused a sale with a long item name that the
-- whole pipeline could carry, on every sweep for as long as its mail sat there.
local MAX_LEDGER_PRE_IMAGE_UNITS = 256

-- The item name is bounded in the READER'S OWN UNIT rather than in bytes: the wire
-- is `StoredText(64)` in UTF-16 units and `savedvars.rs` holds the `names` table to
-- exactly that. A byte bound can only miss in one of two directions. Sixty-four
-- BYTES is thirty-two Cyrillic or twenty-one CJK characters, so it refused names the
-- wire carries; four times that admits a 256-character ASCII name the reader then
-- drops from `names` — and a row whose name index resolves to nothing is dropped
-- whole at the drain. Counting the units is the one bound that is neither.
local MAX_LEDGER_ITEM_NAME_UNITS = 64

-- Rows one admission may evict. `table.remove(rows, 1)` is O(n), so an unbounded
-- trim over a store that overshot its cap — a lowered override, or a file written
-- by a build with a larger one — would spend O(n*k) inside the mailbox turn the
-- 2 ms per-turn budget belongs to. Past the bound the newcomer is REFUSED with
-- `overflow` and the loss is counted, which is visible; spending the frame is not.
local MAX_LEDGER_EVICTIONS_PER_ADMISSION = 32

-- The highest occurrence ordinal an invoice pre-image may carry: the wire's
-- `.min(1).max(64)`, and `Mail.lua`'s MAX_INVOICE_OCCURRENCE. It also bounds the
-- probe that forgets one family of identical sales from the seen-set.
local MAX_INVOICE_OCCURRENCE = 64

-- How often the maintenance pass re-walks the rows for retention. The reclamation
-- half is O(1) and runs on every touch; the retention half is a scan and does not
-- need to.
local LEDGER_RETENTION_INTERVAL = 60

local DAY_SECONDS = 24 * 60 * 60

-- The item-id range Postgres int4 and the client agree on. Ids are 1-based on a live
-- client, so 0 is not a small id — it is the absence this store writes as an empty
-- token.
local PG_INT4_MAX = 2147483647

-- ── The closed vocabularies ─────────────────────────────────────────────────
--
-- ON-DISK CODES, declared here rather than derived from anything: a reorder of the
-- wire vocabulary must never silently remap rows already written to a player's
-- disk. `savedvars.rs`'s LEDGER_KIND_BY_CODE and LEDGER_BASIS_BY_CODE are the same
-- tables read from the other side, and `support/ledger_vectors.lua` carries the
-- third copy the suite cross-checks both against.

local LEDGER_KIND_CODES = {
    sale_invoice_observed = 1,
    purchase_observed = 2,
    post_observed = 3,
    cancel_observed = 4,
    vendor_sale_observed = 5,
    vendor_purchase_observed = 6,
    mail_sent_observed = 7,
    craft_observed = 8,
}

local LEDGER_KIND_BY_CODE = {}
for kind, code in pairs(LEDGER_KIND_CODES) do LEDGER_KIND_BY_CODE[code] = kind end

local LEDGER_BASIS_CODES = {
    mail_invoice = 1,
    client_event = 2,
    bag_diff = 3,
    confirm_time_unverified = 4,
}

local LEDGER_BASIS_BY_CODE = {}
for basis, code in pairs(LEDGER_BASIS_CODES) do LEDGER_BASIS_BY_CODE[code] = basis end

-- Which basis each kind may carry, and the DEFAULT for the kinds that have exactly
-- one: `basis` is required on every row of this lane because it is the honesty the
-- lane turns on — a legacy-AH click the client never confirms is booked as an
-- unverified intent, not as a sale that happened — but a producer whose kind admits
-- one value only should not have to say it twice.
local LEDGER_BASIS_BY_KIND = {
    sale_invoice_observed = { mail_invoice = true },
    purchase_observed = { client_event = true, confirm_time_unverified = true },
    post_observed = { client_event = true, confirm_time_unverified = true },
    cancel_observed = { client_event = true, confirm_time_unverified = true },
    vendor_sale_observed = { bag_diff = true },
    vendor_purchase_observed = { bag_diff = true },
    mail_sent_observed = { client_event = true, confirm_time_unverified = true },
    craft_observed = { client_event = true, confirm_time_unverified = true },
}

local LEDGER_DEFAULT_BASIS = {
    sale_invoice_observed = "mail_invoice",
    vendor_sale_observed = "bag_diff",
    vendor_purchase_observed = "bag_diff",
    purchase_observed = "client_event",
    post_observed = "client_event",
    cancel_observed = "client_event",
    mail_sent_observed = "client_event",
    craft_observed = "client_event",
}

-- The kinds whose evidence can be RE-READ, and so the only ones that carry a
-- pre-image. Mail is the sole re-readable source: an unread invoice answers on
-- every session until the player takes it, so a second /reload would mint a second
-- row and the ledger would count one sale twice. A confirm-time event happened
-- once and cannot be observed again, so its ordinal alone carries uniqueness.
local LEDGER_OBSERVATION_KEY_KINDS = { sale_invoice_observed = true }

-- Which kind carries which frozen cell. Declared as their own sets rather than
-- reusing the one above: `sale_invoice_observed` happens to be both the re-readable
-- kind AND the one with an expiry today, and a second re-readable source would make
-- the shared table silently wrong for one of the two questions.
local LEDGER_EXPIRY_EPOCH_KINDS = { sale_invoice_observed = true }
local LEDGER_OUTPUT_QTY_KINDS = { craft_observed = true }

-- Which kind may carry the OPTIONAL fourteenth cell. Its own set for the same reason
-- the two above are: `craft_observed` happens to be both the kind with an output
-- quantity AND the kind with a recipe today, and one shared table would be silently
-- wrong for one of the two questions the day a second producer appears.
local LEDGER_RECIPE_SPELL_KINDS = { craft_observed = true }

-- The flag word's bits, mirroring savedvars.rs's LEDGER_FLAG_* constants. Every
-- one of them is a statement about a MAIL, which is why a vendor diff or a craft
-- writes a zero here rather than inventing a claim it has no evidence for.
local LEDGER_FLAG_INBOX_TRUNCATED = 1
local LEDGER_FLAG_COMMODITY = 2
local LEDGER_FLAG_CONSIGNMENT_UNREPORTED = 4
local LEDGER_FLAG_BUYER = 8
local LEDGER_FLAG_ATTACHED_MONEY_UNREPORTED = 16

-- ── The market's vocabularies ───────────────────────────────────────────────
--
-- The wire's, not this addon's. `GetGameVersion` answers the POOL slug (the five
-- uploadable ones plus `wrath`/`cata`/`classic-era`), while the ledger and
-- professions lanes are keyed by the wire's FLAVOUR enum, `WORKFLOW_FLAVORS` — eight
-- members since decision D58, because Season of Discovery is its own market and
-- three of the eight map to no uploadable pool at all. A slug this table cannot
-- place writes NO market rather than the nearest one: attributing a sale to the
-- wrong economy is not a degradation, it is a wrong number on the player's own books.
--
-- A MISSING ROW HERE CLOSES A LANE, which is what `forever`'s absence cost. The
-- helper does not derive this token: `parse_ledger_market_cursor` reads
-- `market.gameVersion` straight off this store and holds it to `WORKFLOW_FLAVORS`
-- (`savedvars.rs`, `ledger_market_flavor_ok`), so what this table writes is what
-- travels — and a file that names no market has every row refused at the drain,
-- counted rather than defaulted. So while `forever` was absent a Forever player's
-- ledger stayed on their disk with the lane granted and nothing to say why.
--
-- `forever` is the LITERAL slug on both sides, the eighth `WORKFLOW_FLAVORS` member
-- and the same word the scan lane, the `game_versions` row and the install flavour
-- already use — unlike `retail`, which the wire spells `mainline`, and
-- `classic-era`, which it spells with an underscore. An older helper that does not
-- know the member yet drops the market exactly as it did when the row was missing:
-- the same refusal, no new failure mode.
local WIRE_FLAVOR_BY_GAME_VERSION = {
    retail = "mainline",
    mists = "mists",
    tbc = "tbc",
    wrath = "wrath",
    cata = "cata",
    forever = "forever",
    ["classic-era"] = "classic_era",
}

-- The special-mode prefix `GetUploadRegionKey` carries, and the flavour it means.
-- Hardcore has NO row: it is an Era client with an isolated economy the wire has no
-- member for, so it keeps `classic_era` and loses only the prefix — which is the
-- honest reading, since the wire cannot spell the distinction either way.
local WIRE_FLAVOR_BY_SPECIAL_MODE = { ["SoD-"] = "sod" }

-- `CharacterRegion` and `Faction`, the two closed enums the market's own fields are
-- bounded by. CN is deliberately absent from the first: the addon can resolve it
-- (`REGION_BY_ID[5]`) and the wire has no member for it, so a CN client keeps its
-- LOCAL ledger and never drains — which is what a fail-closed identity boundary
-- costs, and it is cheaper than a batch the route answers 400 for.
local LEDGER_MARKET_REGIONS = { US = true, EU = true, KR = true, TW = true }
local LEDGER_MARKET_FACTIONS = { Alliance = true, Horde = true, Neutral = true }

-- ── Shared value shapes ─────────────────────────────────────────────────────

-- The positive-safe-integer shape every ordering token in this family is held to.
local function validSafeInteger(n)
    return type(n) == "number" and n > 0 and n < 2 ^ 53 and n == math.floor(n)
end

-- A copper figure a cell may carry: a non-negative integer inside the range a JSON
-- number represents exactly, which is the bound the server's own copper schema
-- applies. A value past it costs its row here instead of 400ing the batch it would
-- have travelled in.
local function validCopper(n)
    return type(n) == "number" and n >= 0 and n < 2 ^ 53 and n == math.floor(n)
end

local function validCount(n, ceiling)
    return type(n) == "number" and n >= 0 and n <= ceiling and n == math.floor(n)
end

local function validItemId(n)
    return type(n) == "number" and n >= 1 and n <= PG_INT4_MAX and n == math.floor(n)
end

local function boundedText(value, maxBytes)
    return type(value) == "string" and #value > 0 and #value <= maxBytes
end

-- Whether `value` is text the helper's reader will hold: well-formed UTF-8, no NUL,
-- and between one and `maxUnits` UTF-16 code units, which is how Rust's `&str`
-- admission and `bounded_text_ok` read it. WoW's Lua has no UTF-8 library, so the
-- sequences are validated while they are counted: one unit through U+FFFF, two for a
-- supplementary character, and an overlong form, a surrogate or a stray
-- continuation byte is not text. Bridge.lua validates the workflow plan's character
-- fields the same way.
local function continuation(value, index)
    local byte = value:byte(index)
    return byte ~= nil and byte >= 0x80 and byte <= 0xBF
end

local function wireText(value, maxUnits)
    if type(value) ~= "string" or #value == 0 then return false end
    -- Four bytes is the most one unit can cost, so a longer string is refused before
    -- it is walked.
    if #value > maxUnits * 4 then return false end
    local units, index, length = 0, 1, #value
    while index <= length do
        local lead = value:byte(index)
        local size, width
        if lead >= 0x01 and lead <= 0x7F then
            size, width = 1, 1
        elseif lead >= 0xC2 and lead <= 0xDF then
            size, width = 2, 1
        elseif lead >= 0xE0 and lead <= 0xEF then
            size, width = 3, 1
        elseif lead >= 0xF0 and lead <= 0xF4 then
            size, width = 4, 2
        else
            return false
        end
        for offset = 1, size - 1 do
            if not continuation(value, index + offset) then return false end
        end
        local second = value:byte(index + 1)
        if (lead == 0xE0 and second < 0xA0) or (lead == 0xED and second > 0x9F)
            or (lead == 0xF0 and second < 0x90) or (lead == 0xF4 and second > 0x8F) then
            return false
        end
        units = units + width
        if units > maxUnits then return false end
        index = index + size
    end
    return true
end

-- ── The store ───────────────────────────────────────────────────────────────

local function switchOn(value)
    return value ~= false
end

local function laneEnabled()
    return switchOn(BBB.LEDGER_ENABLED)
end

-- The character this file belongs to, as the client spells it. It is a REQUIRED
-- cell: the reader drops a row whose `charIdx` resolves to nothing, so a client
-- that cannot name the character cannot file a row at all.
local function playerName()
    local name = BBB:GetPlayerName()
    if not boundedText(name, MAX_LEDGER_CHARACTER_BYTES) then return nil end
    return name
end

-- One of this addon's OWN accessors, feature-detected and pcall'd like every client
-- read here. A scoped copy of the addon table may not carry the method, and an
-- accessor that raises inside a mailbox sweep would take the sweep down — so an
-- absent one, a non-callable one and a raising one all answer the same nil.
local function guardedSelf(self, name, ...)
    local f = self[name]
    if type(f) ~= "function" then return nil end
    local ok, value = pcall(f, self, ...)
    if not ok then return nil end
    return value
end

-- The addon's OWN clock, read through that same door, and one reader for every call
-- site here rather than an inline chain per site.
--
-- `BBB:ServerNow` is an accessor like any other on this table, so it inherits the
-- threat model above: an absent one, a non-callable one and a raising one all answer
-- nil. That matters more here than at a display surface — the admission chokepoint
-- is reached from the mailbox sweep, so a raise would end the sweep instead of
-- costing one row, and `maintain` is reached from `BBB:LedgerState()`, so the same
-- raise would cost the Ledger footer its read.
--
-- The value gate is the union of what every site checked separately: a positive,
-- non-NaN number. `usableClock` in Constants.lua already refuses a NaN, but a scoped
-- copy of the addon table is exactly the input class this file does not assume
-- anything about.
local function addonClock(self)
    local seconds = guardedSelf(self, "ServerNow")
    if type(seconds) ~= "number" or seconds ~= seconds or seconds <= 0 then
        return nil
    end
    return seconds
end

-- ── The one translation into the wire's flavour vocabulary ──────────────────
--
-- The addon names a client by its POOL slug (`retail`, `classic-era`, `tbc`, `mists`,
-- `forever`) and carries its region as an UPLOAD TOKEN that may wear an Era mode
-- prefix (`SoD-US`, `HC-US`). The wire names the same client by its FLAVOUR
-- (`mainline`, `classic_era`, `sod`, ...) and its region by the bare four-member code.
-- Three of the eight tokens coincide, which is exactly why a lane that sent the pool
-- slug straight through looked correct on the flavours anybody tested it on.
--
-- PUBLISHED BECAUSE TWO LANES SEND IT. The ledger's market is one; `Professions.lua`'s
-- upload identity is the other, and it was sending the pool slug into a field the
-- server validates against the flavour enum — 400 on Retail, on Era and on SoD, every
-- capture generation. A second copy of the two maps below would be a second answer to
-- "what is this client called", so there is one door and both lanes take it.
--
-- `Ledger.lua` loads before `Professions.lua` on every manifest (Mainline, Mists,
-- TBC, Vanilla), so the door is open wherever it is knocked on; the call is at
-- capture time regardless.
--
-- Answers nil — both values — where the client cannot be placed on either axis. Every
-- caller fails closed on that, because the alternative is a record the route refuses
-- and a batch the helper retires with quarantine evidence.
function BBB:UploadFlavorAndRegion()
    -- A build the interface map cannot place has NO honest flavour: it would
    -- inherit Era's, which is a claim about a client nobody ran this on.
    if guardedSelf(self, "UnmappedInterface") then return nil end

    local regionKey = guardedSelf(self, "GetUploadRegionKey")
    if type(regionKey) ~= "string" then return nil end
    -- The upload token is `<prefix><CODE>`; the wire's enum has a member for the
    -- code alone, so the prefix is split off here and read as a flavour below.
    local prefix, region = regionKey:match("^(%a+%-)(%u+)$")
    if not region then prefix, region = "", regionKey end
    if not LEDGER_MARKET_REGIONS[region] then return nil end

    local flavor = WIRE_FLAVOR_BY_GAME_VERSION[guardedSelf(self, "GetGameVersion")]
    if not flavor then return nil end
    -- Forever has only registered plain US/EU upload identities. Preserve the
    -- scan/character boundary before stripping a mode prefix: normalizing HC-US
    -- here would open ledger/professions against a market those lanes reject.
    if flavor == "forever"
        and guardedSelf(self, "IsCharacterUploadSupported", regionKey) ~= true then
        return nil
    end
    if flavor == "classic_era" then
        flavor = WIRE_FLAVOR_BY_SPECIAL_MODE[prefix] or flavor
    end
    return flavor, region
end

-- The market this per-character file belongs to, in the WIRE's vocabulary, or nil
-- when any axis is unresolved.
--
-- Every axis fails CLOSED, and the whole table goes with it rather than the field:
-- `market` is required on every wire row, so a partial one would compose a row the
-- route answers 400 for. The two the wire spells `null` are `realm` and `faction` —
-- and only `faction` is optional HERE, because a character with no readable faction
-- is a real state (a Pandaren still on the Wandering Isle, or a client that cannot
-- say) while a character with no readable realm is an identity the client has not
-- finished loading, which is the state to wait out rather than to record.
-- `guardedSelf`'s two-value twin: the resolver above answers a PAIR, and this file's
-- threat model is that `self` is a scoped copy which may carry neither the method nor
-- a working one.
local function wireFlavorAndRegion(self)
    local resolve = self.UploadFlavorAndRegion
    if type(resolve) ~= "function" then return nil end
    local ok, flavor, region = pcall(resolve, self)
    if not ok then return nil end
    return flavor, region
end

local function marketFor(self)
    local flavor, region = wireFlavorAndRegion(self)
    if flavor == nil then return nil end

    local realm = guardedSelf(self, "GetUploadRealmName")
    if not boundedText(realm, MAX_LEDGER_REALM_BYTES) then return nil end

    local faction = guardedSelf(self, "GetUploadFaction")
    if not LEDGER_MARKET_FACTIONS[faction] then faction = nil end

    return {
        gameVersion = flavor,
        region = region,
        realm = realm,
        faction = faction,
    }
end

local function sameMarket(a, b)
    return a.gameVersion == b.gameVersion and a.region == b.region
        and a.realm == b.realm and a.faction == b.faction
end

-- Bridge.lua's `ConfirmRulesetKey` for a market's region: whether the live WoW Forever
-- ruleset reading confirms it. Reached through `self` and pcall'd like every other
-- accessor this file reads; a copy of the addon table without it confirms, and one
-- that raises confirms nothing.
local function rulesetConfirms(self, region)
    local confirm = self.ConfirmRulesetKey
    if type(confirm) ~= "function" then return true end
    local ok, confirmed = pcall(confirm, self, region)
    return ok and confirmed == true
end

-- Keep the file's market current, re-derived on every touch.
--
-- A per-character file is one character on one realm, but NOT one faction for its
-- life: a paid faction change keeps the same WTF character folder, and a Pandaren
-- starts Neutral and chooses a side later. The market used to be written once per
-- file, so every row after either change travelled with the old faction — and a
-- Classic auction house is faction-split, so those sales named the wrong house.
-- The derivation is a handful of accessor reads, and it replaces the table only
-- when an axis actually moved.
--
-- What it cannot do is re-attribute the rows already on disk: the market is ONE
-- store-level table the helper hands to every row it projects, so a row recorded
-- before a change and not yet uploaded travels with the new one. That is the
-- bounded half a per-row market cell (a helper and wire change) would remove.
--
-- A touch that cannot derive a market leaves what is there. The identity APIs
-- answer nothing between LOADING_SCREEN_ENABLED and LOADING_SCREEN_DISABLED, and a
-- loading screen is not a market change; the same rule is what lets a store whose
-- first row landed inside that window heal on a later touch.
--
-- THE WOW FOREVER RULESET IS RE-READ AT BOTH ENDS (Bridge.lua `ConfirmRulesetKey`). A
-- market bound under a normal ruleset reading names the normal Forever market, and the
-- helper hands every unsent row the store's ONE market: so when the client later reports
-- Hardcore, the Hardcore sales recorded from then on would ship as normal Forever sales.
-- `marketFor` answers nil for a Hardcore identity (no wire flavour carries one yet),
-- which by the rule above leaves the stale binding standing — so the binding already held
-- is checked first and UNBOUND whenever the live reading does not confirm it: on a
-- contradiction, which also re-keys the session, and — under the strict rule
-- (Constants.lua `FOREVER_RULESET_FAIL_CLOSED`, off until the Hardcore release) — on a
-- reading that cannot be taken, which closes this lane with every other Forever lane
-- (Constants.lua `foreverRulesetPrefix`). The rows stay on this device, unsent, exactly
-- as a Hardcore character's rows do from login, and a later touch under a reading that
-- confirms a normal market binds it again. A binding about to be written is refused on
-- the same terms. Only a `forever` market carries the question; every other flavour's
-- binding is untouched.
local function refreshMarket(self, store)
    local held = store.market
    if type(held) == "table" and held.gameVersion == "forever"
        and not rulesetConfirms(self, held.region) then
        store.market = nil
    end
    local market = marketFor(self)
    if market == nil then return end
    if market.gameVersion == "forever" and not rulesetConfirms(self, market.region) then
        return
    end
    if type(store.market) == "table" and sameMarket(store.market, market) then return end
    store.market = market
end

-- A fresh copy of the store's market for a record the views and the drain hold.
-- Never the live table: a caller that held it could rewrite the market every row
-- composes its wire event with.
local function copyMarket(market)
    if type(market) ~= "table" then return nil end
    return {
        gameVersion = market.gameVersion,
        region = market.region,
        realm = market.realm,
        faction = market.faction,
    }
end

local function characterDb()
    local db = _G[LEDGER_SV_GLOBAL]
    if type(db) ~= "table" then
        db = {}
        _G[LEDGER_SV_GLOBAL] = db
    end
    -- The per-character file's own DB-ROOT shape stamp, the twin of Core.lua's
    -- `db.global.svSchema`. The helper reads it by name and refuses only a
    -- PLAUSIBLE stamp above what it understands, so writing it is what lets a
    -- future shape change be refused rather than half-read.
    db.svSchema = BBB.SV_SCHEMA
    return db
end

-- ── Standalone mode: the store the helper never reads ───────────────────────
--
-- An install no desktop app has ever written (owner 2026-09-29: every in-game feature
-- works without the desktop app) has no collection generation, and the store below is
-- scoped to one: it is the store the helper drains, so it neither writes nor reads a
-- row without one. Design decision 18 says this file writes always, so such an install
-- records into a SECOND store of its own, `BootyBayBrokerCharDB.localLedger`, which
-- nothing uploads.
--
-- STANDALONE is Bridge.lua's definition (`BBB:IsStandalone`): the policy is unwritten
-- (`BBB:CollectionPolicyUnwritten()`) AND `db.global.appDataPolicySequenceFloor` is
-- absent, so no helper has ever written this install. A hand-replaced install — the
-- floor set, the shipped placeholder loaded and refused as unsequenced — is NOT
-- standalone and keeps this lane shut with every other one.
--
-- THE HELPER'S READER NEVER SELECTS IT. The one reader of this file is
-- `desktop/src-tauri/src/savedvars.rs` `parse_character_db_cursor` (reached through
-- `read_character_stores` -> `read_character_store` -> `parse_character_store`), and
-- its match takes exactly two fields of the `BootyBayBrokerCharDB` table,
-- `Some("ledger")` and `Some("professions")`, and skips every other one whole
-- (`_ => value.skip_value()?`). `localLedger` is a SIBLING of `ledger`, never a field
-- inside it, so the reader skips it before it parses a cell. `test_ledger.lua` reads
-- that match off the Rust source and fails the day it names this key.
--
-- THE PLAYER'S OWN HISTORY, billed like the other player-written stores (Constants.lua's
-- local-first block): the SavedVariables budget never evicts it, and a write past its
-- cap is REFUSED and counted — the Ledger section's footer says so in a sentence. Two
-- rules remove rows, and both are the ledger's own rather than the budget's: AGE, the
-- generation store's BBB.LEDGER_RETAIN_DAYS window applied to every row here (nothing
-- here is ever acknowledged, so the window alone decides; `maintainLocal`), and the
-- PLAYER'S PRESS, the Ledger footer's clear (`BBB:LedgerLocalClear`). Without them a
-- full store refused every row for good and nothing the player could do made room.
-- A refused MAIL SALE is the one refusal that can come back: its invoice stays readable
-- while the mail sits unread, so the store keeps its pre-image in `refusedInvoices`
-- rather than in the seen-set, the next mailbox sweep offers it again, and once room
-- is made it is recorded (`noteRefusedInvoice`).
-- When a desktop app later connects, new rows go to the generation store and this one
-- stays readable as history, under the same window: never merged into a store the
-- helper drains, and never uploaded.
--
-- The rows are the generation store's rows, cell for cell (`packRow`, `unpackRow`), so
-- the views read both through one arithmetic. What the local store does NOT carry is
-- everything that exists for the upload: no generation, no identity, no watermark, no
-- capture floor, no market.
local LOCAL_LEDGER_KEY = "localLedger"

-- The local store's own shape stamp: a store a newer build wrote is refused rather
-- than written over (the CraftQueue.lua and VendorHistory.lua rule).
local LOCAL_LEDGER_SHAPE = 1

-- Is this install running standalone? Bridge.lua's `BBB:IsStandalone` is the one
-- definition, read through `guardedSelf` because a raising predicate would cost the
-- producer its row.
local function standalone(self)
    return guardedSelf(self, "IsStandalone") == true
end

-- PEEK at the local store without creating it, strict about every table a reader
-- walks for `peekStore`'s reason. `bookkeeping` asks for the seen-set too, which the
-- producers' reads walk and the views do not.
local function peekLocal(bookkeeping)
    if not laneEnabled() then return nil end
    local db = _G[LEDGER_SV_GLOBAL]
    if type(db) ~= "table" then return nil end
    local store = db[LOCAL_LEDGER_KEY]
    if type(store) ~= "table" or store.v ~= LOCAL_LEDGER_SHAPE then return nil end
    if type(store.rows) ~= "table" or type(store.keys) ~= "table" then return nil end
    if type(store.chars) ~= "table" or type(store.names) ~= "table" then return nil end
    if bookkeeping and (type(store.seen) ~= "table" or type(store.seenOrder) ~= "table") then
        return nil
    end
    return store
end

-- PEEK at the store without creating or rescoping anything: the existing sub-table,
-- but only when it is a table AND already scoped to the CURRENT account generation.
-- Every read-side consumer goes through here, so observing the ledger never CREATES
-- bookkeeping in SavedVariables for an install that has recorded nothing.
--
-- STRICT about the tables a reader walks, and the strictness is the point rather
-- than tidiness: `#store.rows` on a scalar RAISES, and a raise inside a tooltip
-- hook or a frame's OnShow takes the surface down. A corrupt store reads as an
-- EMPTY one — the fail-closed read posture — and the write path decides separately
-- whether it can heal (bookkeeping) or must refuse (evidence).
--
-- In standalone mode the LOCAL store answers in its place, and the second value says
-- so: the producers' reads (the seen-set, a buyer invoice already booked) are about
-- the store their rows land in, and only the upload's own reads (the drain, the
-- acknowledgement) must tell the two apart.
local function peekStore(self)
    if not laneEnabled() then return nil end
    local generation = self:CollectionGeneration()
    if not generation then
        if not standalone(self) then return nil end
        local held = peekLocal(true)
        if held == nil then return nil end
        return held, true
    end
    local db = _G[LEDGER_SV_GLOBAL]
    if type(db) ~= "table" then return nil end
    local store = db.ledger
    if type(store) ~= "table" then return nil end
    if store.generation ~= generation then return nil end
    if type(store.rows) ~= "table" or type(store.keys) ~= "table" then return nil end
    if type(store.chars) ~= "table" or type(store.names) ~= "table" then return nil end
    if type(store.seen) ~= "table" or type(store.seenOrder) ~= "table" then return nil end
    return store, false
end

-- Release the store's normal WoW Forever market once the client positively reports
-- Hardcore (Constants.lua `ForeverRulesetHardcore`) — the reset's reach into this
-- file, for a re-key some OTHER write noticed. A session that records no ledger row
-- after the client reports Hardcore would otherwise flush a normal-market binding over
-- the rows recorded before it. Released rather than rebound, so those rows stay on
-- this device. A reading that merely cannot be taken does not release it here, as it
-- withdraws nothing else: under the strict rule `refreshMarket` already closes the
-- lane at this lane's own next write while the reading cannot answer, and binds the
-- market again once it does (with the rule off, that reading is a normal ruleset).
-- Published for Core's `ResetRulesetIdentity`, the one caller; it reads the store
-- without creating one.
function BBB:ReleaseRulesetLedgerBinding()
    if type(self.ForeverRulesetHardcore) ~= "function" or not self:ForeverRulesetHardcore() then
        return
    end
    local store = peekStore(self)
    if not store then return end
    local held = store.market
    if type(held) == "table" and held.gameVersion == "forever" then store.market = nil end
end

-- ── The previous era's rows ─────────────────────────────────────────────────
--
-- The helper rotates the account generation on an account switch, on sign-out and
-- sign-in, and on token expiry, and the drain is generation-gated: a row captured
-- under one era can never ship under the next. That is a fact about the UPLOAD. The
-- rotation used to reset the whole store for it, so the in-game Ledger and
-- Dashboard went empty the moment the generation changed and the next row wiped
-- the player's history — the only copy a local-only player has.
--
-- So a rotation moves the outgoing era's rows into `store.prior.rows`, which the
-- helper never reads (its reader takes `ledger.rows` and the index keys and skips
-- every other field), and resets only the bookkeeping. A prior row is
-- `{ ordinal, at, packed, preImage }`: the pre-image travels INSIDE it because the
-- `keys` map is the new era's, and it is what lets a re-observed invoice retire its
-- old copy. Prior rows resolve through the same `chars` and `names` tables, which a
-- rotation therefore keeps while any prior row does. They are READ by the summary
-- and the state footer, drained by nothing, and they are the first rows overflow
-- gives up (see `admitRow`).

-- The prior rows, or nil where the store holds none or holds something that is not
-- a list.
local function priorList(store)
    local prior = store.prior
    if type(prior) ~= "table" or type(prior.rows) ~= "table" then return nil end
    return prior.rows
end

-- Every row a VIEW may read, for the in-game Ledger and Dashboard: the store when
-- its interning tables are readable, whatever era it is scoped to, and whether that
-- era is the current one. A store scoped to an era the helper has since rotated
-- away from is the previous era's history until the next row rotates it, and it
-- reads as such rather than as an empty ledger.
local function readableStore(self)
    if not laneEnabled() then return nil end
    local generation = self:CollectionGeneration()
    if not generation then return nil end
    local db = _G[LEDGER_SV_GLOBAL]
    if type(db) ~= "table" then return nil end
    local store = db.ledger
    if type(store) ~= "table" then return nil end
    if type(store.rows) ~= "table" or type(store.keys) ~= "table" then return nil end
    if type(store.chars) ~= "table" or type(store.names) ~= "table" then return nil end
    return store, store.generation == generation
end

-- The rows a rotation carries forward: every prior row already held, then the
-- outgoing era's own rows with their pre-images folded in. Nothing is carried where
-- the interning tables the rows resolve through are not readable — a row that could
-- not be rendered is not worth keeping on disk.
local function outgoingRows(store)
    local out = {}
    if type(store.chars) ~= "table" or type(store.names) ~= "table" then return out end
    local held = priorList(store)
    if held ~= nil then
        for i = 1, #held do
            local row = held[i]
            if type(row) == "table" and validSafeInteger(row[1]) then out[#out + 1] = row end
        end
    end
    if type(store.rows) == "table" then
        local keys = type(store.keys) == "table" and store.keys or {}
        for i = 1, #store.rows do
            local row = store.rows[i]
            if type(row) == "table" and validSafeInteger(row[1])
                and validSafeInteger(row[2]) and type(row[3]) == "string" then
                local preImage = keys[row[1]]
                if type(preImage) ~= "string" then preImage = nil end
                out[#out + 1] = { row[1], row[2], row[3], preImage }
            end
        end
    end
    return out
end

local function bumpCounter(store, field)
    -- The finite-check idiom OwnedAuctions' ownedCount uses: NaN is truthy and
    -- defeats arithmetic forever, and an infinity absorbs every later increment.
    local n = tonumber(store[field])
    if not n or n ~= n or n < 0 or n >= math.huge then n = 0 end
    store[field] = n + 1
end

local function healCounter(store, field)
    local n = tonumber(store[field])
    if not n or n ~= n or n < 0 or n >= math.huge or n ~= math.floor(n) then
        store[field] = 0
    end
end

-- ── The store's own identity ────────────────────────────────────────────────
--
-- `storeRef`: sixteen lowercase hex characters naming ONE instance of this store —
-- this character's file, in this install, since it was last created or rotated.
--
-- WHY A STORE NAMES ITSELF. Every character's store counts its capture ordinals from 1
-- under the same account generation, so an ordinal says nothing about WHICH store it
-- belongs to. The helper used to acknowledge the whole device with one value (the
-- highest ordinal it had accepted from any store) and rendered it into every
-- `AppData.lua`, so an alt whose rows no helper had sent read them as acknowledged up
-- to another character's ordinal: they aged out, and overflowed as "already uploaded"
-- while the website showed a short ledger as complete. Now the helper keys each
-- acknowledgement by this token (`ledgerStoresUploadedThrough`, Bridge.lua) and a store
-- applies only its own.
--
-- It is also what tells the helper that a file restarted. A per-character file lost to
-- a WTF reset comes back as a new store counting from 1 under the same generation, and
-- the helper's upload mark for the old one would have skipped its first rows as sent;
-- a new instance has a new token, so the helper starts it from nothing.
--
-- Minted, not derived: nothing in game names an install or a WTF folder. The token is
-- the clock plus two random draws, which is unique enough for the handful of stores one
-- player's helper reads, and it carries no identity of its own.
local LEDGER_STORE_REF_BYTES = 16

local function validStoreRef(value)
    return type(value) == "string" and #value == LEDGER_STORE_REF_BYTES
        and value:find("^[0-9a-f]+$") ~= nil
end

-- `%04x` per sixteen bits, because PUC 5.1's `%x` casts through a `long` that is 32
-- bits on Windows builds (the reason `token` below spells money with `%.0f`).
local function mintStoreRef(self)
    local seconds = math.floor(addonClock(self) or 0)
    local random = math.random
    local function draw()
        if type(random) ~= "function" then return 0 end
        local ok, value = pcall(random, 0, 65535)
        if not ok or type(value) ~= "number" then return 0 end
        return value
    end
    return ("%04x%04x%04x%04x"):format(math.floor(seconds / 65536) % 65536,
        seconds % 65536, draw(), draw())
end

-- The character a store belongs to, `<name>-<realm>` as this addon keys a character
-- everywhere else, or nil while the client cannot say (a loading screen). Stored beside
-- the token as `owner`.
--
-- WHY THE TOKEN NEEDS AN OWNER. The token travels with the file, and players copy
-- character folders: to carry settings to an alt, to a renamed character, or to another
-- WoW account. Two stores then share one name, and the helper tells both the lower of
-- their two marks — so a copy left behind (a renamed or abandoned character) pinned the
-- live store's watermark for the whole era, and a copy nobody drains was told the
-- other's. A store opened by a character other than the one it names is a copy, and
-- takes a name of its own (`ensureStoreIdentity`).
local function ownerKey(self)
    local name = playerName()
    if not name then return nil end
    local realm = guardedSelf(self, "GetUploadRealmName")
    if not boundedText(realm, MAX_LEDGER_REALM_BYTES) then return nil end
    return name .. "-" .. realm
end

-- The watermark the store held under a name it has since given up, or 0.
--
-- `legacyUploadedThru` answers ONE question, which end of the queue overflow gives up
-- (`evictOldest`), and nothing else reads it: not retention, not the drain view, not a
-- row's `uploaded`. Those answer to the store's own acknowledgement, which a new name
-- restarts. Bookkeeping, so a value out of shape reads as none.
local function legacyWatermark(store)
    local n = tonumber(store.legacyUploadedThru)
    if not validSafeInteger(n) then return 0 end
    return n
end

-- Give the store a new name, and restart its watermark.
--
-- The watermark restarts because it acknowledged rows under the OLD name: a store an
-- older build wrote carries the one the device-wide stamp set, which may name another
-- character's ordinals — the exact claim this identity exists to stop — and a restored
-- or copied store carries what the helper said of another instance. So every row reads
-- as unsent until the helper, which starts a new name's store from nothing too, has sent
-- them again under it (the server settles a row it already holds as a duplicate) and
-- acknowledged them by name.
--
-- WHAT THE OLD NAME ACKNOWLEDGED IS KEPT FOR OVERFLOW ALONE. Nothing can acknowledge the
-- new name before the helper reads the flushed file and the next /reload loads its
-- stamp, and a store at its cap evicts on every row in that gap. Booked against the
-- restarted watermark, each eviction of a row the old name had acknowledged counted as
-- a loss, and `overflowLost` lives as long as the era: every later batch declared
-- queueTruncated and the footer called uploaded rows never sent. So the old watermark
-- stays as `legacyUploadedThru`, clamped to the rows this store had written (a stamp
-- from another store may reach past them), and the first stamp the new name applies
-- retires it (`applyStamp`).
local function reidentify(self, store, owner)
    local legacy = legacyWatermark(store)
    local held = tonumber(store.uploadedThru)
    if validSafeInteger(held) and held > legacy then legacy = held end
    local spent = validSafeInteger(store.nextOrdinal) and store.nextOrdinal - 1 or 0
    if legacy > spent then legacy = spent end
    store.legacyUploadedThru = legacy > 0 and legacy or nil
    store.storeRef = mintStoreRef(self)
    store.owner = owner
    store.uploadedThru = 0
end

-- Give a store with no readable identity one, and a copied store one of its own.
--
-- An owner that cannot be read yet names nobody, so it neither re-names the store nor
-- is written; a store with a name and no owner (one named while the client could not
-- say) adopts the character that opens it.
local function ensureStoreIdentity(self, store)
    local owner = ownerKey(self)
    if validStoreRef(store.storeRef) then
        if owner == nil or store.owner == owner then return end
        if type(store.owner) ~= "string" then
            store.owner = owner
            return
        end
    end
    reidentify(self, store, owner)
end

-- The writable store, created on first use and RESCOPED whenever the recorded
-- generation is not the current one. A first use and a rotation are deliberately
-- the same branch: a store that names no generation, a corrupt one, and another
-- era's are all states whose bookkeeping cannot order the current era's rows, and
-- the helper's drain is generation-gated so those rows could never ship anyway. The
-- rows themselves are not thrown away with the bookkeeping: they move to
-- `store.prior.rows`, read by the views and drained by nothing (see above).
--
-- TWO CORRUPTION POSTURES, split on what the field carries — WorkflowReceipts.lua
-- draws the same line for the same reason:
--   * `nextOrdinal`, `rows` and `keys` corrupt UNDER A MATCHING generation fail
--     CLOSED. The ordinal is the uniqueness carrier of the server's dedupe key, the
--     rows are the evidence, and the keys are the hash input; replacing any of them
--     with a fresh table would be the repair destroying what it repairs.
--   * `seen`, `seenOrder`, `retired`, `chars`, `names`, `uploadedThru` and the two
--     overflow counters HEAL at use. The worst a healed watermark costs is one
--     duplicate the server's UNIQUE (user_id, observation_key) absorbs, while failing
--     closed over bookkeeping would wedge the whole lane over state that is not
--     evidence.
local function ledgerStore(self)
    if not laneEnabled() then return nil end
    local generation = self:CollectionGeneration()
    if not generation then return nil end
    local db = characterDb()
    local store = db.ledger
    if type(store) ~= "table" then
        store = {}
        db.ledger = store
    end
    if store.generation ~= generation then
        local carried = outgoingRows(store)
        store.generation = generation
        store.nextOrdinal = 1
        store.uploadedThru = 0
        store.overflowSent = 0
        store.overflowLost = 0
        store.rows = {}
        store.keys = {}
        if #carried > 0 then
            -- The interning tables stay, because the carried rows resolve through
            -- them; `outgoingRows` carried nothing unless both were readable.
            store.prior = { rows = carried }
        else
            store.prior = nil
            store.chars = {}
            store.names = {}
        end
        store.seen = {}
        store.seenOrder = {}
        store.retired = nil
        -- Re-derived rather than carried across: a rotation is the one moment the
        -- store's own bookkeeping is thrown away, and re-reading four accessors is
        -- cheaper than reasoning about whether a market written under another era
        -- still describes this one.
        store.market = nil
        -- A new era is a new store instance: its ordinals restart at 1, so it takes
        -- a new identity on the maintenance pass that follows (`ensureStoreIdentity`),
        -- and nothing an earlier name acknowledged describes its rows.
        store.storeRef = nil
        store.legacyUploadedThru = nil
    end
    if not validSafeInteger(store.nextOrdinal) then return nil end
    if type(store.rows) ~= "table" then return nil end
    if type(store.keys) ~= "table" then return nil end
    if type(store.chars) ~= "table" then store.chars = {} end
    if type(store.names) ~= "table" then store.names = {} end
    if type(store.seen) ~= "table" then
        store.seen = {}
        -- Its retirements stood on the set that just healed away (see forgetSeen).
        store.retired = nil
    end
    if type(store.seenOrder) ~= "table" then store.seenOrder = {} end
    -- The previous era's rows are history, not evidence anything drains, so a
    -- `prior` that is not a list heals away rather than refusing the write.
    if store.prior ~= nil and priorList(store) == nil then store.prior = nil end
    healCounter(store, "uploadedThru")
    healCounter(store, "overflowSent")
    healCounter(store, "overflowLost")
    refreshMarket(self, store)
    return store
end

-- ── The clocks ──────────────────────────────────────────────────────────────

-- The SERVER clock, and only it. BBB:ServerNow() falls back to `time()`, which is a
-- display clock hours off realm time on a client whose GetServerTime is absent or
-- raising — and an expiry bucket derived from a display clock puts the same unread
-- invoice in a different bucket on the next session, which is a different
-- pre-image, a miss on both the seen-set and the server's UNIQUE index, and one
-- sale counted twice. A display clock is not an identity clock.
-- Reached through BBB.ClientCall like every other client read in this addon, so an
-- absent global, a non-callable one and a raising one all answer the same nil: two
-- accessors with one job and different hardening is how the unguarded one
-- regenerates.
local function serverClock()
    local seconds = BBB.ClientCall(_G.GetServerTime)
    if type(seconds) ~= "number" or seconds <= 0 or seconds ~= math.floor(seconds) then
        return nil
    end
    return seconds
end

-- ── Interning ───────────────────────────────────────────────────────────────

-- How many rows have LEFT the store this session, by any door: overflow, retention,
-- or a duplicate retired by its re-observation. Session bookkeeping for the one
-- question the name compactor below asks — "can a scan free anything I have not
-- already failed to free?" — and nothing else reads it.
local rowsRemoved = 0

-- The index of `text` in a bounded interning array, adding it when there is room.
-- Answers nil when the table is full, which the caller reads as "this row names no
-- such string" rather than as a broken reference: the reader DROPS a row whose name
-- index resolves to nothing, and an absent name is the smaller loss.
local function intern(list, text, cap)
    for i = 1, #list do
        if list[i] == text then return i end
    end
    if #list >= cap then return nil end
    list[#list + 1] = text
    return #list
end

-- ── The per-kind detail shapes ──────────────────────────────────────────────
--
-- Four money cells serve eight kinds, so which typed payload field lands in which
-- cell is a DECISION, and it is made once, here, rather than by each producer:
--
--   gross    the transaction's headline money — what the sale realised, what the
--            purchase cost, what the COD will collect.
--   fee      money the house or the system took: the auction consignment, a cancel
--            cost.
--   deposit  a deposit MOVEMENT — the deposit an invoice returned, the deposit a
--            cancel refunded. Never the deposit paid at post time: that is already
--            booked on the post row, and booking it twice is how expenses drift
--            upward on every listing.
--   attached the cash actually OBSERVED moving: the money on an invoice mail, the
--            money attached to a sent mail. It is the cash fact; the other three
--            are the attribution.
--
-- `support/ledger_vectors.lua` carries the same mapping as data and the suite
-- asserts the two agree cell by cell, so a producer story inherits this table
-- instead of answering the question again.

local ITEM_TRADE_KINDS = {
    purchase_observed = true,
    post_observed = true,
    cancel_observed = true,
    vendor_sale_observed = true,
    vendor_purchase_observed = true,
}

-- Reads one item-trade payload into the row's cells, or nil when the shape is not
-- one this lane admits.
local function itemTradeCells(kind, d)
    if not validItemId(d.itemId) then return nil end
    if not validCount(d.qty, PG_INT4_MAX) or d.qty < 1 then return nil end
    if d.unitCopper ~= nil and not validCopper(d.unitCopper) then return nil end
    if not validCopper(d.totalCopper) then return nil end
    local fee, deposit = 0, 0
    if kind == "cancel_observed" or kind == "post_observed" then
        -- A figure the producer could not read stays ABSENT, never 0. A legacy cancel
        -- has no cost reading at all, a cancel with no purse reading has no refund,
        -- and a post whose deposit reader did not answer has no deposit (AHCancel.lua,
        -- AHPost.lua): each passes nil rather than a fabricated zero, and a "0" cell
        -- here reached the website as a reported zero fee and a booked zero deposit.
        -- The summary reads an absent cell as nothing (`summableCopper`), so the
        -- in-game totals do not move.
        if kind == "cancel_observed" then
            fee, deposit = d.cancelCostCopper, d.refundedDepositCopper
        else
            deposit = d.depositCopper
        end
        if fee ~= nil and not validCopper(fee) then return nil end
        if deposit ~= nil and not validCopper(deposit) then return nil end
    elseif kind == "purchase_observed" then
        -- A purchase moves no deposit of its own, so its cell is a known zero unless
        -- a producer names one.
        if d.depositCopper ~= nil then
            if not validCopper(d.depositCopper) then return nil end
            deposit = d.depositCopper
        end
    end
    return {
        itemId = d.itemId,
        itemName = d.itemName,
        qty = d.qty,
        gross = d.totalCopper,
        fee = fee,
        deposit = deposit,
        attached = 0,
        flags = 0,
    }
end

local function invoiceCells(d)
    if not validCount(d.count, PG_INT4_MAX) or d.count < 1 then return nil end
    if not validCopper(d.bidCopper) then return nil end
    if not validCopper(d.buyoutCopper) then return nil end
    if not validCopper(d.depositCopper) then return nil end
    if d.itemId ~= nil and not validItemId(d.itemId) then return nil end
    if d.consignmentCopper ~= nil and not validCopper(d.consignmentCopper) then return nil end
    if d.attachedMoneyCopper ~= nil and not validCopper(d.attachedMoneyCopper) then
        return nil
    end
    -- The emitted set is {buyer, seller} only: `seller_temp_invoice` is counted by
    -- the producer and never booked, because under the placeholder reading one sale
    -- would produce a temp invoice now and the real one an hour later — two mails,
    -- two expiry instants, two rows for one sale.
    if d.invoiceType ~= "buyer" and d.invoiceType ~= "seller" then return nil end
    if not validCount(d.expiryBucket, 2 ^ 53 - 1) then return nil end
    if not validCount(d.expiryEpoch, 2 ^ 53 - 1) then return nil end
    if not validCount(d.occurrence, MAX_INVOICE_OCCURRENCE) or d.occurrence < 1 then
        return nil
    end
    local flags = 0
    if d.inboxTruncated then flags = flags + LEDGER_FLAG_INBOX_TRUNCATED end
    if d.commodity then flags = flags + LEDGER_FLAG_COMMODITY end
    if d.consignmentCopper == nil then flags = flags + LEDGER_FLAG_CONSIGNMENT_UNREPORTED end
    if d.invoiceType == "buyer" then flags = flags + LEDGER_FLAG_BUYER end
    if d.attachedMoneyCopper == nil then
        flags = flags + LEDGER_FLAG_ATTACHED_MONEY_UNREPORTED
    end
    return {
        itemId = d.itemId,
        itemName = d.itemName,
        qty = d.count,
        gross = d.bidCopper,
        fee = d.consignmentCopper or 0,
        deposit = d.depositCopper or 0,
        attached = d.attachedMoneyCopper or 0,
        flags = flags,
        -- The UNBUCKETED instant, frozen at capture beside the 300 s bucket the
        -- pre-image carries. It is REQUIRED on the wire and not derivable from the
        -- bucket: the producer probes b-1/b/b+1 and adopts the STORED bucket on a
        -- hit, so the two legitimately disagree, and re-deriving either from the
        -- other would re-key the sale.
        expiryEpoch = d.expiryEpoch,
    }
end

local function mailSentCells(d)
    local items = d.items
    if items ~= nil and type(items) ~= "table" then return nil end
    items = items or {}
    if #items > 12 then return nil end
    local qty, itemId = 0, nil
    for _, item in ipairs(items) do
        if type(item) ~= "table" then return nil end
        if not validItemId(item.itemId) then return nil end
        if not validCount(item.qty, PG_INT4_MAX) or item.qty < 1 then return nil end
        qty = qty + item.qty
    end
    -- The row has ONE item cell and a sent mail can carry twelve, so the id is the
    -- single item's when the mail carried exactly one and absent otherwise. Always
    -- absent would blank the Item column on the ordinary one-item transfer, which is
    -- most of what a warehouse lane sends.
    if #items == 1 then itemId = items[1].itemId end
    if d.codCopper ~= nil and not validCopper(d.codCopper) then return nil end
    if d.moneyCopper ~= nil and not validCopper(d.moneyCopper) then return nil end
    if #items == 0 and (d.moneyCopper or 0) == 0 and (d.codCopper or 0) == 0 then
        return nil
    end
    return {
        itemId = itemId,
        itemName = d.itemName,
        -- A money-only mail names no quantity at all; the reader spells that as an
        -- empty token, which is not the same claim as "zero items".
        qty = (#items > 0) and qty or nil,
        gross = d.codCopper or 0,
        fee = 0,
        deposit = 0,
        attached = d.moneyCopper or 0,
        flags = 0,
    }
end

local function craftCells(d)
    if not validCount(d.crafts, 1000) or d.crafts < 1 then return nil end
    if not validCount(d.outputQty, PG_INT4_MAX) then return nil end
    if d.outputItemId ~= nil and not validItemId(d.outputItemId) then return nil end
    -- ZERO IS ABSENT, not invalid. The contract reads "optional; 0 or absent means
    -- unknown", and a producer that could not resolve a recipe answers one of the
    -- two — so a zero normalises to absence here rather than costing the row it
    -- rides on, which would drop a real craft over an unread identity.
    local recipeSpellId = d.recipeSpellId
    if recipeSpellId == 0 then recipeSpellId = nil end
    if recipeSpellId ~= nil and not validItemId(recipeSpellId) then return nil end
    -- A craft moves no money of its own: what it books is a COST BASIS, assembled
    -- server-side from the reagents the plan named and the ledger rows that bought
    -- them. The row exists so a crafted lot has something to attach that basis to —
    -- which is why `outputQty` rides its own cell: the quantity cell counts CASTS,
    -- and a lot with no size is a basis with nothing to divide by.
    return {
        itemId = d.outputItemId,
        itemName = d.recipeName,
        qty = d.crafts,
        gross = 0,
        fee = 0,
        deposit = 0,
        attached = 0,
        flags = 0,
        outputQty = d.outputQty,
        -- The recipe, as the only identity a compiled task and a server-side cost
        -- basis can both address. It rides the packed string as a TRAILING OPTIONAL
        -- cell, so a row that has one is fourteen cells and every other row in this
        -- store is still the thirteen the shipped reader parses — the outer row is
        -- untouched, `ledgerSlots` does not move, and the digest pre-image is not a
        -- craft row's to change. Absent is UNKNOWN: the name alone is what the
        -- server would otherwise have had to match a recipe on, across locales.
        recipeSpellId = recipeSpellId,
    }
end

local function cellsFor(kind, details)
    if kind == "sale_invoice_observed" then return invoiceCells(details) end
    if kind == "mail_sent_observed" then return mailSentCells(details) end
    if kind == "craft_observed" then return craftCells(details) end
    if ITEM_TRADE_KINDS[kind] then return itemTradeCells(kind, details) end
    return nil
end

-- ── Packing ─────────────────────────────────────────────────────────────────

-- One cell of the packed string. An EMPTY token is ABSENT — the encoding that keeps
-- every present token a safe non-negative integer, so "the client reported no fee"
-- and "the fee was nothing" stay distinguishable without a negative sentinel, and
-- so an item id the store does not have never reads as item 0.
--
-- `%.0f`, NEVER `%d` (issue #484), for the reason Scanner.lua's packed writer gives:
-- PUC 5.1's `%d` casts through a `long`, 32 bits on Windows builds, and wraps past
-- 2^31, while `validCopper` admits copper to 2^53 — a sale invoice, a commodity
-- purchase or mailed gold of 214,748g or more would be written negative, and both
-- readers (the helper's `split_ledger_packed`, `unpackRow` below) drop that row from
-- the upload and from the ledger alike. `%.0f` spells an integral double exactly up
-- to 2^53 on every build. ZERO is spelled by hand because a -0 compares equal to 0,
-- passes every validator here, and `%.0f` writes it "-0", which neither reader
-- parses; `%d` wrote "0".
local function token(value)
    if value == nil then return "" end
    if value == 0 then return "0" end
    return ("%.0f"):format(value)
end

-- THIRTEEN CELLS, OR FOURTEEN. The fourteenth is appended only when the row has one
-- to say, which is what keeps every row this store has ever written parseable by the
-- reader that knows thirteen: an unconditional trailing token would append an empty
-- field to all eight kinds and re-shape a wire nothing asked to move. The optional
-- cell is therefore ABSENT rather than zero, and absence is the same claim the empty
-- token makes everywhere else in this string.
local function packRow(cells)
    local packed = {
        token(cells.kindCode), token(cells.basisCode), token(cells.charIdx),
        token(cells.itemId), token(cells.nameIdx), token(cells.qty),
        token(cells.gross), token(cells.fee), token(cells.deposit),
        token(cells.attached), token(cells.flags),
        token(cells.expiryEpoch), token(cells.outputQty),
    }
    if cells.recipeSpellId ~= nil then
        packed[14] = token(cells.recipeSpellId)
    end
    return table.concat(packed, ",")
end

-- Whether the helper has ACKNOWLEDGED a row: its ordinal at or below the watermark
-- AND its stamp above the capture floor. The watermark alone is not the fact. The
-- helper stamps it with the highest ordinal it SENT and never sends a row at or
-- below the floor, so once one post-grant row is acknowledged every lower-ordinal
-- pre-grant row sits under the watermark without having reached the website — and
-- read by the ordinal alone it was evicted first as "already uploaded", aged out by
-- retention, and shown as uploaded, while it was the only copy there is.
local function rowAcknowledged(store, ordinal, at, floor)
    if not validSafeInteger(ordinal) or not validSafeInteger(at) then return false end
    if ordinal > (tonumber(store.uploadedThru) or 0) then return false end
    return at > (floor or 0)
end

-- The reverse, for the store's own read side. A row this build cannot spell is
-- DROPPED rather than repaired: a row is a claim that copper changed hands, and a
-- defaulted cell is a claim nobody made. `floor` is the capture floor the row's
-- `uploaded` fact is read against.
local function unpackRow(store, row, floor)
    if type(row) ~= "table" then return nil end
    local ordinal, at, packed = row[1], row[2], row[3]
    if not validSafeInteger(ordinal) then return nil end
    if not validSafeInteger(at) then return nil end
    if type(packed) ~= "string" then return nil end
    local cells, n = {}, 0
    for raw in (packed .. ","):gmatch("([^,]*),") do
        n = n + 1
        if n > 14 then return nil end
        if raw == "" then
            cells[n] = nil
        else
            if not raw:find("^%d+$") then return nil end
            local value = tonumber(raw)
            if not validCopper(value) then return nil end
            cells[n] = value
        end
    end
    -- Thirteen cells, or fourteen where the optional recipe rides along. Anything
    -- else is a row this build cannot spell, and a defaulted cell is a claim nobody
    -- made.
    if n ~= 13 and n ~= 14 then return nil end
    local kind = cells[1] and LEDGER_KIND_BY_CODE[cells[1]]
    local basis = cells[2] and LEDGER_BASIS_BY_CODE[cells[2]]
    if not kind or not basis then return nil end
    if not LEDGER_BASIS_BY_KIND[kind][basis] then return nil end
    local character = cells[3] and store.chars[cells[3]]
    if type(character) ~= "string" then return nil end
    local itemName = nil
    if cells[5] ~= nil then
        itemName = store.names[cells[5]]
        if type(itemName) ~= "string" then return nil end
    end
    if cells[7] == nil or cells[11] == nil then return nil end
    -- Each frozen cell is present exactly on the kind that requires it, and the
    -- reader drops a row on either half of that biconditional. Refusing the same
    -- rows here keeps the in-game view and the drain reading one store.
    if (cells[12] ~= nil) ~= (LEDGER_EXPIRY_EPOCH_KINDS[kind] == true) then return nil end
    if (cells[13] ~= nil) ~= (LEDGER_OUTPUT_QTY_KINDS[kind] == true) then return nil end
    -- The optional fourteenth is a CRAFT's and nothing else's. Optional in one
    -- direction only: a craft row may be silent about its recipe (0 or absent is
    -- unknown), and a row of any other kind carrying one is a row whose identity
    -- story does not match its evidence.
    if cells[14] ~= nil and not LEDGER_RECIPE_SPELL_KINDS[kind] then return nil end
    return {
        ordinal = ordinal,
        at = at,
        kind = kind,
        basis = basis,
        character = character,
        itemId = cells[4],
        itemName = itemName,
        qty = cells[6],
        grossCopper = cells[7],
        feeCopper = cells[8],
        depositCopper = cells[9],
        attachedCopper = cells[10],
        flags = cells[11],
        expiryEpoch = cells[12],
        outputQty = cells[13],
        recipeSpellId = cells[14],
        -- A COPY, like every other field of this record: the live table is the
        -- store's, and a view that held it could rewrite the market every row
        -- composes its wire event with.
        market = copyMarket(store.market),
        preImage = store.keys[ordinal],
        uploaded = rowAcknowledged(store, ordinal, at, floor),
    }
end

-- ── Reclaiming the names no row uses ────────────────────────────────────────
--
-- `names` only ever grew: overflow and retention drop ROWS and never the names those
-- rows referenced, so after MAX_LEDGER_ITEM_NAMES distinct names in one generation
-- every new name was dropped for good. On an invoice row the name is the whole item
-- identity (the sweep reads no item id), so a new item's sale reached the website
-- with nothing the server could attribute it to.
--
-- So a FULL table is compacted before a name is given up on: rebuilt from the names
-- the surviving rows still reference, in their original order, with each row's
-- cell 5 rewritten to the new index. The index is not part of the digest pre-image
-- and the name it resolves to does not change, so nothing the helper hashes or
-- sends moves; the reader sees the same name under a smaller number.

-- A row's name index (packed cell 5), read without unpacking the whole row. The
-- second answer is false for a row this build cannot read, which the compactor
-- takes as "do not rewrite this store".
local function nameIndexOf(row)
    if type(row) ~= "table" or type(row[3]) ~= "string" then return nil, false end
    local raw = row[3]:match("^[^,]*,[^,]*,[^,]*,[^,]*,([^,]*)")
    if raw == nil then return nil, false end
    if raw == "" then return nil, true end
    if not raw:find("^%d+$") then return nil, false end
    return tonumber(raw), true
end

local function withNameIndex(packed, index)
    local head, tail = packed:match("^([^,]*,[^,]*,[^,]*,[^,]*,)[^,]*(.*)$")
    return head .. token(index) .. tail
end

-- The row lists whose name indexes resolve through `store.names`: this era's rows,
-- and the previous era's, which share the table.
local function nameReferencingLists(store)
    return { store.rows, priorList(store) or {} }
end

-- The session's last compaction that freed nothing: the table it read and how many
-- rows had left the store by then. Until another row leaves, a second scan of the
-- same table would free nothing either, and it is a walk of every row.
local fruitless = { names = nil, removed = -1 }

-- Answers whether any entry was freed.
local function compactNames(store)
    local names = store.names
    if fruitless.names == names and fruitless.removed == rowsRemoved then return false end
    local lists = nameReferencingLists(store)
    local used = {}
    for _, list in ipairs(lists) do
        for i = 1, #list do
            local index, readable = nameIndexOf(list[i])
            -- A row this build cannot read, or one naming an index the table does
            -- not hold, is a store to leave exactly as it is: rewriting around it
            -- could turn a broken reference into a wrong name.
            if not readable then return false end
            if index ~= nil then
                if index < 1 or index > #names then return false end
                used[index] = true
            end
        end
    end
    local kept, remap = {}, {}
    local held = #names
    for i = 1, held do
        if used[i] then
            kept[#kept + 1] = names[i]
            remap[i] = #kept
        end
    end
    if #kept == held then
        fruitless.names, fruitless.removed = names, rowsRemoved
        return false
    end
    for _, list in ipairs(lists) do
        for i = 1, #list do
            local row = list[i]
            local index = nameIndexOf(row)
            if index ~= nil and remap[index] ~= index then
                row[3] = withNameIndex(row[3], remap[index])
            end
        end
    end
    for i = 1, #kept do names[i] = kept[i] end
    for i = held, #kept + 1, -1 do names[i] = nil end
    return true
end

-- ── The seen-set ────────────────────────────────────────────────────────────
--
-- ONE FAMILY LEAVES TOGETHER. Identical sales in one expiry bucket share every
-- pre-image component but the trailing occurrence ordinal, and `Mail.lua`'s
-- `resolveInvoiceIdentities` finds which of them a mail holds by walking that ordinal
-- up from 1 and stopping at the first one nothing has used: identities are minted in
-- ascending order, so a gap is where the family ends. A seen-set that forgot a LOWER
-- member while a higher one stayed broke that walk — both mails stopped at the gap,
-- one re-minted the forgotten identity and the other minted a THIRD, so one sale was
-- booked twice, in game and on the website. So whatever leaves the seen-set takes its
-- whole family with it, and the next sweep re-observes the family from its first
-- ordinal: the store retires each old copy (`retireDuplicates`) and the server's
-- UNIQUE (user_id, observation_key) absorbs a re-sent one.

local function seenCap()
    local cap = BBB.StoredBound(BBB.LEDGER_SEEN_OBSERVATIONS_MAX, 600)
    if cap > MAX_LEDGER_SEEN_OBSERVATIONS then cap = MAX_LEDGER_SEEN_OBSERVATIONS end
    if cap < 1 then cap = 1 end
    return cap
end

-- A pre-image's family: every component but the trailing occurrence ordinal, with
-- the separator before it. Matched from the END, because an item name inside the
-- subject may itself carry the separator. Nil for a string that ends in no ordinal,
-- which then leaves on its own.
local function observationFamily(preImage)
    if type(preImage) ~= "string" then return nil end
    return preImage:match("^(.*\030)%d+$")
end

-- Drop one pre-image from the seen map, and its retirement with it. A retirement is
-- bookkeeping over a seen entry (see "Retired observations" below), so every site that
-- forgets a seen entry goes through here: one left behind came back to life when the same
-- identity was minted again, and the mail that minted it could not hold it on its next
-- sweep and was booked a second time.
local function forgetSeen(store, preImage)
    store.seen[preImage] = nil
    if type(store.retired) == "table" then store.retired[preImage] = nil end
end

-- Drop every member of `family` from the seen-set, and answer whether any was held.
-- Probed by ordinal rather than by walking `seenOrder`, because the ordinals are
-- bounded and the walk is not; `seenOrder` is rebuilt only when a member was found.
local function forgetFamily(store, family)
    local gone = nil
    for occurrence = 1, MAX_INVOICE_OCCURRENCE do
        local member = family .. occurrence
        if store.seen[member] ~= nil then
            forgetSeen(store, member)
            gone = gone or {}
            gone[member] = true
        end
    end
    if gone == nil then return false end
    local kept = {}
    for i = 1, #store.seenOrder do
        local preImage = store.seenOrder[i]
        if not gone[preImage] then kept[#kept + 1] = preImage end
    end
    store.seenOrder = kept
    return true
end

local function rememberObservation(store, preImage, at)
    if store.seen[preImage] ~= nil then
        store.seen[preImage] = at
        return
    end
    local cap = seenCap()
    local incoming = observationFamily(preImage)
    local splitIncoming = false
    while #store.seenOrder >= cap do
        local evicted = table.remove(store.seenOrder, 1)
        if evicted == nil then break end
        forgetSeen(store, evicted)
        local family = observationFamily(evicted)
        if family then
            forgetFamily(store, family)
            if family == incoming then splitIncoming = true end
        end
    end
    -- The newcomer's own family just left: remembering the newcomer alone would be
    -- exactly the split above, so it stays unremembered with the rest of it.
    if splitIncoming then return end
    store.seenOrder[#store.seenOrder + 1] = preImage
    store.seen[preImage] = at
    -- A newly remembered identity is one a mail holds now, never a retired one.
    if type(store.retired) == "table" then store.retired[preImage] = nil end
end

-- ── Refused invoices (standalone mode's local store only) ───────────────────
--
-- `store.refusedInvoices` names the mail sales a FULL local store refused, each
-- against the server-clock second a sweep last offered it. Kept OUT of the seen-set on
-- purpose: Mail.lua's `resolveInvoiceIdentities` reads every seen pre-image as booked
-- and never queues it again, so remembering a refused sale there (what this store
-- first did) left it unrecorded for good once retention or the player's clear made
-- room. Here `BBB:LedgerObservationSeen` answers false for it, the next sweep re-mints
-- the same pre-image (the lowest unused ordinal of its tuple and bucket) and offers it
-- again, and a repeat refusal re-stamps the one entry, so the refusal counts once
-- however many sweeps see it. The count the footer and the Dashboard read is this
-- set's size plus `refused`, the rows lost for good (`refusedRowCount`). The one way
-- a sale counts twice: a mail whose coarse `daysLeft` reads a bucket off on a later
-- sweep re-mints a different pre-image (the drift adoption covers seen ones only), and
-- holds two entries until the older one leaves.
--
-- An entry leaves three ways: the sale is recorded (`forgetRefusal` at the admission,
-- or `retireLocalCopies` when a desktop app's store books it); its mail leaves the
-- inbox unrecorded (`BBB:RetireLedgerObservation`, which turns it into a lost row);
-- or retention (`maintainLocal`), which drops an entry no sweep has offered for the
-- window, whose mail is long gone. Bounded by MAX_LEDGER_LOCAL_REFUSED; past it the
-- entry offered longest ago becomes a lost row. Created on the first refusal and
-- dropped when it empties, so a store that never filled carries no table for it.

-- Drop `preImage` from the refused set, and answer whether it was there.
local function forgetRefusal(store, preImage)
    local held = store.refusedInvoices
    if type(held) ~= "table" or held[preImage] == nil then return false end
    held[preImage] = nil
    if next(held) == nil then store.refusedInvoices = nil end
    return true
end

-- How many refused sales are still waiting: the entries a reader can trust, a string
-- pre-image against a readable stamp.
local function refusedInvoiceCount(store)
    local held = store.refusedInvoices
    if type(held) ~= "table" then return 0 end
    local count = 0
    for preImage, at in pairs(held) do
        if type(preImage) == "string" and validSafeInteger(at) then count = count + 1 end
    end
    return count
end

-- Every row the local store could not keep: the sales still waiting to be offered
-- again, and the rows lost for good.
local function refusedRowCount(store)
    local lost = tonumber(store.refused)
    if not validSafeInteger(lost) then lost = 0 end
    return lost + refusedInvoiceCount(store)
end

-- Remember that the full store refused the sale `preImage` at `at`. Past the bound the
-- entry offered longest ago gives way and counts as a row lost for good, so the count
-- never shrinks for want of room; an entry no reader could trust gives way first, and
-- uncounted, since it was never counted.
local function noteRefusedInvoice(store, preImage, at)
    local held = store.refusedInvoices
    if type(held) ~= "table" then
        held = {}
        store.refusedInvoices = held
    end
    if held[preImage] ~= nil then
        held[preImage] = at
        return
    end
    local count, oldest, oldestAt = 0, nil, nil
    for key, stamp in pairs(held) do
        if type(key) ~= "string" or not validSafeInteger(stamp) then
            held[key] = nil
        else
            count = count + 1
            -- Ties broken by the pre-image, so which entry gives way never depends on
            -- the table's iteration order.
            if oldestAt == nil or stamp < oldestAt or (stamp == oldestAt and key < oldest) then
                oldest, oldestAt = key, stamp
            end
        end
    end
    if count >= MAX_LEDGER_LOCAL_REFUSED and oldest ~= nil then
        held[oldest] = nil
        bumpCounter(store, "refused")
    end
    held[preImage] = at
end

-- ── Retired observations ────────────────────────────────────────────────────
--
-- `store.retired` names the seen pre-images whose MAIL HAS LEFT the inbox: Mail.lua's
-- `retireInvoice`, on evidence a sweep can vouch for. A retired identity is never held
-- again, so a later sale identical to one already collected is its own row rather than
-- the old one re-read. Mail.lua keeps the same set in RAM for its session; this copy is
-- what a /reload or a logout used to forget, after which an identical sale arriving in
-- the same or the next 300 s bucket took the collected one's identity and was booked
-- nowhere (LEDG-01).
--
-- A set over strings the seen-set already holds (`true` against each), so it costs the
-- constant table two literals however full it is, and an entry lives only as long as
-- its seen entry: whatever leaves the seen-set (its FIFO, a family, the capture floor,
-- all three through `forgetSeen`; a heal; a rotation) takes the retirement with it, and
-- an identity remembered afresh starts unretired. Bounded besides, because only the newest
-- retirements can matter — an identical sale collides with a retired one only inside a
-- bucket or two of it — so past the bound the oldest by the seen-set's own order goes.
local MAX_LEDGER_RETIRED = 128

-- Drop every entry that is not a `true` against a pre-image the seen-set still holds,
-- and answer how many remain. Walks a table this function keeps inside its bound.
local function pruneRetired(store)
    local retired = store.retired
    local count = 0
    for preImage, value in pairs(retired) do
        if value ~= true or store.seen[preImage] == nil then
            retired[preImage] = nil
        else
            count = count + 1
        end
    end
    return count
end

-- Record that `preImage`'s mail has left the inbox. Answers whether it is now held on
-- disk; false leaves the session's RAM copy as the only one, which is what every build
-- before this one had.
function BBB:RetireLedgerObservation(preImage)
    if type(preImage) ~= "string" then return false end
    local store = peekStore(self)
    if not store then return false end
    if store.seen[preImage] == nil then
        -- A sale the full local store refused, whose mail has now left the inbox
        -- unrecorded: it can never be offered again, so it stops waiting and counts as a
        -- row lost for good, which the store's own room-making spends.
        if forgetRefusal(store, preImage) then bumpCounter(store, "refused") end
        return false
    end
    if type(store.retired) ~= "table" then store.retired = {} end
    local count = pruneRetired(store)
    if store.retired[preImage] then return true end
    local order = store.seenOrder
    local index = 1
    while count >= MAX_LEDGER_RETIRED and index <= #order do
        local oldest = order[index]
        if store.retired[oldest] then
            store.retired[oldest] = nil
            count = count - 1
        end
        index = index + 1
    end
    if count >= MAX_LEDGER_RETIRED then return false end
    store.retired[preImage] = true
    return true
end

-- Has `preImage`'s mail been recorded as gone? Read-only, like LedgerObservationSeen,
-- and false for an entry whose seen entry has since left.
function BBB:LedgerObservationRetired(preImage)
    if type(preImage) ~= "string" then return false end
    local store = peekStore(self)
    if not store or type(store.retired) ~= "table" then return false end
    return store.retired[preImage] == true and store.seen[preImage] ~= nil
end

-- ── Maintenance: reclamation, the capture floor, retention ──────────────────
--
-- All three are SESSION-scoped bookkeeping rather than stored state, which is what
-- lets them cost nothing on disk. A /reload replays each of them exactly once, and
-- each is idempotent, so replaying is free.
local appliedFloor = nil
local retentionAt = nil

-- The `ledger` lane's own grant, from the APP_INFO policy Bridge validates. The
-- accessor is a later story's; until it ships, an absent one is a lane nobody
-- granted, which is the fail-closed reading and the only safe one.
local function syncAllowed(self)
    if type(self.LedgerSyncAllowed) ~= "function" then return false end
    local ok, allowed = pcall(self.LedgerSyncAllowed, self)
    return ok and allowed == true
end

-- The highest evidence stamp already on disk when the lane was last GRANTED. Rows
-- at or below it belong to a policy interval nobody authorised and never drain.
local function captureFloor(self)
    if type(self.LedgerCaptureFloor) ~= "function" then return 0 end
    local ok, floor = pcall(self.LedgerCaptureFloor, self)
    if not ok or type(floor) ~= "number" or floor < 0 or floor ~= math.floor(floor) then
        return 0
    end
    return floor
end

-- The capture floor, applied to the seen-set once per floor advance, answering the
-- floor. Left alone, the seen-set would still hold the pre-images of invoices the
-- floor makes undrainable, the next mailbox visit would recognise them and mint
-- nothing, and those sales would be permanently absent from the ledger with no
-- marker. Clearing the entries that predate the floor lets the next visit
-- re-observe them exactly once, above it, with the server's
-- UNIQUE (user_id, observation_key) absorbing any double.
--
-- WHOLE FAMILIES, and BEFORE the sweep matches identities. An entry at or below the
-- floor takes every member of its family with it, including members observed above
-- it (see the seen-set's header): a pre-grant sale and an identical post-grant one
-- in the same bucket otherwise left a gap under the second, and the next sweep
-- booked it twice. And `BBB:LedgerObservationSeen` runs this before it answers, so
-- the first sweep after a grant matches against the reconciled set: reconciling at
-- that sweep's first WRITE instead cleared the lower member in the middle of the
-- sweep, after its identities were settled, and split the family the same way.
--
-- The ROWS are not pruned by the floor. Spec 02 prunes them because a receipt queue's
-- protected rows would otherwise sit undroppable forever; this store drops its oldest
-- row unconditionally, so nothing here is undroppable — and deleting the player's own
-- pre-grant history is the one cost that buys nothing. A pre-grant row leaves only
-- when its own sale is observed again above the floor, and then the newer copy
-- replaces it (see `retireDuplicates`).
local function reconcileCaptureFloor(self, store)
    local floor = captureFloor(self)
    if floor <= 0 or appliedFloor == floor then return floor end
    appliedFloor = floor
    local families, lone = {}, {}
    for i = 1, #store.seenOrder do
        local preImage = store.seenOrder[i]
        local at = tonumber(store.seen[preImage])
        if not at or at <= floor then
            local family = observationFamily(preImage)
            if family then families[family] = true else lone[preImage] = true end
        end
    end
    local kept = {}
    for i = 1, #store.seenOrder do
        local preImage = store.seenOrder[i]
        local family = observationFamily(preImage)
        if lone[preImage] or (family and families[family]) then
            forgetSeen(store, preImage)
        else
            kept[#kept + 1] = preImage
        end
    end
    store.seenOrder = kept
    return floor
end

-- Apply the helper's acknowledgement. The stamp is EVIDENCE, never authorization:
-- nothing here opens a lane, and a device that has never been granted the ledger can
-- still be told what it once sent.
--
-- ADVANCING THE WATERMARK IS THE WHOLE OF THE PRUNE, and the rows stay. An
-- acknowledged row is *reclaimable* — it is the one overflow prefers to evict and
-- the only one retention may age out — but deleting it the moment the helper
-- uploads would empty the in-game Ledger of everything that had reached the
-- website, which is precisely the history the player opened it to read.
--
-- THIS STORE'S OWN, and only its own: the helper keys each acknowledgement by the
-- store's `storeRef` (see "The store's own identity"), because an ordinal is
-- meaningful only inside the store that counted it. The device-wide
-- `ledgerUploadedThrough` an older helper renders is never read here: it is the
-- highest ordinal of whichever store that helper drained last, and applied to any
-- other store it acknowledged rows nobody had sent.
--
-- NEVER AT OR PAST THE STORE'S OWN NEXT ORDINAL. A store cannot hold a row there, so a
-- stamp that reaches it says the store is BEHIND what the helper already took from it
-- under this identity — a per-character file restored from a backup, which re-spends
-- ordinals the helper has marked as sent. Applying it would acknowledge those rows, and
-- the helper would skip them as sent; so the store takes a new identity instead, which
-- the helper starts from nothing, and its rows go again (the server settles a row it
-- already holds as a duplicate). What the old name had acknowledged stays for overflow
-- alone, as it does for every new name (`reidentify`).
--
-- MONOTONIC: a stamp that does not ADVANCE the watermark changes nothing, so a stale
-- `AppData.lua` can never lower it and a lower one can never raise a row's claim.
--
-- The first stamp that applies retires the old name's watermark: from then on the
-- store answers to its own acknowledgement alone, and a row it has not acknowledged is
-- one overflow books as a loss.
local function applyStamp(self, store, stamp)
    if type(stamp) ~= "table" then return false, "malformed" end
    if not validSafeInteger(stamp.captureOrdinal) then return false, "malformed" end
    if not validSafeInteger(stamp.generation) then return false, "malformed" end
    if stamp.generation ~= store.generation then return false, "generation" end
    if not validSafeInteger(store.nextOrdinal) then return false, "store" end
    if stamp.captureOrdinal >= store.nextOrdinal then
        reidentify(self, store, store.owner)
        return false, "behind"
    end
    local held = tonumber(store.uploadedThru) or 0
    if stamp.captureOrdinal <= held then return false, "stale" end
    store.uploadedThru = stamp.captureOrdinal
    store.legacyUploadedThru = nil
    return true
end

-- The helper's acknowledgement for this store, through Bridge's validated read of
-- `ledgerStoresUploadedThrough`, or nil. Feature-detected and pcall'd like every
-- accessor this file reads.
local function storeStamp(self, store)
    local read = self.LedgerStoreUploadedThrough
    if type(read) ~= "function" then return nil end
    local ok, stamp = pcall(read, self, store.storeRef)
    if not ok or type(stamp) ~= "table" then return nil end
    return stamp
end

local function maintain(self, store)
    -- The store's identity before anything reads it: an acknowledgement is looked up
    -- by it, and a store written before it existed restarts its watermark here.
    ensureStoreIdentity(self, store)

    -- Reclamation first, and on every touch: it is O(1) and it is what keeps
    -- `overflowLost` at zero in the ordinary consented case.
    local stamp = storeStamp(self, store)
    if stamp then applyStamp(self, store, stamp) end

    local floor = reconcileCaptureFloor(self, store)

    -- Retention, which is the only age-based removal there is: a row older than the
    -- window AND acknowledged (`rowAcknowledged`, so a pre-grant row under the
    -- watermark is not). A row nobody acknowledged is never pruned by age, because
    -- it is the only copy of that sale in existence.
    local now = addonClock(self)
    if not now then return end
    if retentionAt and now - retentionAt < LEDGER_RETENTION_INTERVAL then return end
    retentionAt = now
    local retain = BBB.StoredBound(BBB.LEDGER_RETAIN_DAYS, 90)
    if retain < 1 then retain = 1 end
    local cutoff = now - retain * DAY_SECONDS
    local kept = {}
    for i = 1, #store.rows do
        local row = store.rows[i]
        local ordinal = type(row) == "table" and row[1] or nil
        local at = type(row) == "table" and row[2] or nil
        local expired = validSafeInteger(at) and at < cutoff
            and rowAcknowledged(store, ordinal, at, floor)
        if expired then
            store.keys[ordinal] = nil
            rowsRemoved = rowsRemoved + 1
        else
            kept[#kept + 1] = row
        end
    end
    store.rows = kept
end

-- ── Overflow ────────────────────────────────────────────────────────────────

local function queueCap()
    local cap = BBB.StoredBound(BBB.LEDGER_QUEUE_MAX, 500)
    if cap > MAX_LEDGER_ROWS then cap = MAX_LEDGER_ROWS end
    if cap < 1 then cap = 1 end
    return cap
end

local function keyedRowCount(store)
    local n = 0
    for _ in pairs(store.keys) do n = n + 1 end
    return n
end

-- Evict one row, preferring the oldest ALREADY-ACKNOWLEDGED one and falling back to
-- the oldest unacknowledged.
--
-- Drop OLDEST, unconditionally, and say which end went. Mirroring the receipt
-- queue's protected-newcomer policy inverts here: with the lane's consent off
-- NOTHING is ever acknowledged, so every row would be protected, the store would
-- fill to its ceiling, and it would then discard each new sale on arrival while the
-- footer claimed older entries had gone.
--
-- "Acknowledged" is `rowAcknowledged`'s reading, capture floor included: a
-- pre-grant row under the watermark never reached the website, so it is not the
-- row overflow may drop as "already uploaded". A row an earlier name of this store
-- acknowledged counts too (`legacyWatermark`), on the same capture-floor terms: it
-- reached the website under that name, and the new one cannot say so until the helper
-- has sent it again.
local function uploadedForOverflow(store, ordinal, at, floor)
    if rowAcknowledged(store, ordinal, at, floor) then return true end
    if not validSafeInteger(ordinal) or not validSafeInteger(at) then return false end
    return ordinal <= legacyWatermark(store) and at > (floor or 0)
end

local function evictOldest(store, keyedOnly, floor)
    local fallback = nil
    for i = 1, #store.rows do
        local row = store.rows[i]
        local ordinal = type(row) == "table" and row[1] or nil
        local eligible = true
        if keyedOnly then eligible = ordinal ~= nil and store.keys[ordinal] ~= nil end
        if eligible then
            if uploadedForOverflow(store, ordinal, row[2], floor) then
                table.remove(store.rows, i)
                store.keys[ordinal] = nil
                rowsRemoved = rowsRemoved + 1
                bumpCounter(store, "overflowSent")
                return true
            end
            fallback = fallback or i
        end
    end
    if not fallback then return false end
    local row = table.remove(store.rows, fallback)
    local ordinal = type(row) == "table" and row[1] or nil
    if ordinal ~= nil then store.keys[ordinal] = nil end
    rowsRemoved = rowsRemoved + 1
    bumpCounter(store, "overflowLost")
    return true
end

-- Retire every OTHER row filed under `preImage`: a re-observation of a sale the
-- store already holds. Two doors reach one: the capture floor clears the seen entry
-- of an invoice below it so the sale can be observed again above it, and the
-- bounded seen-set can evict an entry whose row and unread mail both outlive it.
-- Either way the new row is the same sale, and summing both doubled it on the
-- in-game Ledger and Dashboard. The NEWER copy is the one kept — it is the one above
-- the floor, and the drain may send it — and the server's UNIQUE (user_id,
-- observation_key) absorbs it if the older copy had already been uploaded.
--
-- The previous era's rows are searched too, through the pre-image each carries: a
-- rotation resets the seen-set, so the new era re-observes every invoice still
-- unread in the mailbox — rightly, the server dedupes per account — and the
-- history copy of the same sale is what it replaces.
local function retireDuplicates(store, preImage)
    local stale = nil
    for ordinal, key in pairs(store.keys) do
        if key == preImage then
            stale = stale or {}
            stale[ordinal] = true
        end
    end
    if stale ~= nil then
        for i = #store.rows, 1, -1 do
            local row = store.rows[i]
            local ordinal = type(row) == "table" and row[1] or nil
            if ordinal ~= nil and stale[ordinal] then
                table.remove(store.rows, i)
                rowsRemoved = rowsRemoved + 1
            end
        end
        for ordinal in pairs(stale) do store.keys[ordinal] = nil end
    end
    local prior = priorList(store)
    if prior == nil then return end
    for i = #prior, 1, -1 do
        local row = prior[i]
        if type(row) == "table" and row[4] == preImage then
            table.remove(prior, i)
            rowsRemoved = rowsRemoved + 1
        end
    end
    if #prior == 0 then store.prior = nil end
end

-- Admit one row against both ceilings. Returns whether it was appended; a refusal
-- bumps the loss counter, so a row this store could not fit is COUNTED rather than
-- silently absent.
-- The rows this file holds against the cap: this era's and the previous era's.
-- ONE ceiling for both, so the budget the constant-table model bills for the row
-- term still bounds everything a rotation leaves behind.
local function heldRows(store)
    local prior = priorList(store)
    return #store.rows + (prior and #prior or 0)
end

-- Give up the previous era's OLDEST row. Those rows are the first to go under
-- capacity pressure, because they can never drain again, and they are counted in
-- neither overflow counter: both describe this era's uploads, and a footer that
-- said "never sent" about another era's row would be a claim about the wrong queue.
local function evictPrior(store)
    local prior = priorList(store)
    if prior == nil or #prior == 0 then return false end
    table.remove(prior, 1)
    rowsRemoved = rowsRemoved + 1
    if #prior == 0 then store.prior = nil end
    return true
end

local function admitRow(store, row, keyed, floor)
    local cap = queueCap()
    local budget = MAX_LEDGER_EVICTIONS_PER_ADMISSION
    while heldRows(store) >= cap and budget > 0 do
        if not (evictPrior(store) or evictOldest(store, false, floor)) then break end
        budget = budget - 1
    end
    if keyed then
        while keyedRowCount(store) >= MAX_LEDGER_KEYED_ROWS and budget > 0 do
            if not evictOldest(store, true, floor) then break end
            budget = budget - 1
        end
    end
    if heldRows(store) >= cap
        or (keyed and keyedRowCount(store) >= MAX_LEDGER_KEYED_ROWS) then
        bumpCounter(store, "overflowLost")
        return false
    end
    store.rows[#store.rows + 1] = row
    return true
end

-- ── Standalone mode's writes ────────────────────────────────────────────────

local function localCap()
    local cap = BBB.StoredBound(BBB.LEDGER_LOCAL_MAX, 1000)
    if cap > MAX_LEDGER_LOCAL_ROWS then cap = MAX_LEDGER_LOCAL_ROWS end
    if cap < 1 then cap = 1 end
    return cap
end

-- The writable local store, created on its first row. The two corruption postures
-- are `ledgerStore`'s, for its reasons: the ordinal, the rows and the keys are the
-- evidence and fail CLOSED; the interning tables, the seen-set, the refused set and
-- the refusal count heal at use. A store a newer build wrote is refused rather than
-- written over.
local function localStore()
    local db = characterDb()
    local store = db[LOCAL_LEDGER_KEY]
    if store == nil then
        store = {
            v = LOCAL_LEDGER_SHAPE, nextOrdinal = 1, refused = 0,
            rows = {}, keys = {}, chars = {}, names = {}, seen = {}, seenOrder = {},
        }
        db[LOCAL_LEDGER_KEY] = store
        return store
    end
    if type(store) ~= "table" or store.v ~= LOCAL_LEDGER_SHAPE then return nil end
    if not validSafeInteger(store.nextOrdinal) then return nil end
    if type(store.rows) ~= "table" or type(store.keys) ~= "table" then return nil end
    if type(store.chars) ~= "table" then store.chars = {} end
    if type(store.names) ~= "table" then store.names = {} end
    if type(store.seen) ~= "table" then
        store.seen = {}
        store.retired = nil
    end
    if type(store.seenOrder) ~= "table" then store.seenOrder = {} end
    if store.refusedInvoices ~= nil and type(store.refusedInvoices) ~= "table" then
        store.refusedInvoices = nil
    end
    healCounter(store, "refused")
    return store
end

-- The local store's retention: every row older than BBB.LEDGER_RETAIN_DAYS leaves, the
-- window the generation store's `maintain` applies to an acknowledged row. Nothing here
-- is ever acknowledged — no helper reads this store — so the age alone decides, and it
-- is the one way a row leaves this store without the player's own press. A row whose
-- stamp this build cannot read has no age and stays. Rate-limited like `maintain`'s
-- walk, on its own session clock, because it walks every row. It runs before each
-- admission and before every view read of this store (`readLocal`), so the order in
-- which a surface reads never decides what it shows.
--
-- A pass that frees room SPENDS the count of rows lost for good, the rule
-- VendorHistory.lua's clear states for its own full history: the store records again,
-- so "N more rows could not be recorded because the ledger is full" would no longer be
-- true of them. The refused sales still waiting in the mailbox stay counted, because
-- they are still unrecorded until the next sweep offers them again (see "Refused
-- invoices"); the same window drops an entry no sweep has offered for that long.
local localRetentionAt = nil

-- Drop the refused-set entries offered before `cutoff`, and any a reader cannot trust.
local function pruneRefusedInvoices(store, cutoff)
    local held = store.refusedInvoices
    if type(held) ~= "table" then return end
    for preImage, at in pairs(held) do
        if type(preImage) ~= "string" or not validSafeInteger(at) or at < cutoff then
            held[preImage] = nil
        end
    end
    if next(held) == nil then store.refusedInvoices = nil end
end

local function maintainLocal(self, store)
    local now = addonClock(self)
    if not now then return end
    if localRetentionAt and now - localRetentionAt < LEDGER_RETENTION_INTERVAL then return end
    localRetentionAt = now
    local retain = BBB.StoredBound(BBB.LEDGER_RETAIN_DAYS, 90)
    if retain < 1 then retain = 1 end
    local cutoff = now - retain * DAY_SECONDS
    pruneRefusedInvoices(store, cutoff)
    local kept, removed = {}, 0
    for i = 1, #store.rows do
        local row = store.rows[i]
        local ordinal = type(row) == "table" and row[1] or nil
        local at = type(row) == "table" and row[2] or nil
        if validSafeInteger(at) and at < cutoff then
            if validSafeInteger(ordinal) then store.keys[ordinal] = nil end
            removed = removed + 1
        else
            kept[#kept + 1] = row
        end
    end
    if removed == 0 then return end
    rowsRemoved = rowsRemoved + removed
    store.rows = kept
    store.refused = 0
end

-- The local store for a READ, its age window applied first; nil where there is none,
-- and never created. Every view read of this store runs the window before it reads
-- (here, or `BBB:LedgerRows` after `peekStore`): when only the state read ran it, the
-- Dashboard's ledger block summed the store BEFORE its state read pruned it, painted a
-- profit from rows that no longer existed, and nothing asked for a repaint. The pass
-- is rate-limited, so a paint that reads twice walks the rows once. `bookkeeping` is
-- `peekLocal`'s.
local function readLocal(self, bookkeeping)
    local held = peekLocal(bookkeeping)
    if held then maintainLocal(self, held) end
    return held
end

-- Admit one row to the local store, or refuse it. NEVER an eviction: these rows are
-- the only copy there is, so a full store refuses the newcomer and counts it, and the
-- Ledger section's footer says how many it could not keep (and offers the player's
-- own clear). A cap lowered under the rows already held refuses too, rather than
-- trimming them. A refused mail sale (`preImage`, stamped `at`) waits in the refused
-- set to be offered again; any other row happened once and is lost for good.
local function admitLocalRow(store, row, preImage, at)
    if #store.rows >= localCap() then
        if preImage ~= nil then
            noteRefusedInvoice(store, preImage, at)
        else
            bumpCounter(store, "refused")
        end
        return false
    end
    store.rows[#store.rows + 1] = row
    return true
end

-- A sale the local store booked while the install ran standalone, observed AGAIN under
-- a generation once a desktop app connected: its mail was still unread, and the new
-- store's empty seen-set books it afresh — rightly, since that copy is the one that may
-- drain. Summing both would count one sale twice on the in-game Ledger and Dashboard,
-- so the local copy leaves, exactly as a rotation's history copy does
-- (`retireDuplicates`). Nothing crosses between the stores: the generation's copy was
-- observed on its own. A sale the full local store refused and the new store has now
-- booked is recorded, so it stops waiting there too.
local function retireLocalCopies(preImage)
    local held = peekLocal(false)
    if held == nil then return end
    retireDuplicates(held, preImage)
    forgetRefusal(held, preImage)
end

-- ── The one admission chokepoint ────────────────────────────────────────────
--
-- Every ledger row enters SavedVariables through here and nowhere else. The
-- producers are TRIGGERS that decide WHEN to write; this is the gate that decides
-- WHETHER a write is admissible at all, and it refuses in one order on every
-- install: the closed kind set FIRST (a wire-contract fact, not a consent outcome),
-- then the basis that kind may carry, then the per-kind shape, then a usable clock,
-- then a readable store (the generation-scoped one, or standalone mode's local one),
-- then the caps.
--
-- Public in the StoreOwnedAuctions naming tradition: the store is SavedVariables,
-- readable by anything on the machine already, so a method hides nothing an upvalue
-- would. Returns true, or false plus a word from the closed refusal vocabulary —
-- `unsupported_kind`, `invalid_basis`, `invalid_details`, `no_server_clock`,
-- `store_unreadable`, `overflow` — for the caller and for the suite.
function BBB:RecordLedgerObservation(kind, details)
    local kindCode = LEDGER_KIND_CODES[kind]
    if not kindCode then return false, "unsupported_kind" end
    if type(details) ~= "table" then return false, "invalid_details" end

    local basis = details.basis or LEDGER_DEFAULT_BASIS[kind]
    if not LEDGER_BASIS_CODES[basis] or not LEDGER_BASIS_BY_KIND[kind][basis] then
        return false, "invalid_basis"
    end

    local cells = cellsFor(kind, details)
    if not cells then return false, "invalid_details" end
    -- A name the wire cannot carry costs the NAME and never the row. Every producer
    -- but the invoice sweep hands the client's own localized name through unbounded
    -- and discards this function's refusal, so refusing here made a money row vanish
    -- with no trace at all — not even an overflow count. The item id (or the
    -- recipe) still identifies the row, and an absent name is the smaller loss:
    -- Mail.lua's invoice reader already makes the same trade for the same reason.
    if cells.itemName ~= nil and not wireText(cells.itemName, MAX_LEDGER_ITEM_NAME_UNITS) then
        cells.itemName = nil
    end

    -- The pre-image, for the one re-readable kind. It is the helper's hash input and
    -- this store's own dedupe key, and it is stored VERBATIM: a re-joined
    -- reconstruction would be a different digest and a duplicated sale.
    local keyed = LEDGER_OBSERVATION_KEY_KINDS[kind] and true or false
    local preImage = details.preImage
    if keyed then
        if not wireText(preImage, MAX_LEDGER_PRE_IMAGE_UNITS) then
            return false, "invalid_details"
        end
    elseif preImage ~= nil then
        -- A key filed against a kind that cannot be re-observed is a row whose
        -- identity story does not match its evidence; the reader drops it, so it is
        -- refused here instead.
        return false, "invalid_details"
    end

    -- The clock. For an observation-derived kind the SERVER clock itself must have
    -- answered (the expiry bucket in the pre-image is derived from it); for a
    -- confirm-time kind the click happened once and the ordinal carries uniqueness,
    -- so the addon's own clock accessor is enough — but a client with no clock at
    -- all still mints nothing, because the stamp is a frozen key component.
    local now
    if keyed then
        now = serverClock()
        if not now then
            self.ledgerUnkeyableObservations = (tonumber(self.ledgerUnkeyableObservations) or 0) + 1
            return false, "no_server_clock"
        end
    else
        now = addonClock(self)
        if not now then return false, "no_server_clock" end
        now = math.floor(now)
    end

    -- The store the row lands in: the generation's, which the helper drains; in
    -- standalone mode the local one, which nothing reads but the views (see
    -- "Standalone mode"); and otherwise none at all.
    local store, isLocal = nil, false
    if self:CollectionGeneration() then
        store = ledgerStore(self)
    elseif laneEnabled() and standalone(self) then
        store, isLocal = localStore(), true
    end
    if not store then return false, "store_unreadable" end
    local character = playerName()
    if not character then return false, "store_unreadable" end
    -- The maintenance pass is the upload's bookkeeping — an acknowledgement, a
    -- capture floor, an acknowledged row's retention — and the local store has none of
    -- it but the age window, which runs before the admission so a row that aged out
    -- makes room for this one.
    if isLocal then maintainLocal(self, store) else maintain(self, store) end

    local charIdx = intern(store.chars, character, MAX_LEDGER_CHARACTERS)
    if not charIdx then return false, "store_unreadable" end
    local nameIdx = nil
    if cells.itemName then
        nameIdx = intern(store.names, cells.itemName, MAX_LEDGER_ITEM_NAMES)
        -- A full table is compacted before the name is given up on: the names no
        -- surviving row references are what overflow and retention left behind.
        if nameIdx == nil and compactNames(store) then
            nameIdx = intern(store.names, cells.itemName, MAX_LEDGER_ITEM_NAMES)
        end
    end

    local ordinal = store.nextOrdinal
    cells.kindCode = kindCode
    cells.basisCode = LEDGER_BASIS_CODES[basis]
    cells.charIdx = charIdx
    cells.nameIdx = nameIdx
    local row = { ordinal, now, packRow(cells) }
    local admitted
    if isLocal then
        -- A refused sale is NOT remembered as seen, which would read as booked and
        -- never be offered again (see "Refused invoices"): the next sweep offers it
        -- again, and the refused set counts it once however often it is refused.
        admitted = admitLocalRow(store, row, keyed and preImage or nil, now)
    else
        admitted = admitRow(store, row, keyed, captureFloor(self))
    end
    if admitted then
        if keyed then
            -- AFTER the admission, so a newcomer the caps refused cannot cost the copy
            -- it would have replaced.
            retireDuplicates(store, preImage)
            store.keys[ordinal] = preImage
            rememberObservation(store, preImage, now)
            if isLocal then
                -- A sale a full store refused earlier, recorded now that it has room.
                forgetRefusal(store, preImage)
            else
                retireLocalCopies(preImage)
            end
        end
        store.nextOrdinal = ordinal + 1
    end
    -- An open Dashboard redraws its money on the next debounce (UI/ViewDashboard.lua),
    -- and an open Ledger section its rows (UI/ViewLedger.lua). After the row is in, and
    -- after a refusal too: the caps' refusal moved a count the Ledger's banner, the
    -- Dashboard's "not recorded" line and the sidebar's mark all read, and a refusal
    -- that told no view left all three standing until something else repainted. The
    -- same two notices, so a closed window still pays nothing for them (each view
    -- marks itself dirty, and reads no store for a mark nobody sees). Contained: a
    -- producer's own handler must never pay for a view's fault.
    if type(self.NotifyDashboardLedger) == "function" then
        pcall(self.NotifyDashboardLedger, self)
    end
    if type(self.NotifyLedgerView) == "function" then
        pcall(self.NotifyLedgerView, self)
    end
    if not admitted then return false, "overflow" end
    return true
end

-- ── Reads ───────────────────────────────────────────────────────────────────

-- Has this exact pre-image already been observed on this client, under this account
-- generation? The producer, `Mail.lua`'s `resolveInvoiceIdentities`, asks it of the
-- occurrence ordinals of a mail's own expiry bucket first and, for a mail still
-- unmatched, of the bucket either side (once a previous sweep exists, only a
-- pre-image that sweep saw held), adopting the STORED pre-image on a hit, so a
-- drifting `daysLeft` cannot re-key an entry the store already holds. A sale the full
-- local store refused is not seen: the sweep offers it again (see "Refused invoices").
--
-- It settles a pending capture-floor advance before it answers (see
-- `reconcileCaptureFloor`): the sweep asks this before its first write, and matching
-- identities against a seen-set the floor then trimmed mid-sweep booked a sale twice.
-- O(1) once the floor is applied.
function BBB:LedgerObservationSeen(preImage)
    if type(preImage) ~= "string" then return false end
    local store, isLocal = peekStore(self)
    if not store or type(store.seen) ~= "table" then return false end
    -- A capture floor is a grant's, and the local store was never granted anything.
    if not isLocal then reconcileCaptureFloor(self, store) end
    return store.seen[preImage] ~= nil
end

-- The CURRENT era's rows, every cell decoded, oldest first, as FRESH records: never
-- the live table, so a caller cannot empty the store by holding its list or rewrite
-- a money figure through it. `filter` accepts `kind`, `character`, `since` and
-- `limit`. It is the full-fidelity read — the frozen cells, the pre-image, the
-- market, `uploaded` — that the producers' suites check their rows against; the
-- in-game views read `BBB:LedgerSummary`, which also folds in the previous era's.
-- In standalone mode the current store is the local one (`peekStore`), read after its
-- age window (`readLocal`'s reason).
function BBB:LedgerRows(filter)
    local out = {}
    local store, isLocal = peekStore(self)
    if not store then return out end
    if isLocal then maintainLocal(self, store) end
    if type(filter) ~= "table" then filter = nil end
    local limit = filter and tonumber(filter.limit) or nil
    local floor = captureFloor(self)
    for i = 1, #store.rows do
        local record = unpackRow(store, store.rows[i], floor)
        if record
            and (not filter or not filter.kind or record.kind == filter.kind)
            and (not filter or not filter.character or record.character == filter.character)
            and (not filter or not filter.since or record.at >= filter.since) then
            out[#out + 1] = record
            if limit and #out >= limit then break end
        end
    end
    return out
end

--- Whether the current era already holds this BUYER invoice as a booking: a
--- `sale_invoice_observed` row carrying the buyer bit, the same item name, count and
--- amount paid (`bidCopper`, the row's gross), and a frozen expiry within
--- `expiryTolerance` seconds of `expiryEpoch`. `invoice` is `{ itemName, count,
--- bidCopper, expiryEpoch, expiryTolerance }`; an absent `expiryEpoch` cannot tell two
--- mails apart and matches on the cells alone.
---
--- The guided-buying lane asks it before an invoice confirms an outstanding attempt
--- (`AHBuy.lua`'s `matchPending`): the mail lane books a buyer invoice the moment it
--- reads one nobody claimed, so a mail this store already holds is a purchase already
--- booked, and confirming an attempt from it booked the same purchase twice. Answers
--- exactly true or false, and reads the store without writing it.
function BBB:LedgerHoldsBuyerInvoice(invoice)
    if type(invoice) ~= "table" or type(invoice.itemName) ~= "string" then return false end
    local count, paid = tonumber(invoice.count), tonumber(invoice.bidCopper)
    if count == nil or paid == nil then return false end
    local store = peekStore(self)
    if not store or type(store.rows) ~= "table" then return false end
    local expiry = tonumber(invoice.expiryEpoch)
    local tolerance = math.max(0, tonumber(invoice.expiryTolerance) or 0)
    local floor = captureFloor(self)
    for i = 1, #store.rows do
        local record = unpackRow(store, store.rows[i], floor)
        if record and record.kind == "sale_invoice_observed"
            and math.floor((tonumber(record.flags) or 0) / LEDGER_FLAG_BUYER) % 2 == 1
            and record.itemName == invoice.itemName
            and record.qty == count and record.grossCopper == paid
            and (expiry == nil or record.expiryEpoch == nil
                or math.abs(record.expiryEpoch - expiry) <= tolerance) then
            return true
        end
    end
    return false
end

-- ── The summary: ONE arithmetic, two consumers ──────────────────────────────
--
-- The Ledger section and the Dashboard render the SAME money out of the SAME rows,
-- and they used to do it from two copies of the sums: `UI/ViewLedger.lua` carried
-- `summarize`, `itemBreakdown`, a per-character fold and a TRANSCRIBED copy of the
-- buyer bit below, so a correction to one surface's direction rule would have left
-- the other one confidently wrong about the same sale. Spec 06 §9.3 puts the
-- arithmetic here, beside the store whose cells it reads, and both surfaces read it.
--
-- WHAT THE FILTER DOES NOT TOUCH. `classes` — "has this client ever recorded a
-- purchase" — accumulates over every row the store holds whatever the filter says,
-- because it is a claim about the CLIENT and not about the last thirty days. That is
-- what the Ledger's "not recorded yet" band has always meant by it, and narrowing it
-- to a range would turn a quiet month into "your client cannot record purchases".

-- The daily net series' cell width and its window, in days. Thirty is spec 06 §9.8
-- block 3's ask and the renderer's own pool is ninety, so the array can never
-- outgrow the plot it is drawn on. File-local, like every other ceiling that bounds
-- how much a surface builds: a cap published on `BBB` is a cap a desktop-written
-- `AppData.lua` could raise.
local LEDGER_DAY_SECONDS = 86400
local LEDGER_DAILY_SERIES_DAYS = 30

-- The ordered item rollup's own ceiling. `itemsByKey` is bounded by the store's row
-- cap on its own; this bounds the SORTED list a surface walks, which is the one a
-- block renders the head of.
local LEDGER_ITEM_ROLLUP_MAX = 200

-- A money cell as a summable number: the store's own copper shape, and 0 for an
-- absent cell. `unpackRow` already refused every row whose cells fail this, so the
-- check is belt and braces — but the ABSENT case is real (a client that reported no
-- fee leaves the token empty) and must read as nothing rather than raise.
local function summableCopper(value)
    if not validCopper(value) then return 0 end
    return value
end

local function hasFlag(flags, bit)
    local value = tonumber(flags) or 0
    return math.floor(value / bit) % 2 == 1
end

--- One row's own money, resolved from the four stored cells and the kind that wrote
--- them. Six figures come back, in two groups that answer two different questions,
--- and keeping them apart is what makes both the columns and the totals honest.
---
--- THE SUMMARY'S CONTRIBUTIONS, which may be netted and may go negative:
---   `sale`     money the player received for goods
---   `purchase` money the player paid out
---   `cost`     what the auction house charged, NET of a deposit it gave back — so
---              a post and its cancel cancel out and only the cancel FEE remains
---
--- THE ROW'S OWN COLUMNS, every one of which is non-negative by construction:
---   `gross`    the row's headline figure
---   `fee`      what THIS row cost in fees, never a refund
---   `net`      what THIS row moved, as a magnitude — the Type column names the
---              direction, because `BBB:FormatMoney` refuses a negative by contract
---              and a money string that quietly lost its sign reads as a profit
---
--- `grossCopper` is NOT always money that moved: a post and a cancel carry the
--- LISTING's asking total, which nobody paid. Those two contribute through their
--- fee and deposit cells alone, which is why a post never reads as a sale of its own
--- asking price.
---
--- A SELLER INVOICE CREDITS THE DEPOSIT THE MAIL BROUGHT BACK. A successful auction
--- returns its deposit with the proceeds — Blizzard's own seller invoice renders
--- Amount Received = bid + deposit - consignment — while `post_observed` booked that
--- deposit as a cost when the listing went up. Leaving it uncredited read every
--- sold, addon-posted auction short by its deposit. The website books a seller
--- invoice's cash as the money the mail actually carried (`attachedMoneyCopper`,
--- spec 06 §6.5) and so absorbs the deposit; this reads the same fact the same way:
--- what the mail carried beyond bid less the cut is the deposit coming back, never
--- more than the invoice's own deposit cell says, and nothing where the client did
--- not report the mail's money — the website's fallback there is bid less the cut
--- too. A cancel's `refundedDepositCopper` is the other deposit return.
local function rowMoney(record)
    local kind = record.kind
    local gross = summableCopper(record.grossCopper)
    local fee = summableCopper(record.feeCopper)
    local deposit = summableCopper(record.depositCopper)
    local attached = summableCopper(record.attachedCopper)
    local sale, purchase, cost = 0, 0, 0
    local shown, feeShown, netShown = gross, 0, 0
    if kind == "sale_invoice_observed" then
        if hasFlag(record.flags, LEDGER_FLAG_BUYER) then
            purchase = gross
            netShown = gross
        else
            sale = gross
            -- The auction house's cut, reported by the invoice as the consignment,
            -- net of the deposit the mail brought back (see above).
            local returned = 0
            if not hasFlag(record.flags, LEDGER_FLAG_ATTACHED_MONEY_UNREPORTED) then
                returned = attached - (gross - fee)
                if returned < 0 then returned = 0 end
                if returned > deposit then returned = deposit end
            end
            cost = fee - returned
            feeShown = fee
            netShown = gross - fee + returned
        end
    elseif kind == "purchase_observed" or kind == "vendor_purchase_observed" then
        purchase = gross
        netShown = gross
    elseif kind == "vendor_sale_observed" then
        sale = gross
        netShown = gross
    elseif kind == "post_observed" then
        -- The deposit left the player's pocket at the moment of posting.
        cost = deposit
        feeShown = deposit
        netShown = deposit
    elseif kind == "cancel_observed" then
        -- The cancel cost is money out and the refunded deposit is money back, so
        -- the two net against each other in the TOTAL while the row shows both: the
        -- fee it cost and the deposit it gave back.
        cost = fee - deposit
        feeShown = fee
        netShown = deposit
    elseif kind == "mail_sent_observed" then
        -- Money the player attached to a mail has left them, whoever gets it. The
        -- COD figure is what a recipient owes and is nobody's money yet, so the
        -- headline figure here is the attachment.
        purchase = attached
        shown = attached
        netShown = attached
    else
        -- craft_observed: a craft moves no money of its own. What it books is a cost
        -- basis, and that is assembled server-side from the reagent rows.
        shown = 0
    end
    if netShown < 0 then netShown = 0 end
    return sale, purchase, cost, shown, feeShown, netShown
end

--- What a row is filed under in the per-item rollup: the name where the store has
--- one, and the id where it does not. A row with neither is not an item trade and
--- joins no bucket — folding them all under one nil key would invent an item.
local function itemKeyOf(record)
    if type(record.itemName) == "string" and record.itemName ~= "" then
        return record.itemName
    end
    if record.itemId ~= nil then return "i:" .. record.itemId end
    return nil
end

--- The classified record both surfaces consume: the store's own identity cells plus
--- the six money figures and the buyer bit resolved once, so no consumer transcribes
--- a flag constant this file keeps deliberately file-local.
local function summaryRow(record)
    local sale, purchase, cost, gross, fee, net = rowMoney(record)
    return {
        ordinal = record.ordinal,
        at = tonumber(record.at) or 0,
        kind = record.kind,
        basis = record.basis,
        flags = record.flags,
        buyer = hasFlag(record.flags, LEDGER_FLAG_BUYER),
        character = record.character,
        itemId = record.itemId,
        itemName = record.itemName,
        itemKey = itemKeyOf(record),
        qty = tonumber(record.qty),
        gross = gross, fee = fee, net = net,
        sale = sale, purchase = purchase, cost = cost,
        signedNet = sale - purchase - cost,
    }
end

--- The trailing thirty-day net array, dense, or nil when no row falls inside it.
---
--- A DAY WITH NO TRANSACTION HAS A NET OF ZERO, and that is an observation rather
--- than a gap: the local store knows every row it holds, so a day inside the window
--- with nothing in it moved no money. That is the opposite of the gold series, where
--- an unobserved bucket is a bucket nobody looked at — which is why this array
--- carries no sentinel and the renderer draws every cell.
---
--- ONE COLLISION IS STATED RATHER THAN ENGINEERED AROUND: a day whose net is exactly
--- −1 copper equals the renderer's own not-observed sentinel and draws no column. It
--- would have drawn a one-pixel column at the axis floor.
---
--- Nil rather than thirty zeros on an empty window, because thirty zeros is a claim
--- that this client watched thirty days and saw nothing happen — which is exactly
--- what an install that has recorded nothing at all has NOT done.
---
--- A DAY IS THE PLAYER'S LOCAL DAY (A4-6), the one GoldSeries.lua files a balance
--- under: the Dashboard draws this series beside the gold graph, and bucketed on the
--- UTC day a 22:00 sale in the Americas stood on tomorrow's bar. The derivation is
--- GoldSeries' own (`BBB.LocalDayIndex`), reached at call time because that file
--- loads after this one on every manifest; a second copy of the offset arithmetic
--- is how the two graphs would come to disagree about one evening. `labelUtc` says
--- which day the index is, exactly as the gold roll-up says it: true where the index
--- already IS the local date, false where this fell back to the UTC day because the
--- derivation was not there — and the Dashboard puts " UTC" beside that one.
---
--- `rows` are the summary's own admitted rows. Only a row whose UTC day lies within
--- one day of the window is asked for its local day — no real offset moves an instant
--- further than that — so the client's `date` is called for the window's rows rather
--- than for every row the store holds.
local function dailyNetSeries(rows, anchor)
    if type(anchor) ~= "number" or anchor ~= anchor or anchor <= 0 then return nil end
    local localDayOf = BBB.LocalDayIndex
    local labelUtc = type(localDayOf) == "function"
    local function dayOf(at)
        if labelUtc then
            local ok, index = pcall(localDayOf, at)
            if ok and type(index) == "number" then return index end
        end
        return math.floor(at / LEDGER_DAY_SECONDS)
    end
    local last = dayOf(anchor)
    local first = last - (LEDGER_DAILY_SERIES_DAYS - 1)
    local byDay = {}
    for i = 1, #rows do
        local row = rows[i]
        local utcDay = math.floor(row.at / LEDGER_DAY_SECONDS)
        if utcDay >= first - 1 and utcDay <= last + 1 then
            local day = dayOf(row.at)
            if day >= first and day <= last then
                byDay[day] = (byDay[day] or 0) + row.signedNet
            end
        end
    end
    local values, occupied = {}, false
    for i = 1, LEDGER_DAILY_SERIES_DAYS do
        local net = byDay[first + i - 1]
        values[i] = net or 0
        if net ~= nil then occupied = true end
    end
    if not occupied then return nil end
    return {
        values = values, firstBucket = first, lastBucket = last,
        seconds = LEDGER_DAY_SECONDS, labelUtc = labelUtc,
    }
end

--- The instant the daily window ends at: the server clock where this client has one,
--- and otherwise the newest row the filter admitted. A clockless client still gets a
--- window it can draw — the newest row's day is the last day the store knows about —
--- rather than no trend at all.
local function dailyAnchor(self, newestAt)
    -- The same guarded reader the admission chokepoint uses. It was an inline chain
    -- here and a bare call at the other two sites; one reader is what keeps a call
    -- site from forgetting the wrap.
    return addonClock(self) or newestAt
end

--- Integer-copper sums over a filtered set, plus the daily net series and the
--- per-item rollup the Dashboard's two money blocks consume (spec 06 §9.3).
---
--- `filter` honours `kind`, `character` and `since` — three of the four
--- `BBB:LedgerRows` takes. It deliberately does NOT honour `limit`: a total over a
--- truncated set is a wrong number rather than a partial one, and a caller that
--- wanted the head of a list can take it from `rows`.
---
--- Everything handed back is this call's own, built from unpacked copies: a caller
--- holds no part of the live store and cannot rewrite a money cell through it.
function BBB:LedgerSummary(filter)
    if type(filter) ~= "table" then filter = nil end
    local kind = filter and filter.kind or nil
    local character = filter and filter.character or nil
    local since = filter and tonumber(filter.since) or nil

    local out = {
        rows = {}, storedRows = 0,
        sales = 0, purchases = 0, fees = 0, net = 0,
        classes = {}, items = {}, itemsByKey = {}, characters = {},
    }
    -- EVERY row this file holds, in the order the eras ran: standalone mode's local
    -- history first (rows recorded before any desktop app connected), then the
    -- previous era's, then this one's. A rotation ends the drain, not the player's own
    -- history (see `priorList`), and a connection ends standalone mode, not the rows it
    -- recorded. Each row resolves through the interning tables of the store that holds
    -- it, so a held row carries its store beside it. The local history is read after
    -- its age window (`readLocal`), so no total sums a row the next read prunes.
    local held, from = {}, {}
    local function hold(store, rows)
        for i = 1, #rows do
            held[#held + 1] = rows[i]
            from[#held] = store
        end
    end
    local localHeld = readLocal(self, false)
    if localHeld then hold(localHeld, localHeld.rows) end
    local store = readableStore(self)
    if store then
        local prior = priorList(store)
        if prior then hold(store, prior) end
        hold(store, store.rows)
    end
    if #held == 0 then return out end

    local itemOrder, charNet, charOrder = {}, {}, {}
    local newestAt = nil

    for i = 1, #held do
        local record = unpackRow(from[i], held[i])
        if record then
            out.storedRows = out.storedRows + 1
            local row = summaryRow(record)
            if row.sale > 0 then out.classes.sales = true end
            if row.purchase > 0 then out.classes.purchases = true end
            if row.fee > 0 then out.classes.fees = true end
            if (kind == nil or row.kind == kind)
                and (character == nil or row.character == character)
                and (since == nil or row.at >= since) then
                out.rows[#out.rows + 1] = row
                out.sales = out.sales + row.sale
                out.purchases = out.purchases + row.purchase
                -- The SUMMARY's fee contribution, which is the row's fee net of any
                -- deposit it got back — not the non-negative figure the Fee column
                -- renders. A post and its cancel therefore cancel out here and leave
                -- only what the cancel actually cost.
                out.fees = out.fees + row.cost
                if newestAt == nil or row.at > newestAt then newestAt = row.at end
                local key = row.itemKey
                if key ~= nil then
                    local item = out.itemsByKey[key]
                    if item == nil then
                        item = {
                            key = key, itemId = row.itemId, itemName = row.itemName,
                            inQty = 0, outQty = 0, grossIn = 0, grossOut = 0,
                            net = 0, saleQty = 0, saleGross = 0,
                        }
                        out.itemsByKey[key] = item
                        itemOrder[#itemOrder + 1] = item
                    end
                    local qty = row.qty or 0
                    if row.sale > 0 then
                        item.outQty = item.outQty + qty
                        item.grossIn = item.grossIn + row.sale
                        item.saleQty = item.saleQty + qty
                        item.saleGross = item.saleGross + row.sale
                    end
                    if row.purchase > 0 then
                        item.inQty = item.inQty + qty
                        item.grossOut = item.grossOut + row.purchase
                    end
                    item.net = item.net + row.signedNet
                end
                local who = row.character
                if type(who) == "string" then
                    if charNet[who] == nil then
                        charNet[who] = 0
                        charOrder[#charOrder + 1] = who
                    end
                    charNet[who] = charNet[who] + row.signedNet
                end
            end
        end
    end
    out.net = out.sales - out.purchases - out.fees

    for i = 1, #itemOrder do
        local item = itemOrder[i]
        -- The player's own average sale price for the item — their own
        -- transactions, never a market figure. Absent rather than zero where
        -- nothing sold: an average of no sales is not an average.
        if item.saleQty > 0 then
            item.average = math.floor(item.saleGross / item.saleQty)
        end
        item.saleQty, item.saleGross = nil, nil
    end
    -- HIGHEST NET FIRST, which is what "top items by net" (§9.8 block 4) names, with
    -- the key breaking a tie so the order is stable across two paints of the same
    -- data rather than whatever `pairs` last answered.
    table.sort(itemOrder, function(a, b)
        if a.net ~= b.net then return a.net > b.net end
        return a.key < b.key
    end)
    local kept = #itemOrder
    if kept > LEDGER_ITEM_ROLLUP_MAX then kept = LEDGER_ITEM_ROLLUP_MAX end
    for i = 1, kept do out.items[i] = itemOrder[i] end

    for i = 1, #charOrder do
        out.characters[i] = { character = charOrder[i], net = charNet[charOrder[i]] }
    end
    -- Ordered by the SIZE of the number, so a rotation leftover with one row cannot
    -- push the character the player is on off a bounded panel.
    table.sort(out.characters, function(a, b)
        local av, bv = a.net, b.net
        if av < 0 then av = -av end
        if bv < 0 then bv = -bv end
        if av == bv then return a.character < b.character end
        return av > bv
    end)

    out.daily = dailyNetSeries(out.rows, dailyAnchor(self, newestAt))
    return out
end

-- The rows the helper may read: above the watermark, above the capture floor, under
-- an active grant. It is a VIEW, not a watermark advance — the addon never records
-- "I accepted this for transmission", because the only side that knows a batch was
-- accepted is the one that sent it. It is also a MIRROR, and holds itself to the
-- gates the helper's own drain applies: a gate only this view read would be a
-- promise about an upload it cannot see.
function BBB:LedgerDrainSet()
    local out = {}
    if not syncAllowed(self) then return out end
    local store, isLocal = peekStore(self)
    -- Standalone mode's store is never drained, whatever a policy says: the helper's
    -- reader never selects it (see "Standalone mode").
    if not store or isLocal then return out end
    local watermark = tonumber(store.uploadedThru) or 0
    local floor = captureFloor(self)
    for i = 1, #store.rows do
        local record = unpackRow(store, store.rows[i], floor)
        if record and record.ordinal > watermark and record.at > floor then
            out[#out + 1] = record
        end
    end
    return out
end

-- The store's own state, for the Ledger footer, `/bbb tasks` and the suite. It
-- carries counts and switches and NOTHING a market number could hide in.
--
-- This is the one READ that runs the generation store's maintenance pass, and
-- deliberately: the capture-floor reconciliation has to happen on the first store
-- touch after a floor advance, and a player who has just granted the lane is far more
-- likely to open a surface than to sell something. It never CREATES the store — an
-- install that has recorded nothing still answers zeros.
--
-- IN STANDALONE MODE it describes the LOCAL store (`standalone` true): `rows` and
-- `capacity` are that store's, nothing is ever uploaded or dropped to make room (a row
-- leaves after `retainDays`, or by the player's clear), and `localRefused` counts the
-- rows a full store could not keep: the mail sales still waiting to be offered again,
-- each once, and the rows lost for good (`refusedRowCount`). Otherwise it describes
-- the generation store as it always has, and `localRows` counts the history
-- standalone mode left behind, which shares neither that store's cap nor its drain.
-- The local store's age window runs here in both modes, as it does on every view
-- read of that store (`readLocal`).
function BBB:LedgerState()
    local store, isLocal = peekStore(self)
    if store and not isLocal then maintain(self, store) end
    local isStandalone = standalone(self)
    local localHeld = readLocal(self, false)
    local localRows, localRefused = 0, 0
    if localHeld then
        localRows = #localHeld.rows
        localRefused = refusedRowCount(localHeld)
    end
    -- The previous era's rows count toward what this file KEEPS (they share its
    -- cap) and toward nothing about this era's drain. A store still scoped to an
    -- era the helper has rotated away from is all history until the next row.
    local prior = 0
    local readable, current = readableStore(self)
    if readable then
        local held = priorList(readable)
        prior = held and #held or 0
        if not current then prior = prior + #readable.rows end
    end
    local rows, keyed, seen = prior, 0, 0
    local uploadedThru, overflowSent, overflowLost = 0, 0, 0
    if store and isLocal then
        rows = #store.rows
        keyed = keyedRowCount(store)
        seen = #store.seenOrder
    elseif store then
        rows = rows + #store.rows
        keyed = keyedRowCount(store)
        seen = #store.seenOrder
        uploadedThru = tonumber(store.uploadedThru) or 0
        overflowSent = tonumber(store.overflowSent) or 0
        overflowLost = tonumber(store.overflowLost) or 0
    end
    return {
        rows = rows,
        priorRows = prior,
        keyed = keyed,
        seen = seen,
        uploadedThru = uploadedThru,
        overflowSent = overflowSent,
        overflowLost = overflowLost,
        unkeyable = tonumber(self.ledgerUnkeyableObservations) or 0,
        capacity = isStandalone and localCap() or queueCap(),
        seenCapacity = seenCap(),
        retainDays = BBB.StoredBound(BBB.LEDGER_RETAIN_DAYS, 90),
        enabled = laneEnabled(),
        consent = syncAllowed(self),
        captureFloor = captureFloor(self),
        standalone = isStandalone,
        localRows = localRows,
        localCapacity = localCap(),
        localRefused = localRefused,
    }
end

--- Where a new ledger row lands right now: "generation" (the store scoped to the
--- desktop app's collection generation, which the helper drains), "local" (standalone
--- mode's store, which nothing reads but the views), or nil where none would take it —
--- recording switched off in the addon, or a helper-written install whose policy is
--- not loaded (a hand-replaced AppData.lua). The Dashboard reads it to tell a ledger
--- that records from one that cannot.
function BBB:LedgerDestination()
    if not laneEnabled() then return nil end
    if self:CollectionGeneration() then return "generation" end
    if standalone(self) then return "local" end
    return nil
end

-- ── Standalone mode's clear: the player's own press ─────────────────────────
--
-- The one way a player makes room in the local store before its rows age out (see
-- "Standalone mode"), on VendorHistory.lua's `VendorHistoryClear` pattern: the Ledger
-- section's footer offers it beside the full-store sentence, behind a two-press
-- confirmation, and it forgets the rows older than the range on screen (every row
-- under "Everything kept"). It is the player's press, never the addon's: the budget
-- does not evict these rows, and nothing here runs on its own.
--
-- The LOCAL store only, in either mode: the generation store's rows belong to the
-- upload and leave it only by acknowledgement and retention.

--- How many local rows `LedgerLocalClear(before)` would forget: the ones recorded
--- before `before` (epoch seconds), or every row for nil. A row this build cannot
--- date has no age, so only the full clear counts (and takes) it. Counted after the
--- age window (`readLocal`), so the press never counts a row the window removes.
function BBB:LedgerLocalClearCount(before)
    local store = readLocal(self, false)
    if store == nil then return 0 end
    if before == nil then return #store.rows end
    local cutoff = tonumber(before)
    if cutoff == nil or cutoff ~= cutoff then return 0 end
    local count = 0
    for i = 1, #store.rows do
        local row = store.rows[i]
        local at = type(row) == "table" and row[2] or nil
        if validSafeInteger(at) and at < cutoff then count = count + 1 end
    end
    return count
end

--- Forget local rows: the ones recorded before `before` (epoch seconds), keeping
--- every later one, or all of them for nil. A full store records again once this
--- makes room, so the count of rows it lost for good is spent; the names only the
--- forgotten rows used are given up (`compactNames`, or a fresh table when nothing is
--- kept). The seen-set stays, so an invoice still unread in the mailbox is not booked
--- again, and so does the refused set, so a sale the full store refused stays counted
--- until the next sweep offers it again and records it. The ordinal goes on counting.
--- Answers true and how many were forgotten, or false where there is no local store
--- to clear.
function BBB:LedgerLocalClear(before)
    local store = peekLocal(false)
    if store == nil then return false end
    local cutoff = nil
    if before ~= nil then
        cutoff = tonumber(before)
        if cutoff == nil or cutoff ~= cutoff then return false end
    end
    local kept, removed = {}, 0
    for i = 1, #store.rows do
        local row = store.rows[i]
        local ordinal = type(row) == "table" and row[1] or nil
        local at = type(row) == "table" and row[2] or nil
        if cutoff == nil or (validSafeInteger(at) and at < cutoff) then
            if ordinal ~= nil and ordinal == ordinal then store.keys[ordinal] = nil end
            removed = removed + 1
        else
            kept[#kept + 1] = row
        end
    end
    if removed == 0 and cutoff ~= nil then return true, 0 end
    rowsRemoved = rowsRemoved + removed
    store.rows = kept
    store.refused = 0
    if #kept == 0 then
        store.keys, store.names, store.chars = {}, {}, {}
    else
        compactNames(store)
    end
    if type(self.NotifyDashboardLedger) == "function" then
        pcall(self.NotifyDashboardLedger, self)
    end
    if type(self.NotifyLedgerView) == "function" then
        pcall(self.NotifyLedgerView, self)
    end
    return true, removed
end
