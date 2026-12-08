-- Ledger.lua — the local, append-only store the economy suite's money evidence lands in,
-- and the ONE admission chokepoint every producer emits through
-- (BBB:RecordLedgerObservation). Producers (the mail-invoice sweep, the auction, vendor,
-- mail and craft adapters) decide WHEN a row exists; this file decides whether it is
-- admissible, and owns the seen-set, overflow, retention, the store's identity, the
-- previous era's rows and standalone mode's local store.
--
-- The rows live in the per-character SavedVariables file (decision 18), a plain global the
-- helper reads through savedvars::read_character_stores. A row is two outer cells (capture
-- ordinal, frozen stamp) plus ONE comma-joined string of thirteen cells, so it costs three
-- constant-table slots. Every cell is a FROZEN capture-time fact: the helper derives its
-- idempotency and observation digests from them verbatim, so nothing here is recomputed
-- from a live clock, and the addon ships no hash primitive (the helper hashes).
--
-- CAPTURE IS LOCAL AND UNCONSENTED; ONLY THE DRAIN IS CONSENTED. An unread invoice is
-- destroyed by use, so observations are always written; the `ledger` grant gates only
-- which rows the helper may read.

local _, BBB = ...

-- ── The per-character SavedVariables file ───────────────────────────────────

-- The global the `## SavedVariablesPerCharacter:` line in every TOC names.
local LEDGER_SV_GLOBAL = "BootyBayBrokerCharDB"

_G[LEDGER_SV_GLOBAL] = _G[LEDGER_SV_GLOBAL] or {}

-- ── Shipped tunables, read at CALL time ─────────────────────────────────────
--
-- AppData.lua loads after this file, so each is read through BBB.StoredBound at use and an
-- unreadable override falls back to the shipped value. The switch is read as `~= false`.

-- The lane's kill switch: off severs capture, storage and the views; on grants nothing.
-- There is no addon-side local-only switch: the helper drains the rows straight from
-- disk, so the lever that keeps a ledger local is the helper's `ledger` consent.
if BBB.LEDGER_ENABLED == nil then BBB.LEDGER_ENABLED = true end

-- The shipped queue cap; the structural ceiling below bounds any override.
BBB.LEDGER_QUEUE_MAX = BBB.LEDGER_QUEUE_MAX or 500

-- Standalone mode's local store cap. Never evicted to make room: at the cap a new row is
-- refused and counted; rows leave by age or by the player's own clear.
BBB.LEDGER_LOCAL_MAX = BBB.LEDGER_LOCAL_MAX or 1000

-- The share of that cap at which the surfaces warn, before a row is ever refused.
local LOCAL_WARN_SHARE = 0.8

-- The seen-set cap. Above BBB.OWNED_AUCTIONS_MAX (500) on purpose, so a seller at
-- the listing cap cannot evict inside one mailbox cycle and re-mint a sale the
-- server has already booked.
BBB.LEDGER_SEEN_OBSERVATIONS_MAX = BBB.LEDGER_SEEN_OBSERVATIONS_MAX or 600

-- How long an ACKNOWLEDGED row is kept. An unacknowledged row is never pruned by age: it
-- is the only copy. The standalone local store applies this window to every row.
BBB.LEDGER_RETAIN_DAYS = BBB.LEDGER_RETAIN_DAYS or 90

-- ── Structural ceilings (file-local, deliberately) ──────────────────────────
-- A ceiling published on BBB is one AppData.lua could raise; a tunable may lower the
-- effective cap, nothing may lift it past these.
local MAX_LEDGER_ROWS = 1000
local MAX_LEDGER_SEEN_OBSERVATIONS = 600

-- The local store's ceiling: BBB:LedgerSummary walks every row on each paint.
local MAX_LEDGER_LOCAL_ROWS = 1000

-- Refused mail sales a full local store keeps waiting to record (noteRefusedInvoice),
-- past one modern inbox's worth of mail.
local MAX_LEDGER_LOCAL_REFUSED = 128

-- Keyed (invoice) rows the store may hold: the helper's reader bounds `keys` at 512, and a
-- row whose pre-image the reader dropped could not be deduplicated across a reload.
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

-- The pre-image bound, in the reader's UTF-16 units (savedvars.rs holds `keys` and the
-- seen-set to 256), not bytes: Cyrillic spends two bytes a character.
local MAX_LEDGER_PRE_IMAGE_UNITS = 256

-- The item name bound, in the reader's own unit (the wire is StoredText(64) in UTF-16
-- units): any byte bound either refuses names the wire carries or admits names the reader
-- drops, and a row whose name index resolves to nothing is dropped whole at the drain.
local MAX_LEDGER_ITEM_NAME_UNITS = 64

-- Rows one admission may evict: `table.remove(rows, 1)` is O(n), so an unbounded trim over
-- an overshot store would spend the mailbox turn. Past it the newcomer is refused with
-- `overflow` and counted.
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
-- ON-DISK CODES, declared rather than derived, so a reorder of the wire vocabulary never
-- remaps rows already on disk. savedvars.rs (LEDGER_KIND_BY_CODE, LEDGER_BASIS_BY_CODE)
-- and support/ledger_vectors.lua hold the same tables.

local LEDGER_KIND_CODES = {
    sale_invoice_observed = 1,
    purchase_observed = 2,
    post_observed = 3,
    cancel_observed = 4,
    vendor_sale_observed = 5,
    vendor_purchase_observed = 6,
    mail_sent_observed = 7,
    craft_observed = 8,
    -- 9 to 12 are the item-flow store's (IF.KIND_CODES), never reused here.
    sale_invoice_recovered = 13,
}

local LEDGER_KIND_BY_CODE = {}
for kind, code in pairs(LEDGER_KIND_CODES) do LEDGER_KIND_BY_CODE[code] = kind end

local LEDGER_BASIS_CODES = {
    mail_invoice = 1,
    client_event = 2,
    bag_diff = 3,
    confirm_time_unverified = 4,
    mail_history = 5,
}

local LEDGER_BASIS_BY_CODE = {}
for basis, code in pairs(LEDGER_BASIS_CODES) do LEDGER_BASIS_BY_CODE[code] = basis end

-- Which basis each kind may carry, and the default for a kind with exactly one. `basis` is
-- the lane's honesty: an unconfirmed legacy-AH click is booked as an unverified intent.
local LEDGER_BASIS_BY_KIND = {
    sale_invoice_observed = { mail_invoice = true },
    purchase_observed = { client_event = true, confirm_time_unverified = true },
    post_observed = { client_event = true, confirm_time_unverified = true },
    cancel_observed = { client_event = true, confirm_time_unverified = true },
    vendor_sale_observed = { bag_diff = true },
    vendor_purchase_observed = { bag_diff = true },
    mail_sent_observed = { client_event = true, confirm_time_unverified = true },
    craft_observed = { client_event = true, confirm_time_unverified = true },
    sale_invoice_recovered = { mail_history = true },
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
    sale_invoice_recovered = "mail_history",
}

-- The re-readable kinds, the only ones with a pre-image: an unread invoice answers every
-- session, so without one a /reload would mint a second row for one sale.
local LEDGER_OBSERVATION_KEY_KINDS = { sale_invoice_observed = true }

-- Which kind carries which frozen cell, in sets of their own so a second re-readable
-- source cannot make one shared table wrong for one of the two questions.
local LEDGER_EXPIRY_EPOCH_KINDS = { sale_invoice_observed = true }
local LEDGER_OUTPUT_QTY_KINDS = { craft_observed = true }

-- Which kind may carry the optional fourteenth cell (the recipe), for the same reason.
local LEDGER_RECIPE_SPELL_KINDS = { craft_observed = true }

-- An auction mail no invoice pass booked, rebuilt from the mail history (MailHistory.lua): no
-- bid, cut, deposit or expiry, a sale's money as the mail carried it, a purchase with no
-- price. Keyed by a pre-image of its own that never joins the seen-set, and written to the
-- upload store only for a helper that composes ledger schema SCHEMA; until then it waits
-- in a store of its own (`recoveredLedger`) that nothing uploads and nothing drops.
local RC = {
    KIND = "sale_invoice_recovered",
    SCHEMA = 3,
    KEY = "recoveredLedger",
    SHAPE = 1,
    -- How long after its row was booked an auction mail can still be taken: the house keeps
    -- one thirty days, and a purchase's mail arrives after its row.
    LIFETIME = 31 * DAY_SECONDS,
    -- The tombstones (`lost`) of rows removed before the mail history marked their mail,
    -- past which the earliest leaves and raises `lostThrough` instead.
    TOMBS = 256,
    -- The count the wire takes on a rebuilt row.
    MAX_COUNT = 1000000,
}
-- Rows the waiting store keeps: the mail history's own ceiling. Past it a row is refused
-- and counted, never one evicted.
local MAX_LEDGER_RECOVERED_ROWS = 500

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
-- The wire's, not this addon's: GetGameVersion answers the POOL slug, while the ledger and
-- professions lanes are keyed by the wire's FLAVOUR enum, WORKFLOW_FLAVORS. A slug this
-- table cannot place writes NO market rather than the nearest one, and a missing row
-- closes the lane: the helper reads `market.gameVersion` straight off the store and
-- refuses every row of a file whose market it cannot place.
local WIRE_FLAVOR_BY_GAME_VERSION = {
    retail = "mainline",
    mists = "mists",
    tbc = "tbc",
    wrath = "wrath",
    cata = "cata",
    forever = "forever",
    ["classic-era"] = "classic_era",
}

-- The special-mode prefix GetUploadRegionKey carries, and the flavour it means. Hardcore
-- has no row: the wire has no member for it, so it keeps `classic_era`.
local WIRE_FLAVOR_BY_SPECIAL_MODE = { ["SoD-"] = "sod" }

-- The wire's CharacterRegion and Faction enums. CN is absent: a CN client keeps its local
-- ledger and never drains.
local LEDGER_MARKET_REGIONS = { US = true, EU = true, KR = true, TW = true }
local LEDGER_MARKET_FACTIONS = { Alliance = true, Horde = true, Neutral = true }

-- ── Shared value shapes ─────────────────────────────────────────────────────

-- The positive-safe-integer shape every ordering token in this family is held to.
local function validSafeInteger(n)
    return type(n) == "number" and n > 0 and n < 2 ^ 53 and n == math.floor(n)
end

-- A copper figure a cell may carry: a non-negative integer a JSON number represents
-- exactly, the server's own copper bound.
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

-- Whether `value` is text the helper's reader will hold: well-formed UTF-8, no NUL, one to
-- `maxUnits` UTF-16 units, as Rust's `bounded_text_ok` reads it. WoW's Lua has no UTF-8
-- library, so sequences are validated while counted.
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

-- What the views read off this file, kept between their reads: `records` holds the
-- resident records (summaryRowOf), `n` is the change mark every write a view could read
-- moves (BBB:LedgerRevision), and the rest is the scope the last mark found the stores in.
local views = { n = 0, records = setmetatable({}, { __mode = "k" }) }

-- The profit's model and the press record (filled under "Profit", below), declared here so
-- the admission chokepoint can name a purchase's press.
local PF = {}

-- The character this file belongs to, as the client spells it. It is a REQUIRED
-- cell: the reader drops a row whose `charIdx` resolves to nothing, so a client
-- that cannot name the character cannot file a row at all.
local function playerName()
    local name = BBB:GetPlayerName()
    if not boundedText(name, MAX_LEDGER_CHARACTER_BYTES) then return nil end
    return name
end

-- One of this addon's own accessors, pcall'd: a raise inside a mailbox sweep would end the
-- sweep. Absent, non-callable and raising all answer nil.
local function guardedSelf(self, name, ...)
    local f = self[name]
    if type(f) ~= "function" then return nil end
    local ok, value = pcall(f, self, ...)
    if not ok then return nil end
    return value
end

-- The addon's own clock through the same door: a positive non-NaN number or nil.
local function addonClock(self)
    local seconds = guardedSelf(self, "ServerNow")
    if type(seconds) ~= "number" or seconds ~= seconds or seconds <= 0 then
        return nil
    end
    return seconds
end

-- ── The one translation into the wire's flavour vocabulary ──────────────────
--
-- The addon names a client by its POOL slug and an upload region token that may carry a
-- mode prefix (`SoD-US`); the wire names it by FLAVOUR and a bare region code. Published
-- because two lanes send it (the ledger's market and Professions.lua's upload identity),
-- and a second copy of the maps would be a second answer. nil, nil where the client cannot
-- be placed; every caller fails closed.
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

-- UploadFlavorAndRegion through `self`, pcall'd: nil where it is absent or raises.
local function wireFlavorAndRegion(self)
    local resolve = self.UploadFlavorAndRegion
    if type(resolve) ~= "function" then return nil end
    local ok, flavor, region = pcall(resolve, self)
    if not ok then return nil end
    return flavor, region
end

-- The market this file belongs to, in the WIRE's vocabulary, or nil when an axis is
-- unresolved: `market` is required on every wire row, so the whole table fails closed.
-- Only `faction` may be absent (a Pandaren before choosing a side); an unreadable realm is
-- a client still loading, which is waited out.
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

-- Bridge.lua's ConfirmRulesetKey for a market's region: absent confirms, a raise confirms
-- nothing.
local function rulesetConfirms(self, region)
    local confirm = self.ConfirmRulesetKey
    if type(confirm) ~= "function" then return true end
    local ok, confirmed = pcall(confirm, self, region)
    return ok and confirmed == true
end

-- Keep the file's market current, re-derived on every touch: a faction can change under
-- one file (a paid change, a Pandaren choosing a side), and a Classic house is
-- faction-split. Rows already on disk travel with the store's ONE market. A touch that
-- cannot derive a market (a loading screen) leaves it. A `forever` binding is re-checked
-- against the live ruleset first and UNBOUND when the reading does not confirm it, so
-- Hardcore sales never ship under the normal market; a new binding is refused the same way.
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

-- A fresh copy of the store's market: the live table would let a caller rewrite every
-- row's wire market.
local function copyMarket(market)
    if type(market) ~= "table" then return nil end
    return {
        gameVersion = market.gameVersion,
        region = market.region,
        realm = market.realm,
        faction = market.faction,
    }
end

-- The per-character SavedVariables table, the one accessor GoldSeries.lua and
-- Professions.lua share. Without `create` a missing or non-table global reads as nil,
-- so a reader never creates bookkeeping. With it the table is made and stamped with the
-- file's DB-root svSchema, the twin of Core.lua's `db.global.svSchema`: the helper
-- refuses only a PLAUSIBLE stamp above what it understands.
local function characterDb(create)
    local db = _G[LEDGER_SV_GLOBAL]
    if type(db) ~= "table" then
        if not create then return nil end
        db = {}
        _G[LEDGER_SV_GLOBAL] = db
    end
    if create then db.svSchema = BBB.SV_SCHEMA end
    return db
end
BBB.CharacterDb = characterDb

-- ── Standalone mode: the store the helper never reads ───────────────────────
--
-- An install with no collection generation in force (Bridge.lua BBB:CollectionGeneration):
-- one no desktop app has written, one whose app was never signed in, or an addon manager's
-- placeholder over the app's floor. It records into `BootyBayBrokerCharDB.localLedger`, which
-- nothing uploads: the helper's reader (savedvars.rs parse_character_db_cursor) takes only
-- the `ledger`, `professions` and `itemFlow` fields and skips every sibling whole, a match
-- test_ledger.lua holds. It is the player's own history: never evicted by the budget, refused
-- and counted past its cap, emptied only by age (`maintainLocal`) or the player's clear; a
-- refused MAIL sale waits in `refusedInvoices` to be offered again. Once a generation is in
-- force, new rows go to the generation store and this one stays readable as history. Rows are packed like the
-- generation store's; nothing for the upload (identity, watermark, floor, market) is kept.
local LOCAL_LEDGER_KEY = "localLedger"

-- The local store's own shape stamp: a store a newer build wrote is refused rather
-- than written over (the CraftQueue.lua and VendorHistory.lua rule).
local LOCAL_LEDGER_SHAPE = 1

-- Bridge.lua's BBB:IsStandalone, through guardedSelf so a raise costs no row.
local function standalone(self)
    return guardedSelf(self, "IsStandalone") == true
end

-- PEEK at the local store without creating it, strict about every table a reader
-- walks for `peekStore`'s reason. `bookkeeping` asks for the seen-set too, which the
-- producers' reads walk and the views do not.
local function peekLocal(bookkeeping)
    if not laneEnabled() then return nil end
    local db = characterDb()
    if not db then return nil end
    local store = db[LOCAL_LEDGER_KEY]
    if type(store) ~= "table" or store.v ~= LOCAL_LEDGER_SHAPE then return nil end
    if type(store.rows) ~= "table" or type(store.keys) ~= "table" then return nil end
    if type(store.chars) ~= "table" or type(store.names) ~= "table" then return nil end
    if bookkeeping and (type(store.seen) ~= "table" or type(store.seenOrder) ~= "table") then
        return nil
    end
    return store
end

-- PEEK at the store without creating or rescoping it: the sub-table only when it is a
-- table scoped to the CURRENT generation, so reading never creates bookkeeping. Strict
-- about every table a reader walks (a raise inside an OnShow takes the surface down); a
-- corrupt store reads as empty. With no generation in force the local store answers
-- instead, and the second value says so.
local function peekStore(self)
    if not laneEnabled() then return nil end
    local generation = self:CollectionGeneration()
    if not generation then
        local held = peekLocal(true)
        if held == nil then return nil end
        return held, true
    end
    local db = characterDb()
    if not db then return nil end
    local store = db.ledger
    if type(store) ~= "table" then return nil end
    if store.generation ~= generation then return nil end
    if type(store.rows) ~= "table" or type(store.keys) ~= "table" then return nil end
    if type(store.chars) ~= "table" or type(store.names) ~= "table" then return nil end
    if type(store.seen) ~= "table" or type(store.seenOrder) ~= "table" then return nil end
    return store, false
end

-- Release the store's normal WoW Forever market once the client positively reports
-- Hardcore, so a session that records no row cannot flush a normal-market binding over the
-- rows recorded before. Released, not rebound. For Core's ResetRulesetIdentity.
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
-- The drain is generation-gated, so a rotation (account switch, sign-out, token expiry)
-- ends the UPLOAD of an era's rows, not the player's history: they move to
-- `store.prior.rows` as `{ ordinal, at, packed, preImage }`, which the helper never reads,
-- the views still read, and overflow gives up first. They resolve through the same `chars`
-- and `names` tables, which a rotation keeps while any prior row does.

-- The prior rows, or nil where the store holds none or holds something that is not
-- a list.
local function priorList(store)
    local prior = store.prior
    if type(prior) ~= "table" or type(prior.rows) ~= "table" then return nil end
    return prior.rows
end

-- Every row a VIEW may read: the store whatever era it is scoped to, so a store the helper
-- has rotated away from reads as history rather than as an empty ledger, and so does one
-- read with no generation in force (writes then go to the local store, and nothing drains).
local function readableStore(self)
    if not laneEnabled() then return nil end
    local generation = self:CollectionGeneration()
    local db = characterDb()
    if not db then return nil end
    local store = db.ledger
    if type(store) ~= "table" then return nil end
    if type(store.rows) ~= "table" or type(store.keys) ~= "table" then return nil end
    if type(store.chars) ~= "table" or type(store.names) ~= "table" then return nil end
    return store, generation ~= nil and store.generation == generation
end

-- With no generation in force, the generation's store as history: what it booked is not
-- booked again into the local store. Nil under a generation.
local function bookedHistory(self)
    if self:CollectionGeneration() then return nil end
    return (readableStore(self))
end

-- The rows a rotation carries forward: every prior row, then the outgoing era's with their
-- pre-images folded in; nothing where the interning tables are unreadable.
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
-- `storeRef`: sixteen lowercase hex characters naming ONE instance of this store. Every
-- store counts ordinals from 1 under the same generation, so the helper keys each
-- acknowledgement by this token (`ledgerStoresUploadedThrough`, Bridge.lua) and a store
-- applies only its own; a file lost to a WTF reset comes back as a new instance the helper
-- starts from nothing. Minted from the clock and two random draws; it identifies nothing else.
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

-- The character a store belongs to, `<name>-<realm>`, or nil while the client cannot say;
-- stored as `owner`. Players copy character folders, so a store opened by a character other
-- than its owner is a copy and takes a name of its own (ensureStoreIdentity).
local function ownerKey(self)
    local name = playerName()
    if not name then return nil end
    local realm = guardedSelf(self, "GetUploadRealmName")
    if not boundedText(realm, MAX_LEDGER_REALM_BYTES) then return nil end
    return name .. "-" .. realm
end

-- The watermark the store held under a name it has since given up, or 0: read only by
-- overflow (`evictOldest`), never by retention, the drain or a row's `uploaded`.
local function legacyWatermark(store)
    local n = tonumber(store.legacyUploadedThru)
    if not validSafeInteger(n) then return 0 end
    return n
end

-- Give the store a new name and restart its watermark, which acknowledged rows under the
-- OLD name (possibly another store's ordinals): every row reads as unsent until the helper
-- sends it again under the new name (the server settles a duplicate). What the old name
-- acknowledged is kept as `legacyUploadedThru` for overflow alone, clamped to this store's
-- rows, until the first stamp under the new name retires it; otherwise every eviction in
-- that gap would count as a loss for the rest of the era.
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
    views.n = views.n + 1
end

-- Give a store with no readable identity one, and a copied store one of its own. An
-- unreadable owner names nobody; a named store with no owner adopts its opener.
local function ensureStoreIdentity(self, store)
    local owner = ownerKey(self)
    if validStoreRef(store.storeRef) then
        if owner == nil or store.owner == owner then return end
        if type(store.owner) ~= "string" then
            store.owner = owner
            views.n = views.n + 1
            return
        end
    end
    reidentify(self, store, owner)
end

-- The writable store, created on first use and RESCOPED when its generation is not the
-- current one (its rows move to `store.prior.rows`). Two corruption postures, as in
-- WorkflowReceipts.lua: `nextOrdinal`, `rows` and `keys` corrupt under a matching
-- generation fail CLOSED (the dedupe key's uniqueness carrier, the evidence, the hash
-- input); the seen-set, retirements, interning tables, watermark and overflow counters
-- HEAL at use, since the server's UNIQUE index absorbs what a healed watermark costs.
local function ledgerStore(self)
    if not laneEnabled() then return nil end
    local generation = self:CollectionGeneration()
    if not generation then return nil end
    local db = characterDb(true)
    local store = db.ledger
    if type(store) ~= "table" then
        if store ~= nil then RC.loseAll(self) end
        store = {}
        db.ledger = store
    end
    if store.generation ~= generation then
        local carried = outgoingRows(store)
        local seen = store.seen
        store.generation = generation
        store.nextOrdinal = 1
        store.uploadedThru = 0
        store.overflowSent = 0
        store.overflowLost = 0
        store.overflowAt = nil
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
        if type(seen) == "table" then
            for preImage, at in pairs(seen) do RC.unseen(store, preImage, at) end
        end
        -- Re-derived rather than carried across a rotation.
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
        if store.seen ~= nil then RC.loseAll(self) end
        store.seen = {}
        -- Its retirements stood on the set that just healed away (see forgetSeen).
        store.retired = nil
    end
    if type(store.seenOrder) ~= "table" then store.seenOrder = {} end
    -- The previous era's rows are history, not evidence anything drains, so a
    -- `prior` that is not a list heals away rather than refusing the write.
    if store.prior ~= nil and priorList(store) == nil then
        RC.loseAll(self)
        store.prior = nil
    end
    healCounter(store, "uploadedThru")
    healCounter(store, "overflowSent")
    healCounter(store, "overflowLost")
    refreshMarket(self, store)
    return store
end

-- ── The clocks ──────────────────────────────────────────────────────────────

-- The SERVER clock, and only it: BBB:ServerNow() falls back to a display clock hours off
-- realm time, and a bucket derived from it would re-key the same unread invoice next
-- session and count one sale twice.
local function serverClock()
    local seconds = BBB.ClientCall(_G.GetServerTime)
    if type(seconds) ~= "number" or seconds <= 0 or seconds ~= math.floor(seconds) then
        return nil
    end
    return seconds
end

-- ── Interning ───────────────────────────────────────────────────────────────

-- Rows that have left the store this session by any door, for the name compactor alone.
local rowsRemoved = 0

-- The index of `text` in a bounded interning array, added when there is room; nil when
-- full, which the caller writes as no name.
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
-- Four money cells serve eight kinds, mapped once here:
--   gross    the headline money: what a sale realised, a purchase cost, a COD collects
--   fee      what the house or the system took: consignment, a cancel cost
--   deposit  a deposit MOVEMENT (returned by an invoice, refunded by a cancel); never the
--            deposit paid at post time, which the post row already books
--   attached the cash actually observed moving: an invoice mail's money, a sent mail's
-- support/ledger_vectors.lua carries the same mapping and the suite compares them.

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
        -- A figure the producer could not read stays ABSENT, never 0: a "0" reaches the
        -- website as a reported zero fee or deposit.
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
    -- {buyer, seller} only: a temp invoice is counted by the producer, never booked.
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
        -- The UNBUCKETED instant, required on the wire: the producer can adopt a stored
        -- bucket on a drift hit, so instant and bucket may disagree and neither may be
        -- re-derived from the other.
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
    -- One item cell: the id when the mail carried exactly one item, else absent.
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
    -- 0 or absent both mean unknown, so a zero normalises to absence rather than costing
    -- the row.
    local recipeSpellId = d.recipeSpellId
    if recipeSpellId == 0 then recipeSpellId = nil end
    if recipeSpellId ~= nil and not validItemId(recipeSpellId) then return nil end
    -- A craft moves no money: it books the lot a server-side cost basis attaches to, so
    -- `outputQty` rides its own cell (the quantity cell counts casts).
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
        -- The recipe, a TRAILING OPTIONAL cell: a row with one is fourteen cells and every
        -- other row stays the thirteen the shipped reader parses. Absent is unknown.
        recipeSpellId = recipeSpellId,
    }
end

-- A recovered row's cells: the count, an item id where the mail history held one, a sale's
-- money taken in the attached cell (at least a copper; a purchase carries none), the buyer
-- bit alone, and in the thirteenth cell the occurrence that tells identical mails taken in
-- one second apart; every other money cell absent.
function RC.cells(d)
    if d.invoiceType ~= "buyer" and d.invoiceType ~= "seller" then return nil end
    if not validCount(d.count, RC.MAX_COUNT) or d.count < 1 then return nil end
    if d.itemId ~= nil and not validItemId(d.itemId) then return nil end
    if not validCount(d.occurrence, MAX_INVOICE_OCCURRENCE) or d.occurrence < 1 then return nil end
    local buyer = d.invoiceType == "buyer"
    if buyer and d.moneyCopper ~= nil then return nil end
    if not buyer and (not validCopper(d.moneyCopper) or d.moneyCopper < 1) then return nil end
    return {
        itemId = d.itemId,
        itemName = d.itemName,
        qty = d.count,
        attached = (not buyer) and d.moneyCopper or nil,
        flags = buyer and LEDGER_FLAG_BUYER or 0,
        occurrence = d.occurrence,
    }
end

local function cellsFor(kind, details)
    if kind == "sale_invoice_observed" then return invoiceCells(details) end
    if kind == RC.KIND then return RC.cells(details) end
    if kind == "mail_sent_observed" then return mailSentCells(details) end
    if kind == "craft_observed" then return craftCells(details) end
    if ITEM_TRADE_KINDS[kind] then return itemTradeCells(kind, details) end
    return nil
end

-- ── Packing ─────────────────────────────────────────────────────────────────

-- One cell of the packed string; an EMPTY token is ABSENT, so every present token is a
-- safe non-negative integer and "no fee reported" differs from "no fee". `%.0f`, never
-- `%d`: PUC 5.1's %d casts through a long, 32 bits on Windows, and wraps past 2^31. Zero
-- is spelled by hand because `%.0f` writes -0 as "-0", which neither reader parses.
local function token(value)
    if value == nil then return "" end
    if value == 0 then return "0" end
    return ("%.0f"):format(value)
end

-- Thirteen cells, or fourteen: the optional cell is appended only when present, so every
-- row stays parseable by a reader that knows thirteen.
local function packRow(cells)
    local packed = {
        token(cells.kindCode), token(cells.basisCode), token(cells.charIdx),
        token(cells.itemId), token(cells.nameIdx), token(cells.qty),
        token(cells.gross), token(cells.fee), token(cells.deposit),
        token(cells.attached), token(cells.flags),
        token(cells.expiryEpoch), token(cells.outputQty or cells.occurrence),
    }
    if cells.recipeSpellId ~= nil then
        packed[14] = token(cells.recipeSpellId)
    end
    return table.concat(packed, ",")
end

-- Whether the helper has ACKNOWLEDGED a row: its ordinal at or below the watermark AND its
-- stamp above the capture floor. The helper never sends a row at or below the floor, so by
-- the ordinal alone a pre-grant row would read as uploaded while it is the only copy.
local function rowAcknowledged(store, ordinal, at, floor)
    if not validSafeInteger(ordinal) or not validSafeInteger(at) then return false end
    if ordinal > (tonumber(store.uploadedThru) or 0) then return false end
    return at > (floor or 0)
end

-- The reverse, into `decoded` (cells 1 to 14, nil for an absent token), a scratch array
-- the caller reads before the next decode: a paint reads every row, and a table per row
-- here was garbage the summary's own table copied. A row this build cannot spell is
-- DROPPED, never repaired: a defaulted cell is a claim nobody made. Answers the ordinal,
-- the stamp and the four interned fields, or nil.
local decoded = {}

local function decodeRow(store, row)
    if type(row) ~= "table" then return nil end
    local ordinal, at, packed = row[1], row[2], row[3]
    if not validSafeInteger(ordinal) then return nil end
    if not validSafeInteger(at) then return nil end
    if type(packed) ~= "string" then return nil end
    local n, pos, len = 0, 1, #packed
    while true do
        n = n + 1
        if n > 14 then return nil end
        local stop = packed:find(",", pos, true)
        local last = (stop or (len + 1)) - 1
        if last < pos then
            decoded[n] = nil
        else
            local _, digits = packed:find("^%d+", pos)
            if digits ~= last then return nil end
            local value = tonumber(packed:sub(pos, last))
            if not validCopper(value) then return nil end
            decoded[n] = value
        end
        if stop == nil then break end
        pos = stop + 1
    end
    for i = n + 1, 14 do decoded[i] = nil end
    -- Thirteen cells, or fourteen with the recipe; anything else is unreadable.
    if n ~= 13 and n ~= 14 then return nil end
    local kind = decoded[1] and LEDGER_KIND_BY_CODE[decoded[1]]
    local basis = decoded[2] and LEDGER_BASIS_BY_CODE[decoded[2]]
    if not kind or not basis then return nil end
    if not LEDGER_BASIS_BY_KIND[kind][basis] then return nil end
    local character = decoded[3] and store.chars[decoded[3]]
    if type(character) ~= "string" then return nil end
    local itemName = nil
    if decoded[5] ~= nil then
        itemName = store.names[decoded[5]]
        if type(itemName) ~= "string" then return nil end
    end
    if decoded[11] == nil then return nil end
    if kind == RC.KIND then
        -- No bid, cut or deposit; the mail's money on a sale alone; the buyer bit alone; the
        -- occurrence in the thirteenth cell.
        if decoded[7] ~= nil or decoded[8] ~= nil or decoded[9] ~= nil then return nil end
        if decoded[11] ~= 0 and decoded[11] ~= LEDGER_FLAG_BUYER then return nil end
        if (decoded[10] == nil) ~= (decoded[11] == LEDGER_FLAG_BUYER) then return nil end
        if decoded[13] == nil or decoded[13] < 1 or decoded[13] > MAX_INVOICE_OCCURRENCE then
            return nil
        end
    elseif decoded[7] == nil then
        return nil
    end
    -- Each frozen cell is present exactly on the kind that requires it, and the
    -- reader drops a row on either half of that biconditional. Refusing the same
    -- rows here keeps the in-game view and the drain reading one store.
    if (decoded[12] ~= nil) ~= (LEDGER_EXPIRY_EPOCH_KINDS[kind] == true) then return nil end
    if kind ~= RC.KIND and (decoded[13] ~= nil) ~= (LEDGER_OUTPUT_QTY_KINDS[kind] == true) then
        return nil
    end
    -- The fourteenth is a craft's alone, and optional only on a craft.
    if decoded[14] ~= nil and not LEDGER_RECIPE_SPELL_KINDS[kind] then return nil end
    return ordinal, at, kind, basis, character, itemName
end

-- The full-fidelity record of one row, for the drain's and the producers' reads. `floor`
-- is the capture floor `uploaded` is read against.
local function unpackRow(store, row, floor)
    local ordinal, at, kind, basis, character, itemName = decodeRow(store, row)
    if ordinal == nil then return nil end
    return {
        ordinal = ordinal,
        at = at,
        kind = kind,
        basis = basis,
        character = character,
        itemId = decoded[4],
        itemName = itemName,
        qty = decoded[6],
        grossCopper = decoded[7],
        feeCopper = decoded[8],
        depositCopper = decoded[9],
        attachedCopper = decoded[10],
        flags = decoded[11],
        expiryEpoch = decoded[12],
        outputQty = kind ~= RC.KIND and decoded[13] or nil,
        occurrence = kind == RC.KIND and decoded[13] or nil,
        recipeSpellId = decoded[14],
        -- A copy: a view holding the live market could rewrite every row's.
        market = copyMarket(store.market),
        preImage = store.keys[ordinal],
        uploaded = rowAcknowledged(store, ordinal, at, floor),
    }
end

-- ── Reclaiming the names no row uses ────────────────────────────────────────
--
-- Overflow and retention drop rows, never names, so a FULL `names` table is compacted
-- before a name is given up on: rebuilt from the names surviving rows reference, in order,
-- with each row's cell 5 rewritten. The index is not in the digest pre-image, so nothing
-- the helper hashes or sends moves.

-- A row's name index (cell 5) without unpacking the row; false for an unreadable row,
-- which stops the compactor rewriting this store.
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
-- ONE FAMILY LEAVES TOGETHER. Identical sales in one bucket differ only in the trailing
-- occurrence ordinal, which Mail.lua's resolveInvoiceIdentities walks up to the first
-- unused one. Forgetting a lower member while a higher one stays opens a gap that books a
-- sale twice, so whatever leaves takes its whole family; the next sweep re-observes it,
-- retireDuplicates drops the old copy, and the server dedupes a resend.

local function seenCap()
    local cap = BBB.StoredBound(BBB.LEDGER_SEEN_OBSERVATIONS_MAX, 600)
    if cap > MAX_LEDGER_SEEN_OBSERVATIONS then cap = MAX_LEDGER_SEEN_OBSERVATIONS end
    if cap < 1 then cap = 1 end
    return cap
end

-- A pre-image's family: everything but the trailing ordinal, matched from the END (an item
-- name may carry the separator). nil for a string with no ordinal.
local function observationFamily(preImage)
    if type(preImage) ~= "string" then return nil end
    return preImage:match("^(.*\030)%d+$")
end

-- Drop one pre-image from the seen map, and its retirement with it: a retirement left
-- behind would revive when the identity is minted again.
local function forgetSeen(store, preImage)
    RC.unseen(store, preImage, store.seen[preImage])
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
-- `store.refusedInvoices` names the mail sales a FULL local store refused, against the
-- server second a sweep last offered each. Kept OUT of the seen-set, which Mail.lua reads
-- as booked: LedgerObservationSeen answers false, the next sweep re-mints the same
-- pre-image, and a repeat refusal re-stamps the one entry. An entry leaves when the sale is
-- recorded, when its mail leaves unrecorded (then a lost row), or by retention; past
-- MAX_LEDGER_LOCAL_REFUSED the entry offered longest ago becomes a lost row.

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

-- Remember that the full store refused `preImage` at `at`. Past the bound the entry offered
-- longest ago becomes a lost row (an untrustworthy entry goes first, uncounted).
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
-- `store.retired` names the seen pre-images whose MAIL HAS LEFT the inbox (Mail.lua
-- retireInvoice). A retired identity is never held again, so a later identical sale is its
-- own row; this is the copy that survives a /reload. An entry lives only as long as its
-- seen entry, costs two literals, and is bounded: only the newest retirements matter.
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

-- Record that `preImage`'s mail has left the inbox; answers whether that is now on disk.
function BBB:RetireLedgerObservation(preImage)
    if type(preImage) ~= "string" then return false end
    local store, isLocal = peekStore(self)
    -- With no generation in force, a sale the generation's store booked is retired there.
    if store == nil or (isLocal and store.seen[preImage] == nil) then
        local history = bookedHistory(self)
        if history and type(history.seen) == "table" and type(history.seenOrder) == "table"
            and history.seen[preImage] ~= nil then
            store = history
        end
    end
    if not store then return false end
    if store.seen[preImage] == nil then
        -- A refused sale whose mail left unrecorded is lost for good.
        if forgetRefusal(store, preImage) then
            bumpCounter(store, "refused")
            views.n = views.n + 1
        end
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
local function retiredIn(store, preImage)
    return type(store) == "table" and type(store.retired) == "table"
        and type(store.seen) == "table" and store.retired[preImage] == true
        and store.seen[preImage] ~= nil
end

function BBB:LedgerObservationRetired(preImage)
    if type(preImage) ~= "string" then return false end
    local store, isLocal = peekStore(self)
    if retiredIn(store, preImage) then return true end
    if store and not isLocal then return false end
    return retiredIn(bookedHistory(self), preImage)
end

-- ── Maintenance: reclamation, the capture floor, retention ──────────────────
--
-- Session-scoped and idempotent, so a /reload replays each once for free.
local appliedFloor = nil
local retentionAt = nil

-- The `ledger` lane's grant from the validated APP_INFO policy; an absent accessor is a
-- lane nobody granted.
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

-- The capture floor, applied to the seen-set once per floor advance: entries at or below
-- it would make the next visit mint nothing for sales the floor made undrainable, so they
-- are cleared and re-observed once, above it. Whole FAMILIES, and BEFORE a sweep matches
-- identities (LedgerObservationSeen runs it first), or a split family books a sale twice.
-- Rows are not pruned by the floor: overflow already drops the oldest, and a pre-grant row
-- leaves when its sale is re-observed (retireDuplicates).
local function reconcileCaptureFloor(self, store)
    local floor = captureFloor(self)
    if floor <= 0 or appliedFloor == floor then return floor end
    appliedFloor = floor
    views.n = views.n + 1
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

-- Apply the helper's acknowledgement: EVIDENCE, never authorization. Advancing the
-- watermark is the whole prune: acknowledged rows stay for the in-game Ledger and become
-- the ones overflow and retention may take. Only this store's own stamp, keyed by
-- `storeRef`. A stamp at or past the store's next ordinal means a restored file that
-- re-spends sent ordinals: the store takes a new identity instead. Monotonic, and the
-- first stamp that applies retires the old name's watermark.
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
    views.n = views.n + 1
    return true
end

-- The helper's acknowledgement for this store (Bridge.lua's validated
-- `ledgerStoresUploadedThrough`), or nil.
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

    -- Retention, the only age-based removal: a row older than the window AND acknowledged.
    -- An unacknowledged row is the only copy of that sale.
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
            RC.removed(store, row, store.keys[ordinal])
            store.keys[ordinal] = nil
            rowsRemoved = rowsRemoved + 1
        else
            kept[#kept + 1] = row
        end
    end
    -- A pass that took nothing keeps the list it read, which the views' mark holds.
    if #kept == #store.rows then return end
    views.n = views.n + 1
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

-- Evict one row: the oldest ACKNOWLEDGED (rowAcknowledged's reading, or an earlier name's
-- through legacyWatermark), else the oldest unacknowledged. Always the oldest, never the
-- newcomer: with consent off nothing is acknowledged, and protecting old rows would
-- discard every new sale on arrival.
local function uploadedForOverflow(store, ordinal, at, floor)
    if rowAcknowledged(store, ordinal, at, floor) then return true end
    if not validSafeInteger(ordinal) or not validSafeInteger(at) then return false end
    return ordinal <= legacyWatermark(store) and at > (floor or 0)
end

-- The newest moment of a row overflow took (`overflowAt`): rows leave in the order they were
-- booked, and a row booked after its moment can be older than rows already gone.
local function noteOverflow(store, row)
    local at = type(row) == "table" and row[2] or nil
    if not validSafeInteger(at) then return end
    local held = store.overflowAt
    if not validSafeInteger(held) or at > held then store.overflowAt = at end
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
                RC.removed(store, row, store.keys[ordinal])
                store.keys[ordinal] = nil
                rowsRemoved = rowsRemoved + 1
                bumpCounter(store, "overflowSent")
                noteOverflow(store, row)
                return true
            end
            fallback = fallback or i
        end
    end
    if not fallback then return false end
    local row = table.remove(store.rows, fallback)
    local ordinal = type(row) == "table" and row[1] or nil
    if ordinal ~= nil then
        RC.removed(store, row, store.keys[ordinal])
        store.keys[ordinal] = nil
    end
    rowsRemoved = rowsRemoved + 1
    bumpCounter(store, "overflowLost")
    noteOverflow(store, row)
    return true
end

-- Retire every OTHER row filed under `preImage`: a re-observation of a sale already held
-- (after the capture floor cleared its seen entry, or the bounded seen-set evicted it).
-- The NEWER copy is kept, the one the drain may send; the server dedupes it if the old one
-- went. The previous era's rows are searched too.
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

-- The rows this file holds against the ONE cap: this era's and the previous era's.
local function heldRows(store)
    local prior = priorList(store)
    return #store.rows + (prior and #prior or 0)
end

-- Give up the previous era's OLDEST row: first to go, since it can never drain, and counted
-- in neither overflow counter (both describe this era's uploads).
local function evictPrior(store)
    local prior = priorList(store)
    if prior == nil or #prior == 0 then return false end
    local row = table.remove(prior, 1)
    if type(row) == "table" then RC.removed(store, row, row[4]) end
    rowsRemoved = rowsRemoved + 1
    if #prior == 0 then store.prior = nil end
    return true
end

-- Admit one row against both ceilings; a refusal is COUNTED (`overflowLost`).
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

-- The writable local store, created on its first row, with ledgerStore's two corruption
-- postures; a store a newer build wrote is refused.
local function localStore()
    local db = characterDb(true)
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

-- The local store's retention: every row older than BBB.LEDGER_RETAIN_DAYS leaves (nothing
-- here is acknowledged); an undatable row stays. Rate-limited, and run before each
-- admission and every view read (`readLocal`). A pass that frees room spends the count of
-- rows lost for good; refused sales still waiting stay counted.
local localRetentionAt = nil

-- Drop the refused-set entries offered before `cutoff`, and any a reader cannot trust.
local function pruneRefusedInvoices(store, cutoff)
    local held = store.refusedInvoices
    if type(held) ~= "table" then return end
    for preImage, at in pairs(held) do
        if type(preImage) ~= "string" or not validSafeInteger(at) or at < cutoff then
            held[preImage] = nil
            views.n = views.n + 1
        end
    end
    if next(held) == nil then store.refusedInvoices = nil end
end

-- The local store's age window: a row stamped before the first return leaves it. Nil
-- while the clock is unreadable; the second return is the clock.
local function localCutoff(self)
    local now = addonClock(self)
    if not now then return nil end
    local retain = BBB.StoredBound(BBB.LEDGER_RETAIN_DAYS, 90)
    if retain < 1 then retain = 1 end
    return now - retain * DAY_SECONDS, now
end

local function maintainLocal(self, store)
    local cutoff, now = localCutoff(self)
    if not cutoff then return end
    if localRetentionAt and now - localRetentionAt < LEDGER_RETENTION_INTERVAL then return end
    localRetentionAt = now
    pruneRefusedInvoices(store, cutoff)
    local kept, removed = {}, 0
    for i = 1, #store.rows do
        local row = store.rows[i]
        local ordinal = type(row) == "table" and row[1] or nil
        local at = type(row) == "table" and row[2] or nil
        if validSafeInteger(at) and at < cutoff then
            RC.removed(store, row, validSafeInteger(ordinal) and store.keys[ordinal] or nil)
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
    views.n = views.n + 1
end

-- The local store for a READ, its age window applied first, so no surface sums a row
-- the next read prunes; nil where there is none.
local function readLocal(self, bookkeeping)
    local held = peekLocal(bookkeeping)
    if held then maintainLocal(self, held) end
    return held
end

-- Admit one row to the local store, or refuse it: NEVER an eviction (the rows are the only
-- copy), even under a lowered cap. A refused mail sale waits to be offered again; any other
-- refused row is lost for good.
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

-- A sale the local store booked standalone, observed again under a generation once a
-- desktop app connected: the local copy leaves (retireDuplicates' rule) so the views do not
-- count it twice, and a refused one stops waiting.
local function retireLocalCopies(preImage)
    local held = peekLocal(false)
    if held == nil then return end
    retireDuplicates(held, preImage)
    forgetRefusal(held, preImage)
end

-- ── The one admission chokepoint ────────────────────────────────────────────
--
-- Every ledger row enters SavedVariables here. Producers decide WHEN; this decides WHETHER,
-- refusing in one order: the closed kind set, the kind's basis, the per-kind shape, a
-- usable clock, a readable store (the generation's, or standalone mode's local one), then
-- the caps. Returns true, or false and a refusal word: `unsupported_kind`, `invalid_basis`,
-- `invalid_details`, `no_server_clock`, `store_unreadable`, `overflow`.
function BBB:RecordLedgerObservation(kind, details)
    -- Every exit below may move a count a view reads (a refusal's included).
    views.n = views.n + 1
    local kindCode = LEDGER_KIND_CODES[kind]
    if not kindCode then return false, "unsupported_kind" end
    if type(details) ~= "table" then return false, "invalid_details" end
    local recovered = kind == RC.KIND

    local basis = details.basis or LEDGER_DEFAULT_BASIS[kind]
    if not LEDGER_BASIS_CODES[basis] or not LEDGER_BASIS_BY_KIND[kind][basis] then
        return false, "invalid_basis"
    end

    local cells = cellsFor(kind, details)
    if not cells then return false, "invalid_details" end
    -- A name the wire cannot carry costs the NAME, never the row: most producers discard
    -- this refusal, so refusing would make a money row vanish untraced.
    if cells.itemName ~= nil and not wireText(cells.itemName, MAX_LEDGER_ITEM_NAME_UNITS) then
        cells.itemName = nil
    end

    -- The pre-image, for the one re-readable kind. It is the helper's hash input and
    -- this store's own dedupe key, and it is stored VERBATIM: a re-joined
    -- reconstruction would be a different digest and a duplicated sale.
    local keyed = (LEDGER_OBSERVATION_KEY_KINDS[kind] or recovered) and true or false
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
    -- A recovered row reaches this store only for a helper whose reader takes the kind.
    if recovered and RC.schema(self) < RC.SCHEMA then return false, "unsupported_kind" end

    -- An observation-derived kind needs the SERVER clock itself (the pre-image's bucket
    -- comes from it); a confirm-time kind takes the addon's clock. No clock mints nothing.
    local now
    if keyed and not recovered then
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
    -- A row booked after its moment keeps that moment: a held invoice's sweep, a recovered
    -- mail's take. Never one past now.
    local at = now
    if details.observedAt ~= nil then
        if not validSafeInteger(details.observedAt) or details.observedAt > now then
            return false, "invalid_details"
        end
        at = details.observedAt
    elseif recovered then
        return false, "invalid_details"
    end

    -- The store the row lands in: the generation's, which the helper drains; with no
    -- generation in force the local one, which nothing reads but the views (see
    -- "Standalone mode").
    local store, isLocal = nil, false
    if self:CollectionGeneration() then
        store = ledgerStore(self)
    elseif laneEnabled() then
        -- A sale the generation's store holds was booked there, and is booked once.
        if keyed and not recovered and RC.holds(bookedHistory(self), preImage) then
            return true, "held"
        end
        store, isLocal = localStore(), true
    end
    if not store or (recovered and isLocal) then return false, "store_unreadable" end
    local character = playerName()
    if recovered and details.character ~= nil then
        character = boundedText(details.character, MAX_LEDGER_CHARACTER_BYTES)
            and details.character or nil
    end
    if not character then return false, "store_unreadable" end
    -- The local store's only maintenance is its age window, run first so an aged row makes
    -- room for this one.
    if isLocal then maintainLocal(self, store) else maintain(self, store) end
    if recovered and RC.holds(store, preImage) then return true, "held" end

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
    local row = { ordinal, at, packRow(cells) }
    local admitted
    if isLocal then
        -- A refused sale is NOT remembered as seen (that reads as booked); the refused set
        -- counts it once.
        admitted = admitLocalRow(store, row, keyed and preImage or nil, now)
    else
        admitted = admitRow(store, row, keyed, captureFloor(self))
    end
    if admitted then
        if recovered then
            store.keys[ordinal] = preImage
        elseif keyed then
            -- AFTER the admission, so a newcomer the caps refused cannot cost the copy
            -- it would have replaced.
            retireDuplicates(store, preImage)
            store.keys[ordinal] = preImage
            rememberObservation(store, preImage, at)
            if isLocal then
                -- A sale a full store refused earlier, recorded now that it has room.
                forgetRefusal(store, preImage)
            else
                retireLocalCopies(preImage)
            end
        end
        store.nextOrdinal = ordinal + 1
        -- Which of the addon's presses bought it, beside the row: never a cell of it.
        if kind == "purchase_observed" and details.press ~= nil then
            PF.tag(at, ordinal, details.press)
        end
    end
    -- An open Dashboard and Ledger section repaint on their next debounce, after a refusal
    -- too (the counts they show moved). Contained: a producer never pays for a view's fault.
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

-- Has this pre-image been observed on this client under this generation? Mail.lua's
-- resolveInvoiceIdentities asks per occurrence ordinal and adopts a STORED pre-image on a
-- hit. A sale the full local store refused is not seen. A pending capture-floor advance is
-- settled first, so a sweep never matches against a set trimmed mid-sweep. With no
-- generation in force, what the generation's store booked is seen too.
function BBB:LedgerObservationSeen(preImage)
    if type(preImage) ~= "string" then return false end
    local store, isLocal = peekStore(self)
    if store and type(store.seen) == "table" then
        -- A capture floor is a grant's, and the local store was never granted anything.
        if not isLocal then reconcileCaptureFloor(self, store) end
        if store.seen[preImage] ~= nil then return true end
    end
    if store and not isLocal then return false end
    local history = bookedHistory(self)
    if history == nil then return false end
    return (type(history.seen) == "table" and history.seen[preImage] ~= nil)
        or RC.holds(history, preImage)
end

-- The CURRENT era's rows, every cell decoded, oldest first, as FRESH records
-- (BBB._introspect.LedgerRows). `filter` accepts `kind`, `character`, `since` and
-- `limit`. The full-fidelity read the producers' suites check rows against; the views
-- read BBB:LedgerSummary. The rows the store holds, as the views' last read left them:
-- standalone mode's age window is the views' prune (`readLocal`), never this reader's.
BBB._seams.LedgerRows = function(filter)
    local out = {}
    local store = peekStore(BBB)
    if not store then return out end
    if type(filter) ~= "table" then filter = nil end
    local limit = filter and tonumber(filter.limit) or nil
    local floor = captureFloor(BBB)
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

--- Whether the ledger already holds this BUYER invoice as a booking, in the current era's rows
--- or an earlier era's: same item name, count and amount paid, and a frozen expiry within
--- `expiryTolerance` of `expiryEpoch` (an absent one matches on the cells alone). AHBuy.lua asks before confirming an attempt from
--- an invoice, so one purchase is not booked twice. Read-only.
function BBB:LedgerHoldsBuyerInvoice(invoice)
    if type(invoice) ~= "table" or type(invoice.itemName) ~= "string" then return false end
    local count, paid = tonumber(invoice.count), tonumber(invoice.bidCopper)
    if count == nil or paid == nil then return false end
    local expiry = tonumber(invoice.expiryEpoch)
    local tolerance = math.max(0, tonumber(invoice.expiryTolerance) or 0)
    local function holds(store, rows)
        for i = 1, rows and #rows or 0 do
            local ordinal, _, kind, _, _, itemName = decodeRow(store, rows[i])
            local held = decoded[12]
            if ordinal ~= nil and kind == "sale_invoice_observed"
                and math.floor((tonumber(decoded[11]) or 0) / LEDGER_FLAG_BUYER) % 2 == 1
                and itemName == invoice.itemName
                and decoded[6] == count and decoded[7] == paid
                and (expiry == nil or held == nil or math.abs(held - expiry) <= tolerance) then
                return true
            end
        end
        return false
    end
    local store, isLocal = peekStore(self)
    if store and type(store.rows) == "table" and holds(store, store.rows) then return true end
    if store and not isLocal then return holds(store, priorList(store)) end
    -- A purchase the store booked in another era is held too: with no generation in force,
    -- and under one the store has not yet rotated to.
    local history = readableStore(self)
    return history ~= nil and (holds(history, priorList(history)) or holds(history, history.rows))
end

-- ── Recovered rows: an auction mail no invoice pass booked ──────────────────

-- The ledger schema the helper composes, 1 where it advertises none.
function RC.schema(self)
    local value = guardedSelf(self, "HelperMaxLedgerSchema")
    if type(value) ~= "number" then return 1 end
    return value
end

-- Whether `store` (any row store of this file, or nil) keeps a row keyed `preImage`.
function RC.holds(store, preImage)
    if type(store) ~= "table" or type(preImage) ~= "string" then return false end
    if type(store.keys) == "table" then
        for _, key in pairs(store.keys) do
            if key == preImage then return true end
        end
    end
    local prior = priorList(store)
    for i = 1, prior and #prior or 0 do
        local row = prior[i]
        if type(row) == "table" and row[4] == preImage then return true end
    end
    return false
end

-- The waiting store, or nil; strict about every table a reader walks.
function RC.peek()
    if not laneEnabled() then return nil end
    local db = characterDb()
    local store = db and db[RC.KEY]
    if type(store) ~= "table" or store.v ~= RC.SHAPE then return nil end
    if not validSafeInteger(store.nextOrdinal) or type(store.rows) ~= "table" then return nil end
    if type(store.keys) ~= "table" or type(store.chars) ~= "table" then return nil end
    if type(store.names) ~= "table" then return nil end
    if store.lost ~= nil and type(store.lost) ~= "table" then return nil end
    return store
end

-- ── The character a kept store is ──────────────────────────────────────────

--- The live character the kept stores (the held invoices, the mail history, the waiting rows)
--- are stamped with: its name alone, or nil while the client cannot name it. No realm id: a
--- GUID that read another realm's for one session would set the character's own stores aside.
function BBB.KeptOwner()
    return playerName()
end

--- How a kept store's stamp (`owner`) stands to the live character's name (`name`, as
--- BBB.KeptOwner answers): "none" where it names no one, "mine" where it names this character
--- (BBB.KeptSameName, whichever of the two is a WoW Forever first name alone), "foreign"
--- otherwise, an unreadable live name included.
function BBB.KeptStanding(owner, name)
    if owner == nil then return "none" end
    if name == nil then return "foreign" end
    if BBB.KeptSameName(owner, name) or BBB.KeptSameName(name, owner) then return "mine" end
    return "foreign"
end

--- Whether a character name a store holds is the live character's: the same name, or on WoW
--- Forever the first name alone, which an earlier build wrote when the client handed no
--- surname.
function BBB.KeptSameName(name, live)
    if type(name) ~= "string" or type(live) ~= "string" then return false end
    if name == live then return true end
    if guardedSelf(BBB, "GetGameVersion") ~= "forever" then return false end
    local constants = rawget(_G, "Constants")
    local separators = type(constants) == "table"
        and rawget(constants, "CharacterNameSeparatorConsts") or nil
    local separator = type(separators) == "table"
        and rawget(separators, "CHARACTERNAME_SURNAME_SEPARATOR") or nil
    if type(separator) ~= "string" or separator == "" then separator = " " end
    return not name:find(separator, 1, true)
        and live:sub(1, #name + #separator) == name .. separator
end

-- The waiting store, created where there is none for the character writing it; nil where
-- one is there and unreadable.
function RC.make()
    local db = characterDb(true)
    if db[RC.KEY] == nil then
        db[RC.KEY] = { v = RC.SHAPE, owner = BBB.KeptOwner(), nextOrdinal = 1,
            refused = 0, rows = {}, keys = {}, chars = {}, names = {} }
    end
    return RC.peek()
end

-- Whether the waiting store is this character's (BBB.KeptStanding), or stamped with no one
-- and holding no other character's row, which it then takes. A character file copied to
-- another character carries the store, and its rows are never that character's to write or
-- move.
function RC.mine(store)
    if type(store) ~= "table" then return false end
    local live = BBB.KeptOwner()
    if not live then return false end
    local standing = BBB.KeptStanding(store.owner, live)
    if standing == "none" then
        for _, who in pairs(store.chars) do
            if not BBB.KeptSameName(who, live) then return false end
        end
        store.owner = live
    elseif standing ~= "mine" then
        return false
    end
    return true
end

-- One row's account of its auction mail, as LedgerInvoiceEvidence and a tombstone carry it, or
-- nil for a row that books none: a mail invoice (`subject`, the money the client reported,
-- `buyer`) or a guided purchase, which claimed its won mail's invoice (`itemId`, `itemName`,
-- `qty`).
function RC.nativeOf(store, row, key)
    local _, at, kind, _, _, itemName = decodeRow(store, row)
    if at == nil then return nil end
    if kind == "purchase_observed" then
        return { at = at, itemId = decoded[4], itemName = itemName, qty = decoded[6], buyer = true }
    end
    if kind ~= "sale_invoice_observed" then return nil end
    local flags, money = decoded[11], decoded[10]
    if math.floor(flags / LEDGER_FLAG_ATTACHED_MONEY_UNREPORTED) % 2 == 1 then money = nil end
    return { at = at, subject = RC.subjectOf(key), money = money,
        buyer = math.floor(flags / LEDGER_FLAG_BUYER) % 2 == 1 }
end

-- The natives of one kind at one moment are counted together: one mark of the mail history
-- answers any of them.
function RC.family(native)
    if native.subject then return "s" .. native.subject end
    return "p" .. tostring(native.qty) .. "\030" .. tostring(native.itemId or native.itemName)
end

-- How many natives of `family` other than `leaving` stand at `at`: rows of every row store,
-- sales a seen-set names with no row, and tombstones. A store that cannot be read counts as
-- holding without end.
function RC.siblings(at, family, leaving)
    local stores = RC.stores()
    if not stores then return math.huge end
    local count = 0
    for _, store in ipairs({ stores.localStore or false, stores.ledger or false }) do
        if store then
            local prior = priorList(store)
            for _, list in ipairs({ store.rows, prior or {} }) do
                for i = 1, #list do
                    local row = list[i]
                    if row ~= leaving and type(row) == "table" and row[2] == at then
                        local key = list == prior and row[4] or store.keys[row[1]]
                        local native = RC.nativeOf(store, row, key)
                        if native and RC.family(native) == family then count = count + 1 end
                    end
                end
            end
            for preImage, seenAt in pairs(type(store.seen) == "table" and store.seen or {}) do
                local subject = seenAt == at and RC.subjectOf(preImage)
                if subject and "s" .. subject == family and not RC.holds(store, preImage) then
                    count = count + 1
                end
            end
        end
    end
    for _, tomb in ipairs(stores.waiting and stores.waiting.lost or {}) do
        local native = RC.tombNative(tomb)
        if native and native.at == at and RC.family(native) == family then count = count + 1 end
    end
    return count
end

-- Up to `through`, any auction mail may have been booked by a row no store holds any more,
-- so none taken by then is rebuilt.
function RC.bar(through)
    if BBB.FIRST_OPEN ~= true or not validSafeInteger(through) then return end
    local store = RC.make()
    if not store then return end
    if not validSafeInteger(store.lostThrough) or through > store.lostThrough then
        store.lostThrough = through
    end
end

-- Every mail at once, through the clock's own lifetime: rows left unread.
function RC.loseAll(self)
    local now = addonClock(self)
    if now then RC.bar(math.floor(now) + RC.LIFETIME) end
end

-- A tombstone as the native it stands for, or nil for one this build cannot read.
function RC.tombNative(tomb)
    if type(tomb) ~= "table" or not validSafeInteger(tomb.a) then return nil end
    if tomb.s ~= nil and type(tomb.s) ~= "string" then return nil end
    return { at = tomb.a, subject = tomb.s, money = tomb.m, buyer = tomb.b, itemId = tomb.i,
        itemName = tomb.n, qty = tomb.q, tomb = true }
end

-- A native row leaving for good (`leaving`; nil for a sale the seen-set named). Where the mail
-- history marked as many mails as there are natives of its kind at its moment, its own mail is
-- among them and nothing is kept. Otherwise it stays as a tombstone that accounts for one mail
-- exactly as the row did (LedgerInvoiceEvidence), until no mail it could account for can be in
-- the rebuild window; past TOMBS the earliest leaves and bars every mail through its lifetime,
-- as does a row no mail could be paired with.
function RC.lose(native, leaving)
    if BBB.FIRST_OPEN ~= true or not validSafeInteger(native.at) then return end
    local now = addonClock(BBB)
    local stale = now and math.floor(now) - 2 * RC.LIFETIME or nil
    if stale and native.at < stale then return end
    if not native.subject and native.itemId == nil and native.itemName == nil then
        return RC.bar(native.at + RC.LIFETIME)
    end
    local family = RC.family(native)
    local marked = tonumber(guardedSelf(BBB, "MailHistoryMarked", native)) or 0
    if marked >= 1 + RC.siblings(native.at, family, leaving) then return end
    local store = RC.make()
    if not store then return end
    if type(store.lost) ~= "table" then store.lost = {} end
    local kept = {}
    for _, tomb in ipairs(store.lost) do
        local held = RC.tombNative(tomb)
        if held and not (stale and held.at < stale) then kept[#kept + 1] = tomb end
    end
    kept[#kept + 1] = { a = native.at, s = native.subject, m = native.money, b = native.buyer,
        i = native.itemId, n = native.itemName, q = native.qty }
    if #kept > RC.TOMBS then
        local first = 1
        for i = 2, #kept do
            if kept[i].a < kept[first].a then first = i end
        end
        RC.bar(table.remove(kept, first).a + RC.LIFETIME)
    end
    store.lost = kept
end

-- The sender a mail invoice's pre-image carries (its fourth component, with seven after it).
function RC.senderOf(preImage)
    if type(preImage) ~= "string" or preImage:sub(1, 1) == "\031" then return nil end
    local parts = {}
    for part in (preImage .. "\030"):gmatch("(.-)\030") do parts[#parts + 1] = part end
    if #parts < 11 or parts[4] == "" then return nil end
    return parts[4]
end

-- The subject a mail invoice's pre-image carries (its fifth component, with six after it).
function RC.subjectOf(preImage)
    if type(preImage) ~= "string" then return nil end
    local parts = {}
    for part in (preImage .. "\030"):gmatch("(.-)\030") do parts[#parts + 1] = part end
    if #parts < 11 then return nil end
    return table.concat(parts, "\030", 5, #parts - 6)
end

-- A row leaving `store` for good, by any door. A recovered row's mail is marked rebuilt in the
-- mail history, which never rebuilds it again, so it leaves nothing behind.
function RC.removed(store, row, key)
    if BBB.FIRST_OPEN ~= true then return end
    local native = RC.nativeOf(store, row, key)
    if native == nil then return end
    -- A sale the seen-set still names stands in its row's place until that entry goes.
    if type(key) == "string" and type(store.seen) == "table" and store.seen[key] ~= nil then
        return
    end
    RC.lose(native, row)
end

-- A seen entry leaving `store` where no row of the store holds its sale any more: the sale
-- leaves as a native whose money is not known.
function RC.unseen(store, preImage, at)
    if BBB.FIRST_OPEN ~= true or not validSafeInteger(at) or RC.holds(store, preImage) then
        return
    end
    RC.lose({ at = at, subject = RC.subjectOf(preImage) }, nil)
end

-- Every row store this character's file holds, each readable, or nil where one is there and
-- unreadable: a rebuild read against part of the evidence stands beside a row a view reads
-- once the rest is readable again. The generation's store is read whatever era or policy is
-- in force, as the views read it once a policy is.
function RC.stores()
    if not laneEnabled() then return nil end
    local db = characterDb()
    local out = {}
    if db == nil then return out end
    if db[LOCAL_LEDGER_KEY] ~= nil then
        out.localStore = peekLocal(false)
        if out.localStore == nil then return nil end
    end
    local ledger = db.ledger
    if ledger ~= nil then
        if type(ledger) ~= "table" or type(ledger.rows) ~= "table" or type(ledger.keys) ~= "table"
            or type(ledger.chars) ~= "table" or type(ledger.names) ~= "table"
            or (ledger.prior ~= nil and priorList(ledger) == nil) then
            return nil
        end
        out.ledger = ledger
    end
    if db[RC.KEY] ~= nil then
        out.waiting = RC.peek()
        if out.waiting == nil then return nil end
    end
    return out
end

-- One row into the waiting store: refused and counted past MAX_LEDGER_RECOVERED_ROWS.
function RC.wait(self, details)
    local cells = RC.cells(details)
    if not cells or not validSafeInteger(details.observedAt) then
        return false, "invalid_details"
    end
    if cells.itemName ~= nil and not wireText(cells.itemName, MAX_LEDGER_ITEM_NAME_UNITS) then
        cells.itemName = nil
    end
    local character = playerName()
    if not character then return false, "store_unreadable" end
    local store = RC.make()
    if not store then return false, "store_unreadable" end
    if not RC.mine(store) then return false, "foreign" end
    views.n = views.n + 1
    if #store.rows >= MAX_LEDGER_RECOVERED_ROWS then
        bumpCounter(store, "refused")
        return false, "overflow"
    end
    cells.charIdx = intern(store.chars, character, MAX_LEDGER_CHARACTERS)
    if not cells.charIdx then return false, "store_unreadable" end
    if cells.itemName then
        cells.nameIdx = intern(store.names, cells.itemName, MAX_LEDGER_ITEM_NAMES)
    end
    cells.kindCode = LEDGER_KIND_CODES[RC.KIND]
    cells.basisCode = LEDGER_BASIS_CODES.mail_history
    local ordinal = store.nextOrdinal
    store.rows[#store.rows + 1] = { ordinal, details.observedAt, packRow(cells) }
    store.keys[ordinal] = details.preImage
    store.nextOrdinal = ordinal + 1
    for _, notify in ipairs({ "NotifyDashboardLedger", "NotifyLedgerView" }) do
        if type(self[notify]) == "function" then pcall(self[notify], self) end
    end
    return true
end

-- A waiting row as the details RecordLedgerObservation takes, its own character with it,
-- or nil.
function RC.detailsOf(store, row)
    local ordinal, at, kind, _, character, itemName = decodeRow(store, row)
    if ordinal == nil or kind ~= RC.KIND then return nil end
    local buyer = decoded[11] == LEDGER_FLAG_BUYER
    return { invoiceType = buyer and "buyer" or "seller", count = decoded[6],
        itemId = decoded[4], itemName = itemName, moneyCopper = decoded[10],
        occurrence = decoded[13], observedAt = at, preImage = store.keys[ordinal],
        character = character }
end

-- Whether a recovered row may enter the upload store: a helper that composes ledger schema 3,
-- a policy in force, and an upload realm named, as for every invoice of the money lane.
function RC.uploadable(self)
    return RC.schema(self) >= RC.SCHEMA and self:CollectionGeneration() ~= nil
        and guardedSelf(self, "GetUploadRealmName") ~= nil
end

--- Keep one auction mail the mail history holds and no ledger row accounts for
--- (MailHistory.lua): in the upload store where RC.uploadable, else in the waiting store.
--- `details`: invoiceType, count (1 to RC.MAX_COUNT), itemId?, itemName?, moneyCopper (a
--- sale's, at least 1; a purchase carries none), occurrence (1 to 64), observedAt (the take)
--- and preImage. Answers true (and "held" where a row keyed `preImage` is kept already), or
--- false and the refusal: refused while a row store is unreadable, and into a waiting store
--- another character's file brought ("foreign").
function BBB:RecordRecoveredInvoice(details)
    if not laneEnabled() then return false, "off" end
    if type(details) ~= "table" or not wireText(details.preImage, MAX_LEDGER_PRE_IMAGE_UNITS) then
        return false, "invalid_details"
    end
    if not RC.cells(details) then return false, "invalid_details" end
    local stores = RC.stores()
    if not stores then return false, "store_unreadable" end
    if RC.holds(stores.waiting, details.preImage) or RC.holds(stores.ledger, details.preImage) then
        return true, "held"
    end
    if RC.uploadable(self) then
        local ok, why = self:RecordLedgerObservation(RC.KIND, details)
        if ok then return ok, why end
    end
    return RC.wait(self, details)
end

--- Move this character's waiting rows into the upload store once RC.uploadable, oldest first,
--- each under its own character; a row the store refuses keeps waiting. Answers how many
--- moved.
function BBB:MoveRecoveredInvoices()
    local store = RC.peek()
    if not store or #store.rows == 0 then return 0 end
    if not RC.uploadable(self) then return 0 end
    if not RC.mine(store) then return 0 end
    local kept, moved = {}, 0
    for i = 1, #store.rows do
        local row = store.rows[i]
        local details = RC.detailsOf(store, row)
        local ok, done = false, false
        if details then ok, done = pcall(self.RecordLedgerObservation, self, RC.KIND, details) end
        if ok and done then
            moved = moved + 1
            store.keys[row[1]] = nil
        else
            kept[#kept + 1] = row
        end
    end
    if moved == 0 then return 0 end
    store.rows = kept
    views.n = views.n + 1
    if #kept == 0 then store.chars, store.names, store.keys = {}, {}, {} end
    return moved
end

-- The character a name names into `out.characters`; an `owner` stamp (`<name>-<realm>`)
-- also names its realm into `out.realms`.
function RC.nameInto(out, value, stamped)
    if type(value) ~= "string" then return end
    if stamped then
        local name, realm = value:match("^([^%-]+)%-(.+)$")
        if realm then out.realms[realm] = true end
        value = name
    end
    if value ~= nil and value ~= "" then out.characters[value] = true end
end

-- Where a store's rows date what it kept (LedgerInvoiceEvidence's horizon), or nil where it
-- vouches for nothing it lost. Its first row, and its first row after a gap in its ordinals,
-- dates it: a new era restarts at 1, the current one starts at 1 unless its first rows left,
-- and any other jump is rows that left. A recovered row is stamped with its mail's take and
-- dates nothing; rows after a gap that are all recovered date nothing the store kept, save in
-- a store that never lost a row: one era, from its first ordinal.
function RC.horizonOf(store, lists)
    local previous, gap, from, lost = nil, true, nil, false
    for _, list in ipairs(lists) do
        local rows, carried = list[1], list[2]
        local first = true
        for i = 1, #rows do
            local row = rows[i]
            local ordinal = type(row) == "table" and row[1] or nil
            if validSafeInteger(ordinal) and validSafeInteger(row[2]) then
                if (previous ~= nil and ordinal ~= previous + 1 and ordinal ~= 1)
                    or (previous == nil and ordinal ~= 1)
                    or (first and not carried and previous ~= nil and ordinal ~= 1) then
                    gap, lost = true, true
                end
                first = false
                previous = ordinal
                local _, _, kind = decodeRow(store, row)
                if gap and kind ~= RC.KIND then from, gap = row[2], false end
            end
        end
    end
    if gap and previous ~= nil and (lost or #lists > 1) then return math.huge end
    return from
end

--- What the ledger can say of auction mail, for MailHistory.lua, read from every row store
--- the views read (RC.stores); all of it absent where one is unreadable. `natives`: every
--- mail invoice row as { at, subject, money, buyer } (money nil where the client reported
--- none), every sale the seen-set still names with no row as { at, subject }, every guided
--- purchase as { at, itemId, itemName, qty, buyer }, which claimed its won mail's invoice, and
--- every tombstone of a row since removed (RC.lose) as the native it was, with `tomb`.
--- `horizon`: the latest of the stores' (RC.horizonOf). `lostThrough`: up to when any mail
--- may have been booked by a row since removed (RC.bar). `keys`: the recovered rows' keys.
--- `characters`: every character a store names; `realms`: every realm the upload store's
--- owner stamp names; `senders`: every sender a mail invoice row or seen-set entry names.
--- Read-only.
function BBB:LedgerInvoiceEvidence()
    local out = { natives = {}, keys = {}, characters = {}, realms = {}, senders = {} }
    local stores = RC.stores()
    if not stores then return out end
    local waiting = stores.waiting
    if waiting then
        for _, key in pairs(waiting.keys) do out.keys[key] = true end
        RC.nameInto(out, waiting.owner)
        for _, who in pairs(waiting.chars) do RC.nameInto(out, who) end
        if validSafeInteger(waiting.lostThrough) then out.lostThrough = waiting.lostThrough end
        for _, tomb in ipairs(type(waiting.lost) == "table" and waiting.lost or {}) do
            out.natives[#out.natives + 1] = RC.tombNative(tomb)
        end
    end
    local keyed, seenSets = {}, {}
    for _, store in ipairs({ stores.localStore or false, stores.ledger or false }) do
        if store then
            if store == stores.ledger then RC.nameInto(out, store.owner, true) end
            for _, who in pairs(store.chars) do RC.nameInto(out, who) end
            if type(store.seen) == "table" then seenSets[#seenSets + 1] = store.seen end
            local lists = { { store.rows, false } }
            local prior = priorList(store)
            if prior then table.insert(lists, 1, { prior, true }) end
            for _, list in ipairs(lists) do
                local rows, carried = list[1], list[2]
                for i = 1, #rows do
                    local row = rows[i]
                    local key = type(row) == "table" and (carried and row[4] or store.keys[row[1]])
                    if type(key) == "string" then keyed[key] = true end
                    local _, _, kind = decodeRow(store, row)
                    if kind == RC.KIND then
                        if type(key) == "string" then out.keys[key] = true end
                    elseif kind ~= nil then
                        local native = RC.nativeOf(store, row, key)
                        if native and (native.subject or native.qty) then
                            out.natives[#out.natives + 1] = native
                        end
                        local sender = native and native.subject and RC.senderOf(key)
                        if sender then out.senders[sender] = true end
                    end
                end
            end
            local from = RC.horizonOf(store, lists)
            if from ~= nil and (out.horizon == nil or from > out.horizon) then out.horizon = from end
        end
    end
    for _, seen in ipairs(seenSets) do
        for preImage, at in pairs(seen) do
            local subject = not keyed[preImage] and validSafeInteger(at) and RC.subjectOf(preImage)
            if subject then out.natives[#out.natives + 1] = { at = at, subject = subject } end
            local sender = RC.senderOf(preImage)
            if sender then out.senders[sender] = true end
        end
    end
    return out
end

-- ── The summary: ONE arithmetic, two consumers ──────────────────────────────
--
-- The Ledger section and the Dashboard read the same rows through this one arithmetic;
-- gold mailed away sits in the Net alone, with no tile of its own and outside the
-- Dashboard's Spent and Profit. `classes` ("has this client ever recorded a purchase") ignores the
-- filter: it is a claim about the client, not about a range.

-- The daily net series' window, in days; file-local like every surface-bounding cap.
local LEDGER_DAILY_SERIES_DAYS = 30

-- The ordered item rollup's own ceiling. `itemsByKey` is bounded by the store's row
-- cap on its own; this bounds the SORTED list a surface walks, which is the one a
-- block renders the head of.
local LEDGER_ITEM_ROLLUP_MAX = 200

-- A money cell as a summable number, 0 for an absent cell (a fee the client did not report).
local function summableCopper(value)
    if not validCopper(value) then return 0 end
    return value
end

local function hasFlag(flags, bit)
    local value = tonumber(flags) or 0
    return math.floor(value / bit) % 2 == 1
end

--- One row's own money, from the four stored cells and its kind, in two groups:
---   summary contributions, which may net and go negative: `sale`, `purchase`, `cost`
---   (what the house charged, net of any deposit it gave back) and `mailed` (gold the
---   player mailed away, which leaves them and buys nothing);
---   the row's own columns, non-negative: `gross`, `fee` (never a refund) and `net` (a
---   magnitude; the Type column names the direction, since FormatMoney refuses negatives).
--- A post's and a cancel's gross is the listing's asking total, which nobody paid, so they
--- contribute through fee and deposit alone. A seller invoice credits the deposit the mail
--- brought back (its money beyond bid less the cut, capped at the invoice's deposit cell),
--- as the website does. Read off one row's four money cells and its flags.
local function rowMoney(kind, grossCell, feeCell, depositCell, attachedCell, flags)
    local gross = summableCopper(grossCell)
    local fee = summableCopper(feeCell)
    local deposit = summableCopper(depositCell)
    local attached = summableCopper(attachedCell)
    local sale, purchase, cost, mailed = 0, 0, 0, 0
    local shown, feeShown, netShown = gross, 0, 0
    -- The deposit this row brought back, which `cost` is net of.
    local returned = 0
    if kind == "sale_invoice_observed" then
        if hasFlag(flags, LEDGER_FLAG_BUYER) then
            purchase = gross
            netShown = gross
        else
            sale = gross
            -- The auction house's cut, reported by the invoice as the consignment,
            -- net of the deposit the mail brought back (see above).
            if not hasFlag(flags, LEDGER_FLAG_ATTACHED_MONEY_UNREPORTED) then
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
    elseif kind == RC.KIND then
        -- What the mail carried is a sale's money received; a purchase has no price, and
        -- nothing stands in for one.
        shown = 0
        if not hasFlag(flags, LEDGER_FLAG_BUYER) then
            sale = attached
            netShown = attached
        end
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
        returned = deposit
    elseif kind == "mail_sent_observed" then
        -- Money the player attached to a mail has left them, whoever gets it, and
        -- bought nothing, even where it settles a COD. The COD figure is what a
        -- recipient owes and is nobody's money yet, so the headline figure here is
        -- the attachment.
        mailed = attached
        shown = attached
        netShown = attached
    else
        -- craft_observed: a craft moves no money of its own. What it books is a cost
        -- basis, and that is assembled server-side from the reagent rows.
        shown = 0
    end
    if netShown < 0 then netShown = 0 end
    return sale, purchase, cost, mailed, shown, feeShown, netShown, returned
end

--- What a row is filed under in the per-item rollup: the name where the store has
--- one, and the id where it does not. A row with neither is not an item trade and
--- joins no bucket — folding them all under one nil key would invent an item.
local function itemKeyOf(itemName, itemId)
    if type(itemName) == "string" and itemName ~= "" then return itemName end
    if itemId ~= nil then return "i:" .. itemId end
    return nil
end

--- The classified record both surfaces consume, ONE table per row, straight off the
--- packed cells: the store's own identity cells plus the seven money figures and the
--- buyer bit resolved once, so no consumer transcribes a flag constant this file keeps
--- deliberately file-local. nil for a row this build cannot spell.
---
--- RESIDENT: a record is a function of the row's three slots and the two names its cells
--- resolve through, so it is made once and kept (`views.records`, keyed weakly by the row,
--- never a field on it: rows are SavedVariables), and made again only when one of those
--- five reads differently. A record is SHARED by every summary that reads its row.
local function summaryRowOf(store, held)
    local kept = type(held) == "table" and views.records[held] or nil
    if kept ~= nil then
        local record = kept.record
        if kept.packed == held[3] and record.ordinal == held[1] and record.at == held[2]
            and store.chars[kept.charIdx] == record.character
            and (kept.nameIdx == nil or store.names[kept.nameIdx] == record.itemName) then
            return record
        end
    end
    local ordinal, at, kind, basis, character, itemName = decodeRow(store, held)
    if ordinal == nil then return nil end
    local itemId, flags = decoded[4], decoded[11]
    local sale, purchase, cost, mailed, gross, fee, net, returned =
        rowMoney(kind, decoded[7], decoded[8], decoded[9], decoded[10], flags)
    local record = {
        ordinal = ordinal,
        at = at,
        kind = kind,
        basis = basis,
        flags = flags,
        buyer = hasFlag(flags, LEDGER_FLAG_BUYER),
        character = character,
        itemId = itemId,
        itemName = itemName,
        itemKey = itemKeyOf(itemName, itemId),
        qty = decoded[6],
        outputQty = LEDGER_OUTPUT_QTY_KINDS[kind] and decoded[13] or nil,
        gross = gross, fee = fee, net = net,
        sale = sale, purchase = purchase, cost = cost, mailed = mailed,
        returned = returned,
        signedNet = sale - purchase - cost - mailed,
    }
    views.records[held] = { record = record, packed = held[3], charIdx = decoded[3],
        nameIdx = decoded[5] }
    return record
end

--- The trailing thirty-day net array, dense, or nil when no row falls inside it. A day with
--- no transaction is a NET OF ZERO, an observation (unlike the gold series' gaps); a net of
--- exactly -1 copper collides with the renderer's sentinel and draws no column. Days are
--- the player's LOCAL day through GoldSeries' BBB.LocalDayIndex (read at call time), so the
--- two graphs agree; `labelUtc` is false where it fell back to the UTC day.
---
--- The client's offset is read once per UTC hour a row falls in (BBB.LocalBlockIndex of
--- one second is the instant plus its offset), not once per row: a day's offset steps
--- only at a daylight change, on a UTC hour everywhere but a half-hour zone, whose step
--- falls hours from its midnight and so moves no row's day.
local function dailyNetSeries(rows, anchor)
    if type(anchor) ~= "number" or anchor ~= anchor or anchor <= 0 then return nil end
    local localDayOf, blockOf = BBB.LocalDayIndex, BBB.LocalBlockIndex
    local labelUtc = type(localDayOf) == "function"
    local offsets = {}
    local function dayOf(at)
        if labelUtc then
            if type(blockOf) == "function" then
                local whole = math.floor(at)
                local hour = math.floor(whole / 3600)
                local offset = offsets[hour]
                if offset == nil then
                    local ok, shifted = pcall(blockOf, whole, 1)
                    offset = ok and type(shifted) == "number" and shifted - whole or false
                    offsets[hour] = offset
                end
                if offset then return math.floor((at + offset) / DAY_SECONDS) end
            end
            local ok, index = pcall(localDayOf, at)
            if ok and type(index) == "number" then return index end
        end
        return math.floor(at / DAY_SECONDS)
    end
    local last = dayOf(anchor)
    local first = last - (LEDGER_DAILY_SERIES_DAYS - 1)
    local byDay = {}
    for i = 1, #rows do
        local row = rows[i]
        local utcDay = math.floor(row.at / DAY_SECONDS)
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
        seconds = DAY_SECONDS, labelUtc = labelUtc,
    }
end

--- The instant the daily window ends at: the server clock, else the newest admitted row.
local function dailyAnchor(self, newestAt)
    -- The admission chokepoint's guarded reader.
    return addonClock(self) or newestAt
end

--- Integer-copper sums over a filtered set, plus the daily net series and the per-item
--- rollup. `filter` honours `kind`, `character` and `since`, never `limit`: a total over a
--- truncated set is a wrong number. Everything returned is this call's own copy except
--- the records in `rows`, which are the resident ones every call shares: read, never write.
function BBB:LedgerSummary(filter)
    if type(filter) ~= "table" then filter = nil end
    local kind = filter and filter.kind or nil
    local character = filter and filter.character or nil
    local since = filter and tonumber(filter.since) or nil

    local out = {
        rows = {}, storedRows = 0,
        sales = 0, purchases = 0, fees = 0, mailed = 0, net = 0, depositsBack = 0,
        classes = {}, items = {}, itemsByKey = {}, characters = {},
    }
    local itemOrder, charNet, charOrder = {}, {}, {}
    local newestAt = nil

    local function take(from, held)
        local row = summaryRowOf(from, held)
        if row then
            out.storedRows = out.storedRows + 1
            if row.sale > 0 then out.classes.sales = true end
            if row.purchase > 0 or (row.kind == RC.KIND and row.buyer) then
                out.classes.purchases = true
            end
            if row.fee > 0 or row.returned > 0 then out.classes.fees = true end
            if row.mailed > 0 then out.classes.mailed = true end
            if (kind == nil or row.kind == kind)
                and (character == nil or row.character == character)
                and (since == nil or row.at >= since) then
                out.rows[#out.rows + 1] = row
                out.sales = out.sales + row.sale
                out.purchases = out.purchases + row.purchase
                -- The summary's fee is net of any deposit returned, so a post and its
                -- cancel leave only what the cancel cost; `depositsBack` is what it
                -- netted, so a surface can say why the fees differ from their rows.
                out.fees = out.fees + row.cost
                out.depositsBack = out.depositsBack + row.returned
                out.mailed = out.mailed + row.mailed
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
                        -- The average is the auction price alone: a vendor's price
                        -- folded in would read as what the item sells for at auction.
                        if row.kind == "sale_invoice_observed" then
                            item.saleQty = item.saleQty + qty
                            item.saleGross = item.saleGross + row.sale
                        elseif row.kind ~= RC.KIND then
                            item.vendorSold = true
                        end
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

    -- Every row this file holds, eras in order (standalone history, the previous era, this
    -- one), each read through the store that interns its names; the local history is read
    -- after its age window.
    local localHeld = readLocal(self, false)
    if localHeld then
        for i = 1, #localHeld.rows do take(localHeld, localHeld.rows[i]) end
    end
    local store = readableStore(self)
    if store then
        local prior = priorList(store)
        if prior then
            for i = 1, #prior do take(store, prior[i]) end
        end
        for i = 1, #store.rows do take(store, store.rows[i]) end
    end
    -- The recovered rows still waiting for a helper that reads them.
    local waiting = RC.peek()
    if waiting then
        for i = 1, #waiting.rows do take(waiting, waiting.rows[i]) end
    end
    if out.storedRows == 0 then return out end
    out.net = out.sales - out.purchases - out.fees - out.mailed

    for i = 1, #itemOrder do
        local item = itemOrder[i]
        -- The player's own average auction sale price for the item — their own
        -- transactions, never a market figure. Absent rather than zero where
        -- nothing sold at auction (`vendorSold` says whether a vendor bought any):
        -- an average of no sales is not an average.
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

-- What the item-flow record says left this character's bags with no money (assigned with that
-- store's helpers, below).
local flowLeaves

-- The most purchases the press record names; the SavedVariables budget reads it off this
-- declaration. Every row both ledger stores can hold.
local MAX_LEDGER_PRESS_TAGS = 2000

-- ── Profit: the cost basis by period, and where each sale's units came from ─
--
-- `BBB:LedgerCostBasis` and `BBB:LedgerProfit` walk the same rows through one function
-- (`PF.walk`), so a period's profit is the cost basis's own matching. The press record names
-- which of the addon's presses bought each purchase row; the row itself cannot say, since the
-- desktop app's reader holds it to its cells.
-- The presses a purchase row may name, by their code in the press record.
PF.PRESSES = { "shopping", "watch", "watch_deals", "market_deals" }
PF.KEY = "ledgerPress"
PF.SHAPE = 1
-- Where a unit came from. The first group carries a cost (the running average); a split's
-- leftover unit goes to the first origin in this order on a tie. The second carries none.
PF.COSTED = { "shopping", "watch", "watch_deals", "market_deals", "house", "frame", "vendor" }
PF.FREE = { "crafted", "looted", "mailed", "unpriced" }
-- The periods a profit is read over: how many periods back, and which length.
PF.PERIODS = {
    week = { 0, "week" }, lastweek = { 1, "week" },
    month = { 0, "month" }, lastmonth = { 1, "month" },
}
PF.parsed = {}
PF.PRESS_CODE = {}
for code, press in ipairs(PF.PRESSES) do PF.PRESS_CODE[press] = code end

-- The press record, `{ v, rows = "<at>:<ordinal>:<code>;..." }`, oldest first: one entry for
-- each purchase row a press of the addon booked, named by the row's stamp and ordinal (the two
-- stores and each era count ordinals from 1; with the stamp they name one row). The desktop app
-- reads none of it; a record of another shape is read as none and never written over.
function PF.record(create)
    local db = characterDb(create)
    if type(db) ~= "table" then return nil end
    local held = db[PF.KEY]
    if held == nil and create then
        held = { v = PF.SHAPE, rows = "" }
        db[PF.KEY] = held
    end
    if type(held) ~= "table" or held.v ~= PF.SHAPE or type(held.rows) ~= "string" then
        return nil
    end
    return held
end

-- The record's entries, parsed once per string: `map` (stamp:ordinal to press) and `list`
-- (each well-formed entry's text, oldest first). A malformed entry is skipped.
function PF.entries(held)
    local text = held and held.rows or ""
    local memo = PF.parsed
    if memo.text == text and memo.map ~= nil then return memo end
    local map, list = {}, {}
    for entry in text:gmatch("[^;]+") do
        local at, ordinal, code = entry:match("^(%d+):(%d+):(%d+)$")
        at, ordinal, code = tonumber(at), tonumber(ordinal), tonumber(code)
        local press = code and PF.PRESSES[code]
        if press and validSafeInteger(at) and validSafeInteger(ordinal) then
            map[at .. ":" .. ordinal] = press
            list[#list + 1] = entry
        end
    end
    memo.text, memo.map, memo.list = text, map, list
    return memo
end

-- Name the press that bought the row admitted at `at` with `ordinal`; past the cap the oldest
-- entry leaves. Answers whether it was written.
function PF.tag(at, ordinal, press)
    local code = PF.PRESS_CODE[press]
    if code == nil or not validSafeInteger(at) or not validSafeInteger(ordinal) then
        return false
    end
    local held = PF.record(true)
    if held == nil then return false end
    local list = {}
    local kept = PF.entries(held).list
    for i = 1, #kept do list[i] = kept[i] end
    list[#list + 1] = ("%.0f:%.0f:%d"):format(at, ordinal, code)
    local from = #list > MAX_LEDGER_PRESS_TAGS and #list - MAX_LEDGER_PRESS_TAGS + 1 or 1
    held.rows = table.concat(list, ";", from)
    return true
end

-- Where a purchase row's units came from: the press the record names, the auction house for a
-- press the record does not name, the game's own window (or another addon) for a buyer's
-- invoice no press of the addon booked, a merchant for a vendor's.
function PF.boughtVia(map, row)
    if row.kind == "vendor_purchase_observed" then return "vendor" end
    if row.kind == "purchase_observed" then
        return map[row.at .. ":" .. row.ordinal] or "house"
    end
    return "frame"
end

-- Take `n` of `total` units out of `tally` (origin to units, summing to `total`) in
-- proportion: whole units, the leftover by largest remainder, a tie to the earlier origin in
-- `order`. Answers what it took, origin to units.
function PF.take(tally, total, n, order)
    local taken = {}
    if n <= 0 or total <= 0 then return taken end
    if n > total then n = total end
    local given, rests = 0, {}
    for i = 1, #order do
        local origin = order[i]
        local units = tally[origin] or 0
        if units > 0 then
            local share = math.floor(units * n / total)
            taken[origin] = share
            given = given + share
            rests[#rests + 1] = { origin = origin, rest = units * n - share * total, i = i }
        end
    end
    table.sort(rests, function(a, b)
        if a.rest ~= b.rest then return a.rest > b.rest end
        return a.i < b.i
    end)
    for k = 1, n - given do
        local origin = rests[k].origin
        taken[origin] = taken[origin] + 1
    end
    for origin, units in pairs(taken) do
        tally[origin] = tally[origin] - units
        if units == 0 then taken[origin] = nil end
    end
    return taken
end

--- Each item this character's rows trade, by the average-cost method over every row the file
--- holds, never ranged, in time order: a purchase adds its units at its price; units that left
--- by a recorded way take the running average with them, which the units left keep. A sale
--- books what it brought after the house's cut less their cost; a removal the item-flow record
--- holds (salvaged, opened, handed in, destroyed, mailed or traded away) and a mail the Ledger
--- sent with one item in it book nothing. Units past those on record book nothing. A purchase
--- with no price (one rebuilt from the mail history) adds no units, so what it bought stays
--- without a cost. Reads no price. `since`, where given, also counts each item's units bought
--- after it. `{ items = { [itemId] = { itemId, itemName, units, cost, bought, boughtSince, left,
--- auction, realised, sales, unmatched } }, realised, sales, unmatched }` in integer copper,
--- `auction` true where a row bought the item at the auction house; nil where no store reads.
--- A row with no item id takes the id another row of its item carries, and none where two ids
--- share its name (Retail's quality tiers); a craft's name is the recipe's.
function BBB:LedgerCostBasis(since)
    return (PF.walk(self, since, false))
end

-- The cost basis's walk. `deep` also follows where units came from: each purchase's units by
-- the press or place that bought them in the running average, and beside it the units on record
-- with no cost (crafted, looted, mailed in, bought with no price). A sale takes its matched units
-- from the first in proportion and the rest from the second, any still past them from no
-- record; a removal takes from the two the same way. Answers the cost basis and, when deep,
-- `{ sales, leaves, rows }`: each sale's record, each removal, and the rows walked.
function PF.walk(self, since, deep)
    local summary = self:LedgerSummary()
    if type(summary) ~= "table" then return nil end
    local rows, live = summary.rows, BBB.KeptOwner()
    local idOf, events, mailed = {}, {}, {}
    for i = 1, #rows do
        local row = rows[i]
        if row.itemId ~= nil and row.itemKey ~= nil and row.kind ~= "craft_observed" then
            local held = idOf[row.itemKey]
            if held == nil then
                idOf[row.itemKey] = row.itemId
            elseif held ~= row.itemId then
                idOf[row.itemKey] = false
            end
        end
        -- Another character's rows in this file (a copied folder) are not this one's stock.
        if live == nil or BBB.KeptStanding(row.character, live) == "mine" then
            events[#events + 1] = { at = row.at, seq = i, row = row }
        end
    end
    for i = 1, #events do
        local row = events[i].row
        local id = row.itemId or (row.itemKey ~= nil and idOf[row.itemKey]) or nil
        if row.kind == "mail_sent_observed" and id ~= nil then
            mailed[#mailed + 1] = { id = id, at = row.at }
        end
    end
    -- The item-flow record notes, stack by stack, a mail the Ledger's own row counts whole.
    local function sentByLedger(record)
        if record.via ~= "mail" then return false end
        for i = 1, #mailed do
            if mailed[i].id == record.itemId and math.abs(mailed[i].at - record.at) <= 30 then
                return true
            end
        end
        return false
    end
    local flow = flowLeaves(self, live) or {}
    for i = 1, #flow do
        if not sentByLedger(flow[i]) then
            events[#events + 1] = { at = flow[i].at, seq = #rows + i, flow = flow[i] }
        end
    end
    local ins = deep and PF.inflows(self, live) or {}
    for i = 1, #ins do
        events[#events + 1] = { at = ins[i].at, seq = #rows + #flow + i, inflow = ins[i] }
    end
    table.sort(events, function(a, b)
        if a.at ~= b.at then return a.at < b.at end
        return a.seq < b.seq
    end)
    local out = { items = {}, realised = 0, sales = 0, unmatched = 0 }
    -- `qty` leaving `item` at its running average: the units and their cost that left.
    local function leave(item, qty)
        local matched = qty < item.units and qty or item.units
        if matched <= 0 then return 0, 0 end
        local cost = item.cost
        if matched < item.units then cost = math.floor(item.cost * matched / item.units + 0.5) end
        item.units, item.cost = item.units - matched, item.cost - cost
        return matched, cost
    end
    -- Deep only: each item's units by origin, those with a cost (`costed`, summing to the
    -- item's units) and those without (`free`, summing to `freeUnits`).
    local pools, trail = {}, deep and { sales = {}, leaves = {}, rows = rows } or nil
    local map = deep and PF.entries(PF.record(false)).map or nil
    local function pool(id)
        local held = pools[id]
        if held == nil then
            held = { costed = {}, free = {}, freeUnits = 0 }
            pools[id] = held
        end
        return held
    end
    -- `n` units with no cost on record out of `id`'s, into `from`; answers how many it held.
    local function takeFree(id, n, from)
        local held = pool(id)
        if n > held.freeUnits then n = held.freeUnits end
        for origin, units in pairs(PF.take(held.free, held.freeUnits, n, PF.FREE)) do
            from[origin] = (from[origin] or 0) + units
        end
        held.freeUnits = held.freeUnits - n
        return n
    end
    for p = 1, #events do
        local event = events[p]
        local row = event.row
        local id, qty
        if event.inflow ~= nil then
            id, qty = event.inflow.itemId, event.inflow.qty
        elseif row == nil then
            id, qty = event.flow.itemId, event.flow.qty
        else
            id = row.itemId or (row.itemKey ~= nil and idOf[row.itemKey]) or nil
            qty = tonumber(row.qty) or 0
        end
        if event.inflow ~= nil then
            local held = pool(id)
            local origin = event.inflow.origin
            held.free[origin] = (held.free[origin] or 0) + qty
            held.freeUnits = held.freeUnits + qty
        elseif row == nil or row.kind == "mail_sent_observed" then
            local item = id ~= nil and out.items[id] or nil
            local took = 0
            if item ~= nil and qty > 0 then
                local before = item.units
                took = leave(item, qty)
                item.left = item.left + took
                if deep then PF.take(pool(id).costed, before, took, PF.COSTED) end
            end
            if deep and id ~= nil and qty > 0 then
                took = took + takeFree(id, qty - took, {})
                trail.leaves[#trail.leaves + 1] = { at = event.at, itemId = id, qty = qty,
                    known = took }
            end
        elseif deep and row.kind == "craft_observed" then
            -- What a craft made, by the item it made; the recipe's name is never an item's.
            local made = tonumber(row.outputQty) or 0
            if row.itemId ~= nil and made > 0 then
                local held = pool(row.itemId)
                held.free.crafted = (held.free.crafted or 0) + made
                held.freeUnits = held.freeUnits + made
            end
        else
            local bought = row.purchase > 0
            local unpriced = row.buyer and not bought
                and (row.kind == "sale_invoice_observed" or row.kind == RC.KIND)
            if id ~= nil and qty > 0 and (bought or unpriced or row.sale > 0) then
                local item = out.items[id]
                if item == nil then
                    item = { itemId = id, units = 0, cost = 0, bought = 0, boughtSince = 0,
                        left = 0, realised = 0, sales = 0, unmatched = 0 }
                    out.items[id] = item
                end
                item.itemName = item.itemName or row.itemName
                if bought or unpriced then
                    if bought then
                        item.units = item.units + qty
                        item.cost = item.cost + row.purchase
                        item.bought = item.bought + qty
                        if since ~= nil and row.at > since then
                            item.boughtSince = item.boughtSince + qty
                        end
                        if deep then
                            local costed = pool(id).costed
                            local origin = PF.boughtVia(map, row)
                            costed[origin] = (costed[origin] or 0) + qty
                        end
                    elseif deep then
                        local held = pool(id)
                        held.free.unpriced = (held.free.unpriced or 0) + qty
                        held.freeUnits = held.freeUnits + qty
                    end
                    if row.kind ~= "vendor_purchase_observed" then item.auction = true end
                else
                    -- The deposit a sale's mail brings back was the post's, so it is left out.
                    local brought = row.sale
                    if row.kind == "sale_invoice_observed" then brought = brought - row.fee end
                    local proceeds, before = brought, item.units
                    local matched, cost = leave(item, qty)
                    if matched > 0 then
                        if matched < qty then brought = math.floor(brought * matched / qty + 0.5) end
                        item.realised = item.realised + brought - cost
                        item.sales = item.sales + 1
                        out.realised = out.realised + brought - cost
                        out.sales = out.sales + 1
                    end
                    if matched < qty then
                        item.unmatched = item.unmatched + qty - matched
                        out.unmatched = out.unmatched + qty - matched
                    end
                    if deep then
                        local from = PF.take(pool(id).costed, before, matched, PF.COSTED)
                        local rest = qty - matched - takeFree(id, qty - matched, from)
                        if rest > 0 then from.none = rest end
                        trail.sales[#trail.sales + 1] = { at = row.at, itemId = id,
                            itemName = item.itemName, qty = qty, matched = matched, cost = cost,
                            brought = matched > 0 and brought or 0, proceeds = proceeds,
                            vendor = row.kind == "vendor_sale_observed", from = from }
                    end
                end
            elseif deep and id == nil and qty > 0 and row.sale > 0 then
                -- A sale whose name two ids share: its proceeds, no cost and no record.
                local proceeds = row.sale
                if row.kind == "sale_invoice_observed" then proceeds = proceeds - row.fee end
                trail.sales[#trail.sales + 1] = { at = row.at, itemName = row.itemName, qty = qty,
                    matched = 0, cost = 0, brought = 0, proceeds = proceeds,
                    vendor = row.kind == "vendor_sale_observed", from = { none = qty } }
            end
        end
    end
    return out, trail
end

-- The rows the helper may read: above the watermark and the capture floor, under an active
-- grant (BBB._introspect.LedgerDrainSet). A VIEW mirroring the helper's own drain gates,
-- never a watermark advance.
BBB._seams.LedgerDrainSet = function()
    local out = {}
    if not syncAllowed(BBB) then return out end
    local store, isLocal = peekStore(BBB)
    -- Standalone mode's store is never drained, whatever a policy says: the helper's
    -- reader never selects it (see "Standalone mode").
    if not store or isLocal then return out end
    local watermark = tonumber(store.uploadedThru) or 0
    local floor = captureFloor(BBB)
    for i = 1, #store.rows do
        local record = unpackRow(store, store.rows[i], floor)
        if record and record.ordinal > watermark and record.at > floor then
            out[#out + 1] = record
        end
    end
    return out
end

-- The store's own state for the Ledger footer, /bbb tasks and the suite: counts and
-- switches only. The one read that runs `maintain`, so a floor advance reconciles on the
-- first touch; it never creates the store. With no generation in force (`localOnly`) it
-- describes the local store (`localRefused`: refused sales waiting plus rows lost for good);
-- otherwise the generation store, with `localRows` counting the local history. `standalone`
-- is Bridge.lua's BBB:IsStandalone: no desktop app has ever written this install.
function BBB:LedgerState()
    local store, isLocal = peekStore(self)
    if store and not isLocal then maintain(self, store) end
    local isStandalone = standalone(self)
    local localOnly = isStandalone or not self:CollectionGeneration()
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
    -- The local store in use counts its own rows against its own cap; what it reads beside
    -- them is history.
    local rows, keyed, seen = localOnly and localRows or prior, 0, 0
    local uploadedThru, overflowSent, overflowLost, overflowAt = 0, 0, 0, nil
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
        if validSafeInteger(store.overflowAt) then overflowAt = store.overflowAt end
    end
    return {
        rows = rows,
        priorRows = prior,
        keyed = keyed,
        seen = seen,
        uploadedThru = uploadedThru,
        overflowSent = overflowSent,
        overflowLost = overflowLost,
        overflowAt = overflowAt,
        unkeyable = tonumber(self.ledgerUnkeyableObservations) or 0,
        capacity = localOnly and localCap() or queueCap(),
        seenCapacity = seenCap(),
        retainDays = BBB.StoredBound(BBB.LEDGER_RETAIN_DAYS, 90),
        enabled = laneEnabled(),
        consent = syncAllowed(self),
        captureFloor = captureFloor(self),
        standalone = isStandalone,
        localOnly = localOnly,
        localRows = localRows,
        localCapacity = localCap(),
        localRefused = localRefused,
        -- The local store in use, at or past its warning share: the one answer the Ledger's
        -- banner and the Dashboard's ledger line both read.
        localNearFull = localOnly
            and localRows >= math.ceil(localCap() * LOCAL_WARN_SHARE) or false,
        -- Recovered rows waiting for a helper that reads them (RC.wait).
        recoveredWaiting = RC.peek() and #RC.peek().rows or 0,
    }
end

--- The views' change mark: a number that moves whenever BBB:LedgerSummary or
--- BBB:LedgerState may answer differently than at the last call. Writes move it as they
--- land; this read runs the two reads' own upkeep first (an age-window prune, a stamp, a
--- floor), then moves it where the stores' scope moved (the lane's switch, a generation,
--- standalone mode, a replaced file) or a policy or cap LedgerState reports did (the lane's
--- consent and floor, the three caps, the retention days). A view holding a paint repaints
--- only when it moved.
function BBB:LedgerRevision()
    local store, isLocal = peekStore(self)
    if store and not isLocal then maintain(self, store) end
    local held = readLocal(self, false)
    local readable, current = readableStore(self)
    local prior = readable and priorList(readable) or nil
    local lane, generation, alone = laneEnabled(), self:CollectionGeneration(), standalone(self)
    local localRows = held and held.rows or nil
    local rows = readable and readable.rows or nil
    local mark = views
    local consent, floor = syncAllowed(self), captureFloor(self)
    local queue, kept, seen = queueCap(), localCap(), seenCap()
    local retain = BBB.StoredBound(BBB.LEDGER_RETAIN_DAYS, 90)
    if mark.consent ~= consent or mark.floor ~= floor or mark.queue ~= queue
        or mark.kept ~= kept or mark.seen ~= seen or mark.retain ~= retain then
        mark.consent, mark.floor, mark.queue = consent, floor, queue
        mark.kept, mark.seen, mark.retain = kept, seen, retain
        mark.n = mark.n + 1
    end
    if mark.lane ~= lane or mark.generation ~= generation or mark.alone ~= alone
        or mark.held ~= held or mark.localRows ~= localRows
        or mark.localCount ~= (localRows and #localRows or -1)
        or mark.readable ~= readable or mark.current ~= current or mark.rows ~= rows
        or mark.rowCount ~= (rows and #rows or -1) or mark.prior ~= prior
        or mark.priorCount ~= (prior and #prior or -1) then
        mark.lane, mark.generation, mark.alone = lane, generation, alone
        mark.held, mark.localRows = held, localRows
        mark.localCount = localRows and #localRows or -1
        mark.readable, mark.current, mark.rows = readable, current, rows
        mark.rowCount, mark.prior, mark.priorCount = rows and #rows or -1, prior,
            prior and #prior or -1
        mark.n = mark.n + 1
    end
    return mark.n
end

--- Where a new ledger row lands now: "generation" (drained by the helper), "local" (no
--- generation in force), or nil (recording off). The Dashboard reads it.
function BBB:LedgerDestination()
    if not laneEnabled() then return nil end
    if self:CollectionGeneration() then return "generation" end
    return "local"
end

-- ── Standalone mode's clear: the player's own press ─────────────────────────
--
-- The one way a player makes room in the LOCAL store before its rows age out, behind the
-- Ledger footer's two-press confirmation; never the addon's. The generation store's rows
-- leave only by acknowledgement and retention.

--- How many local rows LedgerLocalClear(before) would forget (recorded before `before`, or
--- all for nil), counted after the age window; an undatable row counts only in the full
--- clear.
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

--- Forget local rows recorded before `before` (or all for nil). Spends the lost-row count,
--- gives up names only those rows used, and keeps the seen-set and the refused set, so an
--- unread invoice is not booked again. Answers true and how many, or false.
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
            RC.removed(store, row, validSafeInteger(ordinal) and store.keys[ordinal] or nil)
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
    views.n = views.n + 1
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

-- ── Item flow: where an item came from and where it went ────────────────────
--
-- A SIBLING store, `BootyBayBrokerCharDB.itemFlow`, with its own identity, ordinals,
-- watermark, cap and eviction: an older helper skips the table whole, and no item row can
-- evict a money row. Unlike the money store it is written only while the helper has the
-- `item_history` lane granted and reads ledger schema 2 (BBB:ItemFlowArmed), and a row
-- leaves as soon as it is acknowledged or falls at or below the lane's capture floor:
-- nothing in game reads these rows, so the file keeps only what is still to be sent.
--
-- A row is `{ ordinal, at, "<twelve cells>" }`, three constant slots like a money row:
-- kind, basis, character, item, name, quantity, sub-code (the loot source, the hand-off
-- channel or the removal reason), the source's or quest's id, the counterparty kind, the
-- copper, and a merged loot row's count and last stamp. Cells 1 to 6 keep the money row's
-- prefix, so the name compactor reads both. An empty cell is absent.

if BBB.ITEM_FLOW_ENABLED == nil then BBB.ITEM_FLOW_ENABLED = true end

-- The shipped cap; the structural ceiling below bounds any override.
BBB.ITEM_FLOW_QUEUE_MAX = BBB.ITEM_FLOW_QUEUE_MAX or 1500

local MAX_ITEM_FLOW_ROWS = 2000

-- ON-DISK CODES, declared rather than derived for LEDGER_KIND_CODES' reason; the helper's
-- savedvars/character_db/ledger.rs holds the same tables. Codes 1 to 8 belong to the money
-- store and are never reused here.
local IF = {
    KEY = "itemFlow",
    KIND_CODES = {
        loot_observed = 9,
        item_received_observed = 10,
        item_given_observed = 11,
        item_removed_observed = 12,
    },
    -- Cell 7's vocabulary per kind.
    SUBS = {
        loot_observed = {
            creature = 1, object = 2, item = 3, fishing = 4, quest = 5, unknown = 6,
            salvage = 7,
        },
        item_received_observed = { mail = 1, trade = 2 },
        item_given_observed = { mail = 1, trade = 2 },
        item_removed_observed = {
            destroy = 1, quest = 2, disenchant = 3, mill = 4, prospect = 5, open = 6,
            other = 7,
        },
    },
    COUNTERPARTY_CODES = { own_character = 1, player = 2, npc = 3, unknown = 4 },
    BASIS = { client_event = true, bag_diff = true },
    -- The loot sources a game id and a name can describe; fishing and unknown carry neither.
    NAMED_SOURCES = { creature = true, object = true, item = true, quest = true, salvage = true },
    CELLS = 12,
    MAX_ITEM_FLOW_NAMES = 256,
    MAX_QTY = 1000000,
    MAX_LOOT_COUNT = 100000,
    -- How long one source's loot of one item keeps folding into the same row.
    MERGE_SECONDS = 3600,
    -- This Lua state's open loot rows by merge key, and the store they belong to. Rows on
    -- disk at load are frozen: SavedVariables flush only at a reload, logout or quit, so
    -- the helper never reads a row before its last merge.
    merges = {},
    mergeStore = nil,
}

IF.KIND_BY_CODE = {}
for kind, code in pairs(IF.KIND_CODES) do IF.KIND_BY_CODE[code] = kind end
IF.SUB_BY_CODE = {}
for kind, codes in pairs(IF.SUBS) do
    local byCode = {}
    for word, code in pairs(codes) do byCode[code] = word end
    IF.SUB_BY_CODE[kind] = byCode
end
IF.COUNTERPARTY_BY_CODE = {}
for word, code in pairs(IF.COUNTERPARTY_CODES) do IF.COUNTERPARTY_BY_CODE[code] = word end

function IF.cap()
    local cap = BBB.StoredBound(BBB.ITEM_FLOW_QUEUE_MAX, 1500)
    if cap > MAX_ITEM_FLOW_ROWS then cap = MAX_ITEM_FLOW_ROWS end
    if cap < 1 then cap = 1 end
    return cap
end

-- Any row leaving the store takes the open merges with it, so a merge never writes into a
-- row that is no longer there.
function IF.forget(store)
    IF.merges = {}
    IF.mergeStore = store
end

-- The `item_history` lane's capture floor from the validated APP_INFO policy, read like
-- captureFloor: 0 for an absent accessor or an out-of-contract value.
function IF.floor(self)
    if type(self.ItemHistoryCaptureFloor) ~= "function" then return 0 end
    local ok, floor = pcall(self.ItemHistoryCaptureFloor, self)
    if not ok or type(floor) ~= "number" or floor < 0 or floor ~= math.floor(floor) then
        return 0
    end
    return floor
end

-- The writable store, created on first use. A generation change DROPS the rows rather
-- than carrying them as a previous era: no view reads them and a past era never drains.
-- `nextOrdinal` and `rows` corrupt fail closed, as in ledgerStore; the rest heals.
function IF.store(self)
    if not laneEnabled() then return nil end
    local generation = self:CollectionGeneration()
    if not generation then return nil end
    local db = characterDb(true)
    local store = db[IF.KEY]
    if type(store) ~= "table" then
        store = {}
        db[IF.KEY] = store
    end
    if store.generation ~= generation then
        if type(store.rows) == "table" and type(store.chars) == "table"
            and type(store.names) == "table" then
            IF.keep(store, store.rows)
        end
        store.generation = generation
        store.nextOrdinal = 1
        store.uploadedThru = 0
        store.overflowSent = 0
        store.overflowLost = 0
        store.rows = {}
        store.chars = {}
        store.names = {}
        store.market = nil
        store.storeRef = nil
        store.legacyUploadedThru = nil
        IF.forget(store)
    end
    if not validSafeInteger(store.nextOrdinal) then return nil end
    if type(store.rows) ~= "table" then return nil end
    if type(store.chars) ~= "table" then store.chars = {} end
    if type(store.names) ~= "table" then store.names = {} end
    healCounter(store, "uploadedThru")
    healCounter(store, "overflowSent")
    healCounter(store, "overflowLost")
    refreshMarket(self, store)
    return store
end

-- The store for a read, scoped to the current generation, or nil.
function IF.peek(self)
    if not laneEnabled() then return nil end
    local generation = self:CollectionGeneration()
    if not generation then return nil end
    local db = characterDb()
    local store = db and db[IF.KEY]
    if type(store) ~= "table" or store.generation ~= generation then return nil end
    if type(store.rows) ~= "table" or type(store.chars) ~= "table"
        or type(store.names) ~= "table" then
        return nil
    end
    return store
end

-- ReleaseRulesetLedgerBinding's twin for this store, whose rows ship under its own market.
function BBB:ReleaseRulesetItemFlowBinding()
    if type(self.ForeverRulesetHardcore) ~= "function" or not self:ForeverRulesetHardcore() then
        return
    end
    local store = IF.peek(self)
    if not store then return end
    local held = store.market
    if type(held) == "table" and held.gameVersion == "forever" then store.market = nil end
end

-- Whether a row has nothing left to do here: the helper acknowledged it, or it was
-- captured at or below the capture floor and so will never drain.
function IF.spent(store, row, floor)
    if type(row) ~= "table" then return true end
    local ordinal, at = row[1], row[2]
    if not validSafeInteger(ordinal) or not validSafeInteger(at) then return true end
    return ordinal <= (tonumber(store.uploadedThru) or 0) or at <= floor
end

-- Identity, the acknowledgement and the prune, on every touch. The prune scans only when
-- the oldest row is spent, which is where an acknowledgement or a floor lands first.
function IF.maintain(self, store)
    ensureStoreIdentity(self, store)
    local stamp = storeStamp(self, store)
    if stamp then applyStamp(self, store, stamp) end
    local floor = IF.floor(self)
    if #store.rows == 0 or not IF.spent(store, store.rows[1], floor) then return end
    local kept, gone = {}, {}
    for i = 1, #store.rows do
        local row = store.rows[i]
        if IF.spent(store, row, floor) then gone[#gone + 1] = row else kept[#kept + 1] = row end
    end
    IF.keep(store, gone)
    rowsRemoved = rowsRemoved + (#store.rows - #kept)
    store.rows = kept
    IF.forget(store)
end

-- A row's kind code (its first cell), or 0 for a row no reader parses.
function IF.kindOf(row)
    local packed = type(row) == "table" and row[3] or nil
    return type(packed) == "string" and tonumber(packed:match("^(%d+),")) or 0
end

-- Where a full queue gives a row up: the oldest row of the kind with the most rows queued,
-- so a flood of one kind (another player's mail) spends its own rows before this
-- character's loot and removals; between kinds of equal count, the oldest row.
function IF.victim(rows)
    local counts, first = {}, {}
    for i = 1, #rows do
        local kind = IF.kindOf(rows[i])
        counts[kind] = (counts[kind] or 0) + 1
        if first[kind] == nil then first[kind] = i end
    end
    local best = nil
    for kind, count in pairs(counts) do
        if best == nil or count > counts[best]
            or (count == counts[best] and first[kind] < first[best]) then
            best = kind
        end
    end
    return best and first[best] or 1
end

-- Admit one row against the cap, evicting IF.victim's row (an unacknowledged one, since
-- acknowledged rows have already gone) and counting it lost; refused and counted past the
-- per-admission budget.
function IF.admit(store, row)
    local cap = IF.cap()
    local budget = MAX_LEDGER_EVICTIONS_PER_ADMISSION
    while #store.rows >= cap and budget > 0 do
        IF.keep(store, { table.remove(store.rows, IF.victim(store.rows)) })
        rowsRemoved = rowsRemoved + 1
        bumpCounter(store, "overflowLost")
        IF.forget(store)
        budget = budget - 1
    end
    if #store.rows >= cap then
        bumpCounter(store, "overflowLost")
        return false
    end
    store.rows[#store.rows + 1] = row
    return true
end

-- One kind's details as the row's cells, or nil when the shape is not one the wire
-- carries. A name the wire cannot carry is dropped by the caller, never the row.
function IF.cells(kind, d)
    if not validItemId(d.itemId) then return nil end
    if not validCount(d.qty, IF.MAX_QTY) or d.qty < 1 then return nil end
    local subs = IF.SUBS[kind]
    local cells = { itemId = d.itemId, qty = d.qty }
    if kind == "loot_observed" then
        local source = d.source
        if type(source) ~= "table" then return nil end
        cells.sub = subs[source.kind]
        if not cells.sub then return nil end
        if not IF.NAMED_SOURCES[source.kind] and (source.id ~= nil or source.name ~= nil) then
            return nil
        end
        if source.id ~= nil and not validItemId(source.id) then return nil end
        cells.refId, cells.name = source.id, source.name
        -- An object is named by its id alone: no producer can prove a free-text object
        -- name is not another player's.
        if source.kind == "object" then cells.name = nil end
    elseif kind == "item_removed_observed" then
        cells.sub = subs[d.reason]
        if not cells.sub then return nil end
        local quest = d.quest
        if quest ~= nil then
            if d.reason ~= "quest" or type(quest) ~= "table" then return nil end
            if quest.id ~= nil and not validItemId(quest.id) then return nil end
            cells.refId, cells.name = quest.id, quest.name
        end
    else
        cells.sub = subs[d.via]
        if not cells.sub then return nil end
        local received = kind == "item_received_observed"
        local who = received and d.from or d.to
        cells.counterparty = IF.COUNTERPARTY_CODES[who]
        if not cells.counterparty then return nil end
        -- An NPC takes an item only by vendor sale or quest turn-in, each a kind of its own.
        if not received and who == "npc" then return nil end
        local copper = d.proceedsCopper
        if received then copper = d.costCopper end
        if copper ~= nil then
            -- A move between the account's own characters carries no copper.
            if who == "own_character" or not validCopper(copper) then return nil end
            cells.copper = copper
        end
    end
    return cells
end

function IF.join(cells)
    local packed = {}
    for i = 1, IF.CELLS do packed[i] = token(cells[i]) end
    return table.concat(packed, ",")
end

-- The twelve cells of a packed string as numbers (nil where empty), or nil for a string
-- of any other width or with a cell no reader parses.
function IF.split(packed)
    if type(packed) ~= "string" then return nil end
    local cells, n = {}, 0
    for raw in (packed .. ","):gmatch("([^,]*),") do
        n = n + 1
        if n > IF.CELLS then return nil end
        if raw ~= "" then
            if not raw:find("^%d+$") then return nil end
            local value = tonumber(raw)
            if not validCopper(value) then return nil end
            cells[n] = value
        end
    end
    if n ~= IF.CELLS then return nil end
    return cells
end

-- One stored row decoded, or nil where any cell breaks the shape the helper's reader holds
-- it to: the same drop-never-repair rule.
function IF.decode(store, row)
    if type(row) ~= "table" then return nil end
    local ordinal, at = row[1], row[2]
    if not validSafeInteger(ordinal) or not validSafeInteger(at) then return nil end
    local c = IF.split(row[3])
    if not c then return nil end
    local kind = c[1] and IF.KIND_BY_CODE[c[1]]
    local basis = c[2] and LEDGER_BASIS_BY_CODE[c[2]]
    if not kind or not basis or not IF.BASIS[basis] then return nil end
    local character = c[3] and store.chars[c[3]]
    if type(character) ~= "string" then return nil end
    if not validItemId(c[4]) or c[6] == nil or c[6] < 1 or c[6] > IF.MAX_QTY then return nil end
    local sub = c[7] and IF.SUB_BY_CODE[kind][c[7]]
    if not sub then return nil end
    local name = nil
    if c[5] ~= nil then
        name = store.names[c[5]]
        if type(name) ~= "string" then return nil end
    end
    local record = {
        ordinal = ordinal, at = at, kind = kind, basis = basis, character = character,
        itemId = c[4], qty = c[6], name = name, refId = c[8],
        market = copyMarket(store.market),
        uploaded = ordinal <= (tonumber(store.uploadedThru) or 0),
    }
    local named = kind == "loot_observed" and IF.NAMED_SOURCES[sub]
        or (kind == "item_removed_observed" and sub == "quest")
    if not named and (c[5] ~= nil or c[8] ~= nil) then return nil end
    if c[8] ~= nil and not validItemId(c[8]) then return nil end
    local handoff = kind == "item_received_observed" or kind == "item_given_observed"
    if handoff then
        local who = c[9] and IF.COUNTERPARTY_BY_CODE[c[9]]
        if not who or (kind == "item_given_observed" and who == "npc") then return nil end
        if c[10] ~= nil and who == "own_character" then return nil end
        record.via, record.counterparty, record.copper = sub, who, c[10]
    elseif c[9] ~= nil or c[10] ~= nil then
        return nil
    end
    if kind == "loot_observed" then
        record.source = sub
        if (c[11] == nil) ~= (c[12] == nil) then return nil end
        if c[11] ~= nil then
            if c[11] < 2 or c[11] > IF.MAX_LOOT_COUNT then return nil end
            if c[12] < at or c[12] > at + 86400 then return nil end
        end
        record.lootCount, record.lastObservedAt = c[11], c[12]
    else
        if c[11] ~= nil or c[12] ~= nil then return nil end
        if kind == "item_removed_observed" then record.reason = sub end
    end
    return record
end

-- Fold a loot observation into this session's open row for the same source and item,
-- inside the merge window, or answer nil and the key a new row opens under. The row keeps
-- its ordinal, stamp and kind; its quantity, count and last stamp move.
function IF.merge(store, basis, cells, now)
    if IF.mergeStore ~= store then IF.forget(store) end
    local key = table.concat({
        basis, cells.itemId, cells.sub, cells.refId or "", cells.name or "",
    }, "\031")
    local row = IF.merges[key]
    if row == nil then return nil, key end
    local held = IF.split(row[3])
    local fresh = held ~= nil and validSafeInteger(row[2]) and now >= row[2]
        and now - row[2] <= IF.MERGE_SECONDS
        and row[1] > (tonumber(store.uploadedThru) or 0)
    local qty = held and held[6] and held[6] + cells.qty
    local count = held and (held[11] or 1) + 1
    if not fresh or not qty or qty > IF.MAX_QTY or count > IF.MAX_LOOT_COUNT then
        IF.merges[key] = nil
        return nil, key
    end
    held[6], held[11], held[12] = qty, count, now
    row[3] = IF.join(held)
    return true, key
end

-- The `item_history` grant from the validated APP_INFO policy; an absent accessor is a lane
-- nobody granted.
function IF.granted(self)
    if type(self.ItemHistorySyncAllowed) ~= "function" then return false end
    local ok, allowed = pcall(self.ItemHistorySyncAllowed, self)
    return ok and allowed == true
end

function IF.helperSchema(self)
    local value = guardedSelf(self, "HelperMaxLedgerSchema")
    if type(value) ~= "number" then return 1 end
    return value
end

--- Whether an item-flow producer may record now: the ledger and item-flow switches on, a
--- collection generation, the `item_history` lane granted, and a helper that reads ledger
--- schema 2. A standalone install and an older helper record nothing.
function BBB:ItemFlowArmed()
    return laneEnabled() and switchOn(BBB.ITEM_FLOW_ENABLED)
        and self:CollectionGeneration() ~= nil
        and IF.granted(self)
        and IF.helperSchema(self) >= 2
end

--- The item-flow chokepoint. `details` carries `basis`, `itemId` and `qty`, plus per kind:
--- loot `source = { kind, id?, name? }`; received `via`, `from`, `costCopper?`; given
--- `via`, `to`, `proceedsCopper?`; removed `reason`, `quest = { id?, name? }?`. Answers true
--- (and "merged" when a loot observation folded into an open row), or false and one of
--- `not_armed`, `unsupported_kind`, `invalid_basis`, `invalid_details`, `no_server_clock`,
--- `store_unreadable`, `no_market`, `overflow`. No name of another character is ever
--- passed here: the counterparty is a kind.
function BBB:RecordItemFlowObservation(kind, details)
    if not self:ItemFlowArmed() then return false, "not_armed" end
    local kindCode = IF.KIND_CODES[kind]
    if not kindCode then return false, "unsupported_kind" end
    if type(details) ~= "table" then return false, "invalid_details" end
    local basis = details.basis
    if not IF.BASIS[basis] then return false, "invalid_basis" end
    local cells = IF.cells(kind, details)
    if not cells then return false, "invalid_details" end
    if cells.name ~= nil and not wireText(cells.name, MAX_LEDGER_ITEM_NAME_UNITS) then
        cells.name = nil
    end
    local now = addonClock(self)
    if not now then return false, "no_server_clock" end
    now = math.floor(now)
    -- Named before the store: a generation reset keeps the removals only for a named character.
    local character = playerName()
    if not character then return false, "store_unreadable" end
    local store = IF.store(self)
    if not store then return false, "store_unreadable" end
    IF.maintain(self, store)
    -- A market the wire cannot name (a Hardcore Forever or CN character) would be held by
    -- the helper for good, so nothing is written.
    if type(store.market) ~= "table" then return false, "no_market" end

    local mergeKey = nil
    if kind == "loot_observed" then
        local merged
        merged, mergeKey = IF.merge(store, basis, cells, now)
        if merged then return true, "merged" end
    end
    local charIdx = intern(store.chars, character, MAX_LEDGER_CHARACTERS)
    if not charIdx then return false, "store_unreadable" end
    local nameIdx = nil
    if cells.name then
        nameIdx = intern(store.names, cells.name, IF.MAX_ITEM_FLOW_NAMES)
        if nameIdx == nil and compactNames(store) then
            nameIdx = intern(store.names, cells.name, IF.MAX_ITEM_FLOW_NAMES)
        end
    end
    local ordinal = store.nextOrdinal
    local row = { ordinal, now, IF.join({
        kindCode, LEDGER_BASIS_CODES[basis], charIdx, cells.itemId, nameIdx, cells.qty,
        cells.sub, cells.refId, cells.counterparty, cells.copper,
    }) }
    if not IF.admit(store, row) then return false, "overflow" end
    store.nextOrdinal = ordinal + 1
    if mergeKey then
        if IF.mergeStore ~= store then IF.forget(store) end
        IF.merges[mergeKey] = row
    end
    return true
end

-- ── The removals kept after their rows leave ────────────────────────────────
--
-- The cost basis replays every removal the item-flow record named, so one whose row leaves the
-- store (collected by the desktop app, at or below the capture floor, given up past the cap, or
-- dropped with its generation) is kept on Retail and WoW Forever in `ledgerLeft`,
-- `{ v, owner, rows = "<at>:<itemId>:<qty>:<via>;..." }`, oldest first, `via` 0 for a removal,
-- 1 for mail and 2 for trade given away; past MAX_LEDGER_LEFT_ROWS the oldest leaves. The
-- desktop app reads none of it; a record of another shape is read as none and never written
-- over.
local MAX_LEDGER_LEFT_ROWS = 2000
IF.LEFT_KEY = "ledgerLeft"
IF.LEFT_SHAPE = 1
IF.LEFT_VIA = { mail = 1, trade = 2 }
IF.LEFT_WORD = { "mail", "trade" }
IF.leftParsed = {}

function IF.leftShaped(held)
    return type(held) == "table" and held.v == IF.LEFT_SHAPE and type(held.rows) == "string"
end

-- The record, or nil. With `create`, made for the live character where there is none, and
-- taken over where it is another character's (a copied file), whose rows are never this one's.
function IF.left(create)
    if not laneEnabled() then return nil end
    local db = characterDb(create)
    if type(db) ~= "table" then return nil end
    local held = db[IF.LEFT_KEY]
    if create then
        local live = BBB.KeptOwner()
        if live == nil then return nil end
        if held == nil or (IF.leftShaped(held) and BBB.KeptStanding(held.owner, live) ~= "mine") then
            held = { v = IF.LEFT_SHAPE, owner = live, rows = "" }
            db[IF.LEFT_KEY] = held
        end
    end
    if not IF.leftShaped(held) then return nil end
    return held
end

-- The record's entries, parsed once per string: `list` (each well-formed entry's text) and
-- `records` (`{ at, itemId, qty, via }`), oldest first. A malformed entry is skipped.
function IF.leftEntries(held)
    local text = held.rows
    local memo = IF.leftParsed
    if memo.text == text and memo.list ~= nil then return memo end
    local list, records = {}, {}
    for entry in text:gmatch("[^;]+") do
        local at, itemId, qty, via = entry:match("^(%d+):(%d+):(%d+):(%d)$")
        at, itemId, qty, via = tonumber(at), tonumber(itemId), tonumber(qty), tonumber(via)
        if validSafeInteger(at) and validItemId(itemId) and validCount(qty, IF.MAX_QTY)
            and qty >= 1 and (via == 0 or IF.LEFT_WORD[via] ~= nil) then
            list[#list + 1] = entry
            records[#records + 1] = { at = at, itemId = itemId, qty = qty, via = IF.LEFT_WORD[via] }
        end
    end
    memo.text, memo.list, memo.records = text, list, records
    return memo
end

-- Keep the removals among `rows`, which are leaving `store`: this character's alone, on the
-- clients whose Holdings and Profit read them.
function IF.keep(store, rows)
    if BBB.FIRST_OPEN ~= true then return end
    local live = BBB.KeptOwner()
    if live == nil then return end
    local entries = {}
    for i = 1, #rows do
        local record = IF.decode(store, rows[i])
        if record ~= nil and (record.kind == "item_removed_observed"
            or record.kind == "item_given_observed")
            and BBB.KeptStanding(record.character, live) == "mine" then
            entries[#entries + 1] = ("%.0f:%.0f:%.0f:%d"):format(record.at, record.itemId,
                record.qty, IF.LEFT_VIA[record.via] or 0)
        end
    end
    if #entries == 0 then return end
    local held = IF.left(true)
    if held == nil then return end
    local list = {}
    local kept = IF.leftEntries(held).list
    for i = 1, #kept do list[i] = kept[i] end
    for i = 1, #entries do list[#list + 1] = entries[i] end
    local from = #list > MAX_LEDGER_LEFT_ROWS and #list - MAX_LEDGER_LEFT_ROWS + 1 or 1
    held.rows = table.concat(list, ";", from)
end

-- This character's item-flow rows that say units left its bags with no money: salvaged, opened,
-- handed in, destroyed, or given away by mail or trade; first those whose rows have left the
-- store, from the record kept of them.
flowLeaves = function(self, live)
    local out = {}
    local held = IF.left(false)
    if held ~= nil and (live == nil or BBB.KeptStanding(held.owner, live) == "mine") then
        for _, entry in ipairs(IF.leftEntries(held).records) do
            out[#out + 1] = { at = entry.at, itemId = entry.itemId, qty = entry.qty,
                via = entry.via }
        end
    end
    local store = IF.peek(self)
    for i = 1, store and #store.rows or 0 do
        local record = IF.decode(store, store.rows[i])
        if record ~= nil and (record.kind == "item_removed_observed"
            or record.kind == "item_given_observed")
            and (live == nil or BBB.KeptStanding(record.character, live) == "mine") then
            out[#out + 1] = record
        end
    end
    return out
end

-- How far a loot the session heard may stand from the item-flow row that holds the same loot.
PF.LOOT_SLACK = 60

-- Units this character took in with no cost on record, as `{ at, itemId, qty, origin }`: what
-- the item-flow record holds as looted (until the desktop app collects it) or, where that
-- record is not kept, this session's loot as the loot session heard it (ItemFlow.lua); and the
-- items of mail it opened from a player or the game, never an auction's mail, whose units a
-- purchase or a post already names. Where the record stopped being kept mid-session, a loot
-- both hold is counted once, at the session's own stamp: a row's units the session heard of
-- the item from the row's first stamp to its last (a merged row spans several loots) leave it.
PF.inflows = function(self, live)
    local out, rows = {}, {}
    local store = IF.peek(self)
    for i = 1, store and #store.rows or 0 do
        local record = IF.decode(store, store.rows[i])
        if record ~= nil and record.kind == "loot_observed"
            and (live == nil or BBB.KeptStanding(record.character, live) == "mine") then
            rows[#rows + 1] = { at = record.at, itemId = record.itemId, qty = record.qty,
                last = record.lastObservedAt or record.at }
        end
    end
    if not self:ItemFlowArmed() and type(self.ItemFlowSessionLoot) == "function" then
        local ok, loot = pcall(self.ItemFlowSessionLoot, self)
        for _, entry in ipairs(ok and type(loot) == "table" and loot or {}) do
            local left = entry.qty
            for _, row in ipairs(rows) do
                if left > 0 and row.qty > 0 and row.itemId == entry.itemId
                    and entry.at >= row.at - PF.LOOT_SLACK and entry.at <= row.last + PF.LOOT_SLACK then
                    local both = math.min(left, row.qty)
                    row.qty, left = row.qty - both, left - both
                end
            end
            out[#out + 1] = { at = entry.at, itemId = entry.itemId, qty = entry.qty,
                origin = "looted" }
        end
    end
    for _, row in ipairs(rows) do
        if row.qty > 0 then
            out[#out + 1] = { at = row.at, itemId = row.itemId, qty = row.qty, origin = "looted" }
        end
    end
    local okMail, letters = false, nil
    if type(self.MailHistoryRows) == "function" then
        okMail, letters = pcall(self.MailHistoryRows, self, { kind = "opened" })
    end
    for _, letter in ipairs(okMail and type(letters) == "table" and letters or {}) do
        if (letter.letterKind == "player" or letter.letterKind == "system")
            and validSafeInteger(letter.at) and type(letter.items) == "table" then
            for _, item in ipairs(letter.items) do
                if validItemId(item.itemId) and validCount(item.count, PG_INT4_MAX) and item.count > 0 then
                    out[#out + 1] = { at = letter.at, itemId = item.itemId, qty = item.count,
                        origin = "mailed" }
                end
            end
        end
    end
    return out
end

-- The player's local day of an instant (GoldSeries.lua's), else its UTC day.
function PF.day(at)
    if type(BBB.LocalDayIndex) == "function" then
        local ok, day = pcall(BBB.LocalDayIndex, at)
        if ok and type(day) == "number" then return day end
    end
    return math.floor(at / DAY_SECONDS)
end

-- A day index (days since 1970-01-01) as its year, month and day of the month: the proleptic
-- Gregorian calendar, by arithmetic alone.
function PF.civil(day)
    local z = day + 719468
    local era = math.floor(z / 146097)
    local doe = z - era * 146097
    local yoe = math.floor((doe - math.floor(doe / 1460) + math.floor(doe / 36524)
        - math.floor(doe / 146096)) / 365)
    local doy = doe - (365 * yoe + math.floor(yoe / 4) - math.floor(yoe / 100))
    local mp = math.floor((5 * doy + 2) / 153)
    local d = doy - math.floor((153 * mp + 2) / 5) + 1
    local m = mp < 10 and mp + 3 or mp - 9
    local y = yoe + era * 400
    if m <= 2 then y = y + 1 end
    return y, m, d
end

function PF.monthDays(y, m)
    if m == 2 then
        local leap = (y % 4 == 0 and y % 100 ~= 0) or y % 400 == 0
        return leap and 29 or 28
    end
    return (m == 4 or m == 6 or m == 9 or m == 11) and 30 or 31
end

-- The first weekday Blizzard_Calendar's Localization.lua sets by the client's language when it
-- loads; CALENDAR_FIRST_WEEKDAY holds 1 (Sunday) until then.
PF.CALENDAR_WEEK_STARTS = { deDE = 2, enGB = 2, esES = 2, esMX = 1, frFR = 2, itIT = 2, ruRU = 2 }

-- The day the game's calendar starts a week on, 1 for Sunday: its global once the calendar has
-- loaded, else what loading it will set, so a week never moves when the calendar first opens.
-- Its table is keyed by UI_LOCALE; an English (UK) client's GetLocale answers enUS.
function PF.firstWeekday()
    local addons = rawget(_G, "C_AddOns")
    local isLoaded = type(addons) == "table" and addons.IsAddOnLoaded or nil
    if type(isLoaded) ~= "function" then isLoaded = rawget(_G, "IsAddOnLoaded") end
    if type(isLoaded) == "function" then
        local ok, any, done = pcall(isLoaded, "Blizzard_Calendar")
        local state = nil
        if ok then state = BBB.PlainValue(done) end
        if ok and state == nil then state = BBB.PlainValue(any) end
        if state == true or state == 1 then
            local first = BBB.PlainValue(rawget(_G, "CALENDAR_FIRST_WEEKDAY"))
            if type(first) == "number" and first >= 1 and first <= 7 and first == math.floor(first) then
                return first
            end
        end
    end
    local locale = BBB.PlainValue(rawget(_G, "UI_LOCALE"))
    if type(locale) ~= "string" then
        local getLocale = rawget(_G, "GetLocale")
        local ok = false
        if type(getLocale) == "function" then ok, locale = pcall(getLocale) end
        locale = ok and BBB.PlainValue(locale) or nil
    end
    return type(locale) == "string" and PF.CALENDAR_WEEK_STARTS[locale] or 1
end

-- The first and last day of a period holding `today`, `back` periods before it. A week starts
-- on the game's calendar's first weekday.
function PF.span(spec, today)
    local back, length = spec[1], spec[2]
    if length == "week" then
        local first = PF.firstWeekday() - 1
        local start = today - ((today + 4 - first) % 7) - 7 * back
        return start, start + 6
    end
    local _, _, d = PF.civil(today)
    local start = today - (d - 1)
    for _ = 1, back do
        local _, _, prior = PF.civil(start - 1)
        start = start - prior
    end
    local y, m = PF.civil(start)
    return start, start + PF.monthDays(y, m) - 1
end

-- `amount` split over `parts` (origin to units, summing to `total`) in whole copper, the
-- leftover by largest remainder in `order`; the parts sum to `amount`, signed as it is. The
-- amount is taken as whole multiples of `total` and a rest under it, so no product passes
-- 2^53 for a total under 2^26 units.
function PF.split(amount, parts, total, order)
    local out = {}
    if total <= 0 then return out end
    local sign = amount < 0 and -1 or 1
    local whole = sign * amount
    local rest = math.fmod(whole, total)
    local each = (whole - rest) / total
    local given, rests = 0, {}
    for i = 1, #order do
        local units = parts[order[i]] or 0
        if units > 0 then
            local part = math.floor(rest * units / total)
            out[order[i]] = each * units + part
            given = given + each * units + part
            rests[#rests + 1] = { origin = order[i], rest = rest * units - part * total, i = i }
        end
    end
    table.sort(rests, function(a, b)
        if a.rest ~= b.rest then return a.rest > b.rest end
        return a.i < b.i
    end)
    for k = 1, math.min(whole - given, #rests) do
        out[rests[k].origin] = out[rests[k].origin] + 1
    end
    for origin, share in pairs(out) do out[origin] = sign * share end
    return out
end

-- The day a period's figures run from where rows have left the Ledger (its overflow counts):
-- the later of the oldest row it still holds and the day after the newest row its overflow
-- took, where that is later than the period's first day; nil where it holds the period whole
-- as far as it can say.
function PF.heldFrom(self, rows, firstDay)
    local ok, state = pcall(self.LedgerState, self)
    if not ok or type(state) ~= "table" then return nil end
    local left = (tonumber(state.overflowSent) or 0) + (tonumber(state.overflowLost) or 0)
    if left <= 0 then return nil end
    local oldest = nil
    for i = 1, #rows do
        local at = rows[i].at
        if type(at) == "number" and (oldest == nil or at < oldest) then oldest = at end
    end
    if oldest == nil then return nil end
    local day = PF.day(oldest)
    local gone = state.overflowAt
    if validSafeInteger(gone) and PF.day(gone) + 1 > day then day = PF.day(gone) + 1 end
    if day <= firstDay then return nil end
    local y, m, d = PF.civil(day)
    return { year = y, month = m, day = d, dayIndex = day }
end

--- One period of this character's profit, from its own records alone (no market price):
--- `periodId` is "week", "lastweek", "month" or "lastmonth" on the player's own calendar,
--- each sale filed on the local day its row was booked; `period.heldFrom` (year, month, day,
--- dayIndex) is the later day the Ledger holds the period from where rows have left it. Over
--- the cost basis's own matching:
---   `realised`  each sale's proceeds after the cut less the cost of the units it took off
---               the running average; units with no cost on record book nothing;
---   `matchedCost` what those units cost, which `realised` is a return on;
---   `proceeds`  every sale's proceeds after the cut, `unmatched` the part of them units with
---               no cost on record brought;
---   `spent`, `purchases`, `cut`, `deposits` the period's purchases (auction and merchant), the
---               house's cut, and what posting and cancelling cost less the deposits returned;
---   `gains`, `losses` the items whose matched sales booked more or less than they cost;
---   `used`      units that left with no sale (salvaged, opened, handed in, destroyed, given);
---   `byOrigin`  for each press or place that bought units, the units sold and what they booked;
---   `items`     one entry an item sold: units, `matched`, `cost`, `brought`, `proceeds`,
---               `realised`, `sales` and `from` (origin to units, "none" for no record), the
---               items with a matched sale first, most profit first, then by proceeds;
---   `sold`      each sale in time order: `at`, `itemId`, `qty`, `matched`, `cost`, `brought`
---               (what the matched units brought), `proceeds`, `vendor` and `from`.
--- Each sale's units are split over its origins in proportion, in whole units. nil where no
--- store or clock reads, or for another period id.
function BBB:LedgerProfit(periodId)
    local spec = PF.PERIODS[periodId]
    if spec == nil then return nil end
    local now = addonClock(self)
    if now == nil then return nil end
    local basis, trail = PF.walk(self, nil, true)
    if basis == nil or trail == nil then return nil end
    local firstDay, lastDay = PF.span(spec, PF.day(now))
    local function inside(at)
        local day = PF.day(at)
        return day >= firstDay and day <= lastDay
    end
    local fy, fm, fd = PF.civil(firstDay)
    local ly, lm, ld = PF.civil(lastDay)
    local out = {
        period = { id = periodId, kind = spec[2], firstDay = firstDay, lastDay = lastDay,
            first = { year = fy, month = fm, day = fd }, last = { year = ly, month = lm, day = ld },
            heldFrom = PF.heldFrom(self, trail.rows, firstDay) },
        realised = 0, matchedCost = 0, proceeds = 0, unmatched = 0,
        spent = 0, purchases = 0, cut = 0, deposits = 0,
        sales = 0, units = 0, gains = 0, losses = 0, used = 0,
        byOrigin = {}, items = {}, sold = {}, recorded = #trail.rows > 0,
    }
    local live = BBB.KeptOwner()
    for _, row in ipairs(trail.rows) do
        if (live == nil or BBB.KeptStanding(row.character, live) == "mine") and inside(row.at) then
            local seller = row.kind == "sale_invoice_observed" and not row.buyer
            if row.purchase > 0 then
                out.spent = out.spent + row.purchase
                out.purchases = out.purchases + 1
            end
            if seller then out.cut = out.cut + row.fee end
            out.deposits = out.deposits + row.cost - (seller and row.fee or 0)
        end
    end
    local byKey, order = {}, {}
    for _, sale in ipairs(trail.sales) do
        if inside(sale.at) then
            local booked = sale.brought - sale.cost
            out.sold[#out.sold + 1] = sale
            out.sales = out.sales + 1
            out.units = out.units + sale.qty
            out.proceeds = out.proceeds + sale.proceeds
            out.unmatched = out.unmatched + sale.proceeds - sale.brought
            out.realised = out.realised + booked
            out.matchedCost = out.matchedCost + sale.cost
            local key = sale.itemId or ("n:" .. tostring(sale.itemName))
            local item = byKey[key]
            if item == nil then
                item = { itemId = sale.itemId, itemName = sale.itemName, units = 0, matched = 0,
                    cost = 0, brought = 0, proceeds = 0, realised = 0, sales = 0, from = {} }
                byKey[key] = item
                order[#order + 1] = item
            end
            item.itemName = item.itemName or sale.itemName
            item.units = item.units + sale.qty
            item.matched = item.matched + sale.matched
            item.cost = item.cost + sale.cost
            item.brought = item.brought + sale.brought
            item.proceeds = item.proceeds + sale.proceeds
            item.realised = item.realised + booked
            item.sales = item.sales + 1
            for origin, units in pairs(sale.from) do
                item.from[origin] = (item.from[origin] or 0) + units
            end
            if sale.matched > 0 then
                local shares = PF.split(booked, sale.from, sale.matched, PF.COSTED)
                for origin, share in pairs(shares) do
                    local held = out.byOrigin[origin]
                    if held == nil then
                        held = { units = 0, realised = 0 }
                        out.byOrigin[origin] = held
                    end
                    held.units = held.units + sale.from[origin]
                    held.realised = held.realised + share
                end
            end
        end
    end
    for _, leave in ipairs(trail.leaves) do
        if inside(leave.at) then out.used = out.used + leave.qty end
    end
    for _, item in ipairs(order) do
        if item.matched > 0 and item.realised > 0 then out.gains = out.gains + 1 end
        if item.matched > 0 and item.realised < 0 then out.losses = out.losses + 1 end
    end
    table.sort(order, function(a, b)
        local am, bm = a.matched > 0, b.matched > 0
        if am ~= bm then return am end
        if am and a.realised ~= b.realised then return a.realised > b.realised end
        if a.proceeds ~= b.proceeds then return a.proceeds > b.proceeds end
        if (a.itemName or "") ~= (b.itemName or "") then return (a.itemName or "") < (b.itemName or "") end
        return (a.itemId or 0) < (b.itemId or 0)
    end)
    out.items = order
    return out
end

-- The profit's pure split, for its property (BBB._introspect.LedgerProfitSplit).
BBB._seams.LedgerProfitSplit = function()
    return { split = PF.split }
end

-- The current generation's item rows, decoded, oldest first (BBB._introspect.ItemFlowRows).
-- `filter` accepts `kind`, `character` and `limit`.
BBB._seams.ItemFlowRows = function(filter)
    local out = {}
    local store = IF.peek(BBB)
    if not store then return out end
    if type(filter) ~= "table" then filter = nil end
    local limit = filter and tonumber(filter.limit) or nil
    for i = 1, #store.rows do
        local record = IF.decode(store, store.rows[i])
        if record
            and (not filter or not filter.kind or record.kind == filter.kind)
            and (not filter or not filter.character or record.character == filter.character) then
            out[#out + 1] = record
            if limit and #out >= limit then break end
        end
    end
    return out
end

-- The item store's counts and switches (BBB._introspect.ItemFlowState).
BBB._seams.ItemFlowState = function()
    local store = IF.peek(BBB)
    return {
        armed = BBB:ItemFlowArmed() == true,
        rows = store and #store.rows or 0,
        names = store and #store.names or 0,
        capacity = IF.cap(),
        nextOrdinal = store and store.nextOrdinal or nil,
        uploadedThru = store and tonumber(store.uploadedThru) or 0,
        overflowLost = store and tonumber(store.overflowLost) or 0,
        storeRef = store and store.storeRef or nil,
        market = store and copyMarket(store.market) or nil,
    }
end
