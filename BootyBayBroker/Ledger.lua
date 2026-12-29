-- The character's own record of trades, in `BootyBayBrokerCharDB`: `BBB:RecordLedgerObservation`
-- admits every row, and every figure the Ledger and the Dashboard show is summed here. Rows are
-- written whatever the player shares, because taking a mail destroys its invoice; the sharing
-- switch decides only which rows the desktop app may read.

local _, BBB = ...

-- ── The per-character SavedVariables file ───────────────────────────────────

-- Every TOC names this global under `## SavedVariablesPerCharacter:`.
local LEDGER_SV_GLOBAL = "BootyBayBrokerCharDB"

_G[LEDGER_SV_GLOBAL] = _G[LEDGER_SV_GLOBAL] or {}

-- ── Shipped tunables ────────────────────────────────────────────────────────
--
-- `AppData.lua` loads after this file, so read each through `BBB.StoredBound` when it is used.

-- Off stops recording and the views. It is not a "keep my ledger local" switch: the desktop app
-- reads the file itself, so only its own consent switch can promise that.
if BBB.LEDGER_ENABLED == nil then BBB.LEDGER_ENABLED = true end

BBB.LEDGER_QUEUE_MAX = BBB.LEDGER_QUEUE_MAX or 500

-- Rows kept without the desktop app. At the cap a new row is refused and counted; no row is dropped
-- to make room.
BBB.LEDGER_LOCAL_MAX = BBB.LEDGER_LOCAL_MAX or 1500

-- The share of that cap at which the player is warned.
local LOCAL_WARN_SHARE = 0.8

-- Above `BBB.OWNED_AUCTIONS_MAX` (500), or a seller with that many listings would push identities
-- out during one mailbox visit and book sales twice.
BBB.LEDGER_SEEN_OBSERVATIONS_MAX = BBB.LEDGER_SEEN_OBSERVATIONS_MAX or 600

-- A row not yet uploaded is never dropped for its age, because it is the only copy. The local
-- store drops every row past this age.
BBB.LEDGER_RETAIN_DAYS = BBB.LEDGER_RETAIN_DAYS or 90

-- ── Structural ceilings ─────────────────────────────────────────────────────
--
-- File locals, because `AppData.lua` could raise anything published on `BBB`.
local MAX_LEDGER_ROWS = 1000
local MAX_LEDGER_SEEN_OBSERVATIONS = 600

-- `BBB:LedgerSummary` walks every row on each paint.
local MAX_LEDGER_LOCAL_ROWS = 1500

-- Mail sales a full local store refused and will try again: more than one modern inbox holds.
local MAX_LEDGER_LOCAL_REFUSED = 128

-- The desktop app reads at most 512 keys, and a row that loses its key can no longer be told from a
-- second copy of the same sale.
local MAX_LEDGER_KEYED_ROWS = 512

-- The desktop app reads at most 512 entries of either table, so stay below that. `chars` holds one
-- character, plus any a copied file brought.
local MAX_LEDGER_ITEM_NAMES = 400
-- The local store's own: a mailbox sale whose name finds no room names nothing.
local MAX_LEDGER_LOCAL_NAMES = 800
local MAX_LEDGER_CHARACTERS = 64

-- In bytes: the desktop app takes a name of 64 UTF-16 units, at most four bytes each.
local MAX_LEDGER_CHARACTER_BYTES = 256
local MAX_LEDGER_REALM_BYTES = 64

-- In UTF-16 units, as the desktop app counts, because Cyrillic takes two bytes a character.
local MAX_LEDGER_PRE_IMAGE_UNITS = 256

-- In UTF-16 units too. The desktop app drops a whole row whose name it cannot hold.
local MAX_LEDGER_ITEM_NAME_UNITS = 64

-- `table.remove(rows, 1)` moves every row, so trimming a store far over its cap at once would stall
-- the mailbox. Past this many the new row is refused and counted.
local MAX_LEDGER_EVICTIONS_PER_ADMISSION = 32

-- The website's limit too; `MAX_INVOICE_OCCURRENCE` in Mail.lua must match.
local MAX_INVOICE_OCCURRENCE = 64

-- Seconds between age checks, each of which walks every row.
local LEDGER_RETENTION_INTERVAL = 60

local DAY_SECONDS = 24 * 60 * 60

-- The website stores ids as Postgres int4.
local PG_INT4_MAX = 2147483647

-- ── The closed vocabularies ─────────────────────────────────────────────────
--
-- These codes are on players' disks, so never renumber one. The desktop app
-- (`savedvars/character_db/ledger.rs`) and `support/ledger_vectors.lua` hold the same tables.

local LEDGER_KIND_CODES = {
    sale_invoice_observed = 1,
    purchase_observed = 2,
    post_observed = 3,
    cancel_observed = 4,
    vendor_sale_observed = 5,
    vendor_purchase_observed = 6,
    mail_sent_observed = 7,
    craft_observed = 8,
    -- 9 to 12 belong to the item-flow store (`IF.KIND_CODES`).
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

-- A basis says how a row is known. A legacy auction house click the game never confirmed is
-- `confirm_time_unverified`, never `client_event`.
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

-- An unread invoice answers again every session, so without a stored identity each reload would
-- book the sale again.
local LEDGER_OBSERVATION_KEY_KINDS = { sale_invoice_observed = true }

-- Which kinds carry each optional cell; the desktop app drops a row that breaks this.
local LEDGER_EXPIRY_EPOCH_KINDS = { sale_invoice_observed = true }
local LEDGER_OUTPUT_QTY_KINDS = { craft_observed = true }

local LEDGER_RECIPE_SPELL_KINDS = { craft_observed = true }

-- An auction mail no invoice was booked for, rebuilt from the mail history: no bid, cut or deposit,
-- and a purchase has no price. A desktop app older than ledger schema 3 cannot read the kind, so
-- until then the rows wait in `recoveredLedger`, which nothing uploads.
local RC = {
    KIND = "sale_invoice_recovered",
    SCHEMA = 3,
    KEY = "recoveredLedger",
    SHAPE = 1,
    -- How long after its row was booked an auction mail can still be taken: the house keeps a mail
    -- thirty days, and a purchase's mail arrives after its row.
    LIFETIME = 31 * DAY_SECONDS,
    -- How many notes of removed rows (`lost`) are kept. Past it the earliest leaves and raises
    -- `lostThrough` instead.
    TOMBS = 256,
    -- The most the website takes on such a row.
    MAX_COUNT = 1000000,
}
-- Past it a new row is refused and counted; none is dropped.
local MAX_LEDGER_RECOVERED_ROWS = 500

-- Bits of the flag cell, the same as `LEDGER_FLAG_*` in the desktop app. All describe a mail, so
-- other kinds write 0.
local LEDGER_FLAG_INBOX_TRUNCATED = 1
local LEDGER_FLAG_COMMODITY = 2
local LEDGER_FLAG_CONSIGNMENT_UNREPORTED = 4
local LEDGER_FLAG_BUYER = 8
local LEDGER_FLAG_ATTACHED_MONEY_UNREPORTED = 16

-- ── The market's vocabularies ───────────────────────────────────────────────
--
-- The website's names, not the addon's. A version missing here has no market, and the desktop app
-- then sends none of the file's rows; never map it to the nearest one.
local WIRE_FLAVOR_BY_GAME_VERSION = {
    retail = "mainline",
    mists = "mists",
    tbc = "tbc",
    wrath = "wrath",
    cata = "cata",
    forever = "forever",
    ["classic-era"] = "classic_era",
}

-- Hardcore is missing because the website has no name for it; it stays `classic_era`.
local WIRE_FLAVOR_BY_SPECIAL_MODE = { ["SoD-"] = "sod" }

-- CN is missing: such a character keeps a ledger that is never uploaded.
local LEDGER_MARKET_REGIONS = { US = true, EU = true, KR = true, TW = true }
local LEDGER_MARKET_FACTIONS = { Alliance = true, Horde = true, Neutral = true }

-- ── Shared value shapes ─────────────────────────────────────────────────────

local function validSafeInteger(n)
    return type(n) == "number" and n > 0 and n < 2 ^ 53 and n == math.floor(n)
end

-- A whole number a JSON number holds exactly, the website's own limit on copper.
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

-- Whether the desktop app will hold this text: valid UTF-8, no NUL, at most `maxUnits` UTF-16
-- units. The client's Lua has no UTF-8 library.
local function continuation(value, index)
    local byte = value:byte(index)
    return byte ~= nil and byte >= 0x80 and byte <= 0xBF
end

local function wireText(value, maxUnits)
    if type(value) ~= "string" or #value == 0 then return false end
    -- One unit takes at most four bytes.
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

-- What the views keep between reads. Raise `n` on every write that can change a figure, or an open
-- page stays stale (`BBB:LedgerRevision`).
local views = { n = 0, records = setmetatable({}, { __mode = "k" }) }

-- The press record and what left for room (each filled under its own heading, below), declared here so
-- the admission chokepoint can name a purchase's press and a new sign-in can count what made room before it.
local PF, GONE = {}, {}

-- The desktop app drops a row that names no character, so without a name nothing is recorded.
local function playerName()
    local name = BBB:GetPlayerName()
    if not boundedText(name, MAX_LEDGER_CHARACTER_BYTES) then return nil end
    return name
end

-- Protected, because an error inside a mailbox sweep would end the sweep.
local function guardedSelf(self, name, ...)
    local f = self[name]
    if type(f) ~= "function" then return nil end
    local ok, value = pcall(f, self, ...)
    if not ok then return nil end
    return value
end

local function addonClock(self)
    local seconds = guardedSelf(self, "ServerNow")
    if type(seconds) ~= "number" or seconds ~= seconds or seconds <= 0 then
        return nil
    end
    return seconds
end

-- ── The website's name for this client ──────────────────────────────────────
--
-- The one place that turns the addon's version and region token (`SoD-US`) into the website's
-- flavour and region. Returns nil where the client cannot be placed, and callers must then send
-- nothing. The third result is the token itself, by which the addon keys and confirms what it saves.
function BBB:UploadFlavorAndRegion()
    -- An unknown build would read as Classic Era, which is a guess.
    if guardedSelf(self, "UnmappedInterface") then return nil end

    local regionKey = guardedSelf(self, "GetUploadRegionKey")
    if type(regionKey) ~= "string" then return nil end
    -- The token is `<prefix><CODE>`; below, the prefix only chooses the flavour.
    local prefix, region = regionKey:match("^(%a+%-)(%u+)$")
    if not region then prefix, region = "", regionKey end
    if not LEDGER_MARKET_REGIONS[region] then return nil end

    local flavor = WIRE_FLAVOR_BY_GAME_VERSION[guardedSelf(self, "GetGameVersion")]
    if not flavor then return nil end
    -- Must run before the prefix is dropped: WoW Forever uploads only where its lanes are open, and
    -- those of Hardcore (`HC-US`) open by themselves. A region only supposed places nobody.
    if flavor == "forever"
        and (guardedSelf(self, "IsCharacterUploadSupported", regionKey) ~= true
            or guardedSelf(self, "RegionUnsettled") == true) then
        return nil
    end
    if flavor == "classic_era" then
        flavor = WIRE_FLAVOR_BY_SPECIAL_MODE[prefix] or flavor
    end
    return flavor, region, regionKey
end

local function wireFlavorAndRegion(self)
    local resolve = self.UploadFlavorAndRegion
    if type(resolve) ~= "function" then return nil end
    local ok, flavor, region = pcall(resolve, self)
    if not ok then return nil end
    return flavor, region
end

-- Nil unless version, region and realm are all known. Only the faction may be missing, as for a
-- Pandaren who has not chosen one.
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
        regionCertain = flavor == "forever" and guardedSelf(self, "RegionCertain") or nil,
        realm = realm,
        faction = faction,
    }
end

local function sameMarket(a, b)
    return a.gameVersion == b.gameVersion and a.region == b.region
        and a.regionCertain == b.regionCertain and a.realm == b.realm and a.faction == b.faction
end

-- Whether `market` is of the ruleset and the region the client reports now. True where Bridge.lua
-- has no such check; false where the check fails.
local function rulesetConfirms(self, market)
    local confirm = self.ConfirmRulesetKey
    if type(confirm) ~= "function" then return true end
    local ok, confirmed = pcall(confirm, self, BBB.ForeverRegionKey(market.region, market.realm))
    return ok and confirmed == true
end

-- Read again on every touch, because a character can change faction and Classic houses are split by
-- faction. A reading that fails keeps the market held. On WoW Forever the market is cleared, and
-- none is set, while the live ruleset does not confirm it, so Hardcore sales never go out under the
-- normal market, nor the reverse. Hardcore's is cleared, too, once the desktop app no longer carries
-- it; the rows wait.
local function refreshMarket(self, store)
    local held = store.market
    if type(held) == "table" and held.gameVersion == "forever" and (not rulesetConfirms(self, held)
        or BBB.IsHardcoreRealm(held.realm)
            and not self:ForeverRegionOpen(BBB.ForeverRegionKey(held.region, held.realm))) then
        store.market = nil
    end
    local market = marketFor(self)
    if market == nil then return end
    if market.gameVersion == "forever" then
        if RC.undecided(self, market) then store.market = nil return end
        if not rulesetConfirms(self, market) then return end
    end
    held = store.market
    if type(held) == "table" then
        -- A faction the client does not name is not one given up: nobody goes back to having none.
        if market.faction == nil then market.faction = held.faction end
        if sameMarket(held, market) then return end
    end
    store.market = market
end

-- A copy, because the store's one market applies to every row in it.
local function copyMarket(market)
    if type(market) ~= "table" then return nil end
    return {
        gameVersion = market.gameVersion,
        region = market.region,
        regionCertain = market.regionCertain,
        realm = market.realm,
        faction = market.faction,
    }
end

-- Without `create` a missing table reads as nil, so a read never makes one. The desktop app refuses
-- a file whose `svSchema` is newer than it knows.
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

-- ── The local store ─────────────────────────────────────────────────────────
--
-- While no account is signed in through the desktop app, rows go to `localLedger`, which is never
-- merged into another store. The desktop app sends its rows once the player shares sales and
-- purchases. Rows leave by age or by the player's own clear; once an account is in force the store
-- stays as history.
local LOCAL_LEDGER_KEY = "localLedger"

-- A store with another number was written by a newer build and is never written over.
local LOCAL_LEDGER_SHAPE = 1

local function standalone(self)
    return guardedSelf(self, "IsStandalone") == true
end

-- Reads never create the store. `bookkeeping` also requires the seen-set, which the views do not
-- need.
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

-- The store in use, without creating or rescoping it, and whether it is the local one. A damaged
-- store reads as none, because an error inside an `OnShow` would take the page down.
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

-- Clears the normal WoW Forever market of `store` once the client says Hardcore.
local function releaseBinding(self, store)
    if type(self.ForeverRulesetHardcore) ~= "function" or not self:ForeverRulesetHardcore() then
        return
    end
    local held = store and store.market
    if type(held) == "table" and held.gameVersion == "forever"
        and not BBB.IsHardcoreRealm(held.realm) then
        store.market = nil
    end
end

-- So that a session recording nothing cannot save it over the rows already there.
function BBB:ReleaseRulesetLedgerBinding() releaseBinding(self, peekStore(self)) end

-- ── The previous era's rows ─────────────────────────────────────────────────
--
-- After a sign-out, a change of account or a move from Hardcore to a normal realm the older rows are
-- never uploaded, but the player keeps them: they move to `store.prior.rows` as `{ ordinal, at,
-- packed, preImage }` and are the first to go when the store is full. They use the same `chars` and
-- `names` tables.

local function priorList(store)
    local prior = store.prior
    if type(prior) ~= "table" or type(prior.rows) ~= "table" then return nil end
    return prior.rows
end

-- For the views: the store whatever account it was written for, and whether that is the current
-- one.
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

-- With no account in force, a sale the signed-in store already booked must not be booked again
-- locally.
local function bookedHistory(self)
    if self:CollectionGeneration() then return nil end
    return (readableStore(self))
end

-- Nothing is carried where the name tables cannot be read, since the rows would point at nothing.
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
    -- NaN and infinity would stay in the counter for good.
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
-- `storeRef` names one instance of the store. Every store counts its rows from 1, so an upload
-- confirmation applies only where it carries this name; otherwise a copied or restored file would
-- take another store's. It says nothing about the player.
local LEDGER_STORE_REF_BYTES = 16

local function validStoreRef(value)
    return type(value) == "string" and #value == LEDGER_STORE_REF_BYTES
        and value:find("^[0-9a-f]+$") ~= nil
end

-- Four digits at a time, because `%x` holds 32 bits on Windows clients.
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

-- Players copy character folders. A store opened by another character than its `owner` is a copy
-- and takes a new name.
local function ownerKey(self)
    local name = playerName()
    if not name then return nil end
    local realm = guardedSelf(self, "GetUploadRealmName")
    if not boundedText(realm, MAX_LEDGER_REALM_BYTES) then return nil end
    return name .. "-" .. realm
end

-- How far the store had uploaded under an earlier name. Only overflow may read it.
local function legacyWatermark(store)
    local n = tonumber(store.legacyUploadedThru)
    if not validSafeInteger(n) then return 0 end
    return n
end

-- Rename the store and count every row as not uploaded; the website ignores what it already has.
-- The old mark is kept for overflow alone, or rows already uploaded would be counted as lost until
-- the first confirmation under the new name.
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

-- Does nothing while the character cannot be read. A named store with no owner takes the character
-- that opened it.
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

-- The store starts over and its rows move to `store.prior`.
local function startEra(store, generation)
    local carried = outgoingRows(store)
    local seen = store.seen
    GONE.signIn(store, carried)
    store.generation = generation
    store.nextOrdinal = 1
    store.uploadedThru = 0
    store.overflowSent = 0
    store.overflowLost = 0
    store.overflowAt = nil
    store.rows = {}
    store.keys = {}
    if #carried > 0 then
        -- The carried rows still point into the name tables, so those stay.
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
    store.market = nil
    -- Row numbers restart at 1, so the store needs a new name (`ensureStoreIdentity`).
    store.storeRef = nil
    store.legacyUploadedThru = nil
end

-- The writable store, made on first use; a new account starts a new era. Damage to `nextOrdinal`,
-- `rows` or `keys` refuses the write, because they carry the evidence and its identity. Everything
-- else is reset, and the website drops the repeats that can cause.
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
    if store.generation ~= generation then startEra(store, generation) end
    if not validSafeInteger(store.nextOrdinal) then return nil end
    if type(store.rows) ~= "table" then return nil end
    if type(store.keys) ~= "table" then return nil end
    if type(store.chars) ~= "table" then store.chars = {} end
    if type(store.names) ~= "table" then store.names = {} end
    if type(store.seen) ~= "table" then
        if store.seen ~= nil then RC.loseAll(self) end
        store.seen = {}
        -- A retirement means nothing without its seen entry.
        store.retired = nil
    end
    if type(store.seenOrder) ~= "table" then store.seenOrder = {} end
    -- Only history, so damage here must not refuse the write.
    if store.prior ~= nil and priorList(store) == nil then
        RC.loseAll(self)
        store.prior = nil
    end
    -- An older version did not say how many of those rows had been uploaded: all or none, as the player shares.
    if store.prior ~= nil and (type(store.gone) ~= "table" or store.gone.carried == nil) then
        GONE.of(store).carried = guardedSelf(self, "LedgerSyncAllowed") == true and #store.prior.rows or 0
    end
    healCounter(store, "uploadedThru")
    healCounter(store, "overflowSent")
    healCounter(store, "overflowLost")
    refreshMarket(self, store)
    return store
end

-- ── The clocks ──────────────────────────────────────────────────────────────

-- Never `BBB:ServerNow()`, which can fall back to the PC's clock: an unread invoice would get
-- another identity next session and be booked twice, and rows would leave by age too early, for
-- good.
local function serverClock()
    local seconds = BBB.ClientCall(_G.GetServerTime)
    if type(seconds) ~= "number" or seconds <= 0 or seconds ~= math.floor(seconds) then
        return nil
    end
    return seconds
end

-- ── Interning ───────────────────────────────────────────────────────────────

-- Rows removed this session, for `compactNames` alone.
local rowsRemoved = 0

-- Nil when the list is full; the row is then written without a name.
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
-- `gross` is what a sale brought, a purchase cost or a COD asks; `fee` the house's cut or the cost
-- of a cancel; `deposit` a deposit moved by this event; `attached` the cash a mail carried.
-- `support/ledger_vectors.lua` holds the same mapping.

local ITEM_TRADE_KINDS = {
    purchase_observed = true,
    post_observed = true,
    cancel_observed = true,
    vendor_sale_observed = true,
    vendor_purchase_observed = true,
}

local function itemTradeCells(kind, d)
    if not validItemId(d.itemId) then return nil end
    if not validCount(d.qty, PG_INT4_MAX) or d.qty < 1 then return nil end
    if d.unitCopper ~= nil and not validCopper(d.unitCopper) then return nil end
    if not validCopper(d.totalCopper) then return nil end
    local fee, deposit = 0, 0
    if kind == "cancel_observed" or kind == "post_observed" then
        -- A figure the client did not give stays absent: a 0 tells the website that nothing was
        -- charged.
        if kind == "cancel_observed" then
            fee, deposit = d.cancelCostCopper, d.refundedDepositCopper
        else
            deposit = d.depositCopper
        end
        if fee ~= nil and not validCopper(fee) then return nil end
        if deposit ~= nil and not validCopper(deposit) then return nil end
    elseif kind == "purchase_observed" then
        -- A purchase has no deposit, so 0 is known here.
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
    -- A "Sale Pending" mail is never booked; the real invoice follows it.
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
        -- Never work this out from `expiryBucket` or the reverse: Mail.lua may keep a bucket it
        -- stored earlier, so the two can differ.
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
    if #items == 1 then itemId = items[1].itemId end
    if d.codCopper ~= nil and not validCopper(d.codCopper) then return nil end
    if d.moneyCopper ~= nil and not validCopper(d.moneyCopper) then return nil end
    if #items == 0 and (d.moneyCopper or 0) == 0 and (d.codCopper or 0) == 0 then
        return nil
    end
    return {
        itemId = itemId,
        itemName = d.itemName,
        -- Absent, not 0, for a mail that carried only money.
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
    -- 0 also means the recipe is unknown.
    local recipeSpellId = d.recipeSpellId
    if recipeSpellId == 0 then recipeSpellId = nil end
    if recipeSpellId ~= nil and not validItemId(recipeSpellId) then return nil end
    -- A craft moves no money. `qty` counts casts, `outputQty` the items made.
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
        -- A fourteenth cell, written only when known, so an older desktop app can still read every
        -- other row.
        recipeSpellId = recipeSpellId,
    }
end

-- The money is what the mail carried, and only for a sale. `occurrence` tells apart identical mails
-- taken in the same second.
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

-- An empty cell means absent, which is not 0. `%.0f` and never `%d`, which wraps past 2^31 on
-- Windows clients; 0 is written by hand because `%.0f` turns -0 into "-0".
local function token(value)
    if value == nil then return "" end
    if value == 0 then return "0" end
    return ("%.0f"):format(value)
end

-- Thirteen cells; the fourteenth only when present, because older desktop apps read thirteen.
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

-- Uploaded means numbered up to the watermark and stamped after the capture floor. Rows at or below
-- the floor are never sent, so by number alone the only copy of a row would read as uploaded.
local function rowAcknowledged(store, ordinal, at, floor)
    if not validSafeInteger(ordinal) or not validSafeInteger(at) then return false end
    if ordinal > (tonumber(store.uploadedThru) or 0) then return false end
    return at > (floor or 0)
end

-- Reads a row into the shared `decoded` array, overwritten by the next call, so that a paint makes
-- no table per row. A row that breaks the shape is dropped, never repaired, because a default would
-- be an invented figure.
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
        if decoded[7] ~= nil or decoded[8] ~= nil or decoded[9] ~= nil then return nil end
        if decoded[11] ~= 0 and decoded[11] ~= LEDGER_FLAG_BUYER then return nil end
        if (decoded[10] == nil) ~= (decoded[11] == LEDGER_FLAG_BUYER) then return nil end
        if decoded[13] == nil or decoded[13] < 1 or decoded[13] > MAX_INVOICE_OCCURRENCE then
            return nil
        end
    elseif decoded[7] == nil then
        return nil
    end
    -- The desktop app drops a row that breaks these rules, so the views must drop it too.
    if (decoded[12] ~= nil) ~= (LEDGER_EXPIRY_EPOCH_KINDS[kind] == true) then return nil end
    if kind ~= RC.KIND and (decoded[13] ~= nil) ~= (LEDGER_OUTPUT_QTY_KINDS[kind] == true) then
        return nil
    end
    if decoded[14] ~= nil and not LEDGER_RECIPE_SPELL_KINDS[kind] then return nil end
    return ordinal, at, kind, basis, character, itemName
end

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
        -- A copy: the store's own table would let a caller change every row's market.
        market = copyMarket(store.market),
        preImage = store.keys[ordinal],
        uploaded = rowAcknowledged(store, ordinal, at, floor),
    }
end

-- ── Reclaiming the names no row uses ────────────────────────────────────────
--
-- Rows leave but their names stay, so a full `names` table is rebuilt from the names still in use.
-- Name indexes are not part of a row's identity, so moving them changes nothing that is uploaded.

-- The second result is false for an unreadable row, which stops the rebuild.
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

local function nameReferencingLists(store)
    return { store.rows, priorList(store) or {} }
end

-- Remembers a rebuild that freed nothing, so the rows are not walked again until one leaves.
local fruitless = { names = nil, removed = -1 }

local function compactNames(store)
    local names = store.names
    if fruitless.names == names and fruitless.removed == rowsRemoved then return false end
    local lists = nameReferencingLists(store)
    local used = {}
    for _, list in ipairs(lists) do
        for i = 1, #list do
            local index, readable = nameIndexOf(list[i])
            -- Leave the store alone: rewriting around a broken index could give a row the wrong
            -- name.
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
-- Identical sales differ only in a trailing number, and Mail.lua takes the first number not in use.
-- Forgetting a lower one while a higher one stays opens a gap that books a sale twice, so identical
-- sales are always forgotten together. The next sweep reads them again.

local function seenCap()
    local cap = BBB.StoredBound(BBB.LEDGER_SEEN_OBSERVATIONS_MAX, 600)
    if cap > MAX_LEDGER_SEEN_OBSERVATIONS then cap = MAX_LEDGER_SEEN_OBSERVATIONS end
    if cap < 1 then cap = 1 end
    return cap
end

-- Everything before the trailing number, matched from the end because an item name may contain the
-- separator.
local function observationFamily(preImage)
    if type(preImage) ~= "string" then return nil end
    return preImage:match("^(.*\030)%d+$")
end

-- The retirement goes too, or it would come back with the same identity.
local function forgetSeen(store, preImage)
    RC.unseen(store, preImage, store.seen[preImage])
    store.seen[preImage] = nil
    if type(store.retired) == "table" then store.retired[preImage] = nil end
end

-- Whether any member was held.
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
    -- Its identical sales just left, so remembering this one alone would open the gap described
    -- above.
    if splitIncoming then return end
    store.seenOrder[#store.seenOrder + 1] = preImage
    store.seen[preImage] = at
    -- A mail in the inbox holds this identity now, so it is not retired.
    if type(store.retired) == "table" then store.retired[preImage] = nil end
end

-- ── Refused mail sales (local store only) ───────────────────────────────────
--
-- A sale a full local store refused, and when it was last offered. Keep these out of the seen-set,
-- which means "booked": left out, the next mailbox read offers the sale again.

local function forgetRefusal(store, preImage)
    local held = store.refusedInvoices
    if type(held) ~= "table" or held[preImage] == nil then return false end
    held[preImage] = nil
    if next(held) == nil then store.refusedInvoices = nil end
    return true
end

local function refusedInvoiceCount(store)
    local held = store.refusedInvoices
    if type(held) ~= "table" then return 0 end
    local count = 0
    for preImage, at in pairs(held) do
        if type(preImage) == "string" and validSafeInteger(at) then count = count + 1 end
    end
    return count
end

-- Refused sales still waiting, plus rows lost for good.
local function refusedRowCount(store)
    local lost = tonumber(store.refused)
    if not validSafeInteger(lost) then lost = 0 end
    return lost + refusedInvoiceCount(store)
end

-- Past the limit the entry offered longest ago is counted as lost.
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
            -- Equal times are settled by key, because `pairs` has no fixed order.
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
-- Identities whose mail has left the inbox, kept across a reload. The next identical sale then
-- counts as new. `true` is a mail that was collected; `false` one that a list only left out, which takes
-- its identity back when it is listed again.
local MAX_LEDGER_RETIRED = 128

-- Drops entries whose seen entry is gone and returns how many remain.
local function pruneRetired(store)
    local retired = store.retired
    local count = 0
    for preImage, value in pairs(retired) do
        if type(value) ~= "boolean" or store.seen[preImage] == nil then
            retired[preImage] = nil
        else
            count = count + 1
        end
    end
    return count
end

-- Records that the mail with this identity has left the inbox, or with `lost` that a list only left it
-- out; returns whether that is stored.
function BBB:RetireLedgerObservation(preImage, lost)
    if type(preImage) ~= "string" then return false end
    local store, isLocal = peekStore(self)
    -- With no account in force, a sale the signed-in store booked is retired there.
    if store == nil or (isLocal and store.seen[preImage] == nil) then
        local history = bookedHistory(self)
        if history and type(history.seen) == "table" and type(history.seenOrder) == "table"
            and history.seen[preImage] ~= nil then
            store = history
        end
    end
    if not store then return false end
    if store.seen[preImage] == nil then
        -- The sale was refused and its mail is gone, so it is lost for good.
        if forgetRefusal(store, preImage) then
            bumpCounter(store, "refused")
            views.n = views.n + 1
        end
        return false
    end
    if type(store.retired) ~= "table" then store.retired = {} end
    local count = pruneRetired(store)
    if store.retired[preImage] ~= nil then
        store.retired[preImage] = store.retired[preImage] or not lost
        return true
    end
    local order = store.seenOrder
    local index = 1
    while count >= MAX_LEDGER_RETIRED and index <= #order do
        local oldest = order[index]
        if store.retired[oldest] ~= nil then
            store.retired[oldest] = nil
            count = count - 1
        end
        index = index + 1
    end
    if count >= MAX_LEDGER_RETIRED then return false end
    store.retired[preImage] = not lost
    return true
end

local function retiredIn(store, preImage)
    if type(store) ~= "table" or type(store.retired) ~= "table" or type(store.seen) ~= "table"
        or type(store.retired[preImage]) ~= "boolean" or store.seen[preImage] == nil then
        return false
    end
    return store.retired[preImage] or "lost"
end

-- Whether this identity's mail has left the inbox: true, "lost" where a list only left it out, or false.
-- A receipt already collected stays spent even before the first write under the new sign-in.
function BBB:LedgerObservationRetired(preImage)
    if type(preImage) ~= "string" then return false end
    local signedIn, before = retiredIn(readableStore(self), preImage), retiredIn(peekLocal(true), preImage)
    return signedIn == true or before == true or signedIn or before
end

--- The mail of this identity, which a list had left out, is listed again. `passed`: it had passed for collected.
function BBB:ReviveLedgerObservation(preImage, passed)
    for _, store in pairs({ (readableStore(self)), (peekLocal(true)) }) do
        if type(store.retired) == "table" and (passed or store.retired[preImage] == false) then
            store.retired[preImage] = nil
        end
    end
end

--- Whether an account is in force and this sale was booked before its sign-in, its letter still in the mailbox when
--- that was last read.
function BBB:LedgerObservationBefore(preImage)
    if type(preImage) ~= "string" or not self:CollectionGeneration() then return false end
    local held = peekLocal(true)
    return held ~= nil and held.seen[preImage] ~= nil and not retiredIn(held, preImage)
end

--- Whether this sale, or one alike, is booked and has been forgotten since: a row still held, or the sums of those a
--- full store gave up, know its letter. Until its first row under a new sign-in the store is the last one's.
function BBB:LedgerObservationForgotten(preImage, dated)
    local family, store = observationFamily(preImage), peekStore(self)
    local seen = store ~= nil and store.seen or {}
    store = store or readableStore(self)
    for occurrence = 1, family ~= nil and MAX_INVOICE_OCCURRENCE or 0 do
        local member = family .. occurrence
        if (not dated or not dated[occurrence]) and seen[member] == nil
            and (RC.holds(store, member) or GONE.find(store, member) ~= nil) then return true end
    end
    return false
end

-- ── Maintenance ─────────────────────────────────────────────────────────────
--
-- Kept for the session only; running each step again after a reload changes nothing.
local appliedFloor = nil
local retentionAt = nil

local function syncAllowed(self)
    if type(self.LedgerSyncAllowed) ~= "function" then return false end
    local ok, allowed = pcall(self.LedgerSyncAllowed, self)
    return ok and allowed == true
end

-- The newest row stamp on disk when the player last switched sharing on. Rows at or before it are
-- never sent.
local function captureFloor(self)
    if type(self.LedgerCaptureFloor) ~= "function" then return 0 end
    local ok, floor = pcall(self.LedgerCaptureFloor, self)
    if not ok or type(floor) ~= "number" or floor < 0 or floor ~= math.floor(floor) then
        return 0
    end
    return floor
end

-- Once per new floor, forget the sales seen at or before it, so that an invoice still in the
-- mailbox is booked again and can be sent. Identical sales go together, and this must run before a
-- sweep compares identities, or a sale is booked twice.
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

-- Take the desktop app's confirmation of what it sent. Rows stay; they only become the ones
-- overflow and age may remove. A confirmation past the last row written means the file was restored
-- from a backup and its numbers are in use again, so the store takes a new name.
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

local function storeStamp(self, store)
    local read = self.LedgerStoreUploadedThrough
    if type(read) ~= "function" then return nil end
    local ok, stamp = pcall(read, self, store.storeRef)
    if not ok or type(stamp) ~= "table" then return nil end
    return stamp
end

local function maintain(self, store)
    -- First, because a confirmation is looked up by the store's name.
    ensureStoreIdentity(self, store)

    -- Before anything can be evicted, so that uploaded rows are not counted as lost.
    local stamp = storeStamp(self, store)
    if stamp then applyStamp(self, store, stamp) end

    local floor = reconcileCaptureFloor(self, store)

    -- Only uploaded rows leave by age; any other is the only copy of that sale.
    local now = serverClock()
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
    -- Nothing removed: keep the same table, which `BBB:LedgerRevision` compares.
    if #kept == #store.rows then return end
    views.n = views.n + 1
    store.rows = kept
end

-- ── What left for room ──────────────────────────────────────────────────────
--
-- The Dashboard counts a month, and a busy trader's rows in a full signed-in store reach back a week. So
-- `store.gone.sums` adds up what each row given up for room came to, by the hour and by the player's own day, each
-- way of trading (GONE.WAYS) for itself: `<h or d><bucket>:<how many>,<copper>,<fees>/...;...`. The desktop app
-- reads nothing of `gone`. The bound holds every hour and day of someone who trades around the clock.
local MAX_LEDGER_GONE_BYTES = 16000

GONE.HOUR = 3600
-- How far back any page counts by the hour, and by the day (GoldSources.lua).
GONE.HOURS, GONE.DAYS = 194, 31
-- The kind that stands for each way. A cancel counts with the posts, and a letter with no invoice booked as the
-- sale or the purchase it was.
GONE.WAYS = { "sale_invoice_observed", "purchase_observed", "vendor_sale_observed", "vendor_purchase_observed",
    "post_observed" }

function GONE.of(store)
    if type(store.gone) ~= "table" then store.gone = {} end
    return store.gone
end

-- A stored count, 0 for one that is none.
function GONE.count(value)
    local n = tonumber(value)
    if n == nil or n ~= n or n < 0 or n >= 2 ^ 53 then return 0 end
    return math.floor(n)
end

function GONE.later(a, b)
    if not validSafeInteger(a) then return validSafeInteger(b) and b or nil end
    return validSafeInteger(b) and b > a and b or a
end

-- The store's own two counters are of this sign-in, since the desktop app judges by them what the website lacks.
-- Those of earlier ones stand in `gone`: `sent` rows given up that had been uploaded and `lost` that never were, `at`
-- when the newest is from, and `carried`, how many of `store.prior` had been uploaded. Here are some more.
function GONE.tell(store, sent, lost, at)
    if sent + lost == 0 then return end
    local gone = GONE.of(store)
    gone.sent, gone.lost = GONE.count(gone.sent) + sent, GONE.count(gone.lost) + lost
    gone.at = GONE.later(gone.at, at)
end

-- The store starts under a new sign-in with `rows` carried over: first those it had carried before, then its own.
function GONE.signIn(store, rows)
    if type(store.gone) == "table" then store.gone.before, store.gone.told = GONE.unsummed(store), 0 end
    GONE.tell(store, GONE.count(store.overflowSent), GONE.count(store.overflowLost), store.overflowAt)
    if #rows == 0 then return end
    local gone, own = GONE.of(store), type(store.rows) == "table" and #store.rows or 0
    local carried, thru = GONE.count(gone.carried), math.max(tonumber(store.uploadedThru) or 0, legacyWatermark(store))
    for i = math.max(1, #rows - own + 1), #rows do
        if rows[i][1] <= thru then carried = carried + 1 end
    end
    gone.carried = carried
end

--- How many rows ever made room in the store, uploaded and never, and when the newest of them is from.
function GONE.all(store)
    local gone = type(store.gone) == "table" and store.gone or {}
    return GONE.count(store.overflowSent) + GONE.count(gone.sent), GONE.count(store.overflowLost) + GONE.count(gone.lost),
        GONE.later(store.overflowAt, gone.at)
end

-- When the newest row is from that a full store gave up under a version which added none of it up: `before`, once the
-- sums have begun, and the store's own date where its counters moved on from `told` under an older version since.
function GONE.unsummed(store)
    local gone = type(store.gone) == "table" and store.gone or {}
    if type(gone.sums) ~= "string" then return (select(3, GONE.all(store))) end
    local moved = GONE.count(store.overflowSent) + GONE.count(store.overflowLost) ~= GONE.count(gone.told)
    return GONE.later(gone.before, moved and store.overflowAt or nil)
end

function GONE.wayOf(row)
    if row.kind == RC.KIND or row.kind == "sale_invoice_observed" then return row.buyer and 2 or 1 end
    if row.kind == "cancel_observed" then return 5 end
    for way, kind in ipairs(GONE.WAYS) do
        if kind == row.kind then return way end
    end
    return nil
end

-- The sums as cells, `{ key, scale, index, text, [way] = { count, copper, cost } }` each, read once per string.
function GONE.cells(store)
    local text = type(store.gone) == "table" and store.gone.sums or nil
    if type(text) ~= "string" then text = "" end
    local memo = GONE.memo
    if memo ~= nil and memo.text == text then return memo end
    memo = { text = text, list = {}, by = {}, rows = {} }
    for key, parts in text:gmatch("([hd]%d+):([^;]*)") do
        local cell, way = { key = key, scale = key:sub(1, 1), index = tonumber(key:sub(2)),
            text = key .. ":" .. parts }, 0
        for part in (parts .. "/"):gmatch("([^/]*)/") do
            local count, copper, cost = part:match("^(%d+),(%-?%d+),(%-?%d+)$")
            way = way + 1
            if count ~= nil and GONE.WAYS[way] ~= nil then
                cell[way] = { tonumber(count), tonumber(copper), tonumber(cost) }
            end
        end
        memo.list[#memo.list + 1], memo.by[key] = cell, cell
    end
    GONE.memo = memo
    return memo
end

-- A row that a full store gives up, into its hour and its day; with `back`, when it was first booked, out of them.
-- Answers its record where it counts.
function GONE.add(store, row, back)
    local gone = GONE.of(store)
    gone.before = GONE.unsummed(store)
    if type(gone.sums) ~= "string" then gone.sums = "" end
    local record = views.recordOf(store, row)
    local way = record ~= nil and GONE.wayOf(record) or nil
    local now, dayOf = addonClock(BBB), BBB.LocalDayIndex
    if way == nil or now == nil or type(dayOf) ~= "function" then return end
    local memo, list, size = GONE.cells(store), {}, 0
    local oldest = { h = math.floor(now / GONE.HOUR) - GONE.HOURS, d = dayOf(now) - GONE.DAYS }
    local at, n = back or record.at, back and -1 or 1
    for scale, index in pairs({ h = math.floor(at / GONE.HOUR), d = dayOf(at) }) do
        local key = ("%s%.0f"):format(scale, index)
        local cell = memo.by[key]
        if cell == nil and not back then
            cell = { key = key, scale = scale, index = index }
            memo.list[#memo.list + 1], memo.by[key] = cell, cell
        end
        local part = cell ~= nil and cell[way] or { 0, 0, 0 }
        if part[1] + n >= 0 then
            cell[way] = part[1] + n > 0
                and { part[1] + n, part[2] + n * (record.sale + record.purchase), part[3] + n * record.cost } or nil
            local parts = {}
            for i = 1, #GONE.WAYS do
                local each = cell[i]
                parts[i] = each and token(each[1]) .. "," .. token(each[2]) .. "," .. token(each[3]) or ""
            end
            cell.text = key .. ":" .. table.concat(parts, "/")
        end
    end
    for _, cell in ipairs(memo.list) do
        if cell.index > oldest[cell.scale] then
            list[#list + 1], size = cell, size + #cell.text + 1
        end
    end
    -- Past the bound the oldest hour goes first, whose day still has its figures.
    while size > MAX_LEDGER_GONE_BYTES do
        local first = 1
        for i = #list, 1, -1 do first = list[i].scale == "h" and i or first end
        size = size - #table.remove(list, first).text - 1
    end
    local texts, by = {}, {}
    for i, cell in ipairs(list) do texts[i], by[cell.key] = cell.text, cell end
    gone.sums = table.concat(texts, ";")
    GONE.memo = { text = gone.sums, list = list, by = by, rows = {} }
    return record
end

-- A letter still in the mailbox is booked again once its seen entry is forgotten, and must not count twice then. So
-- `again` says of each letter whose row went into the sums when that was booked: a hash of the letter's identity in
-- eight digits and the time in ten, the newest last.
GONE.AGAIN = 18
GONE.CLOCK_BYTES = 20

function GONE.mark(preImage)
    local n = 0
    for i = 1, #preImage do n = (n * 31 + preImage:byte(i)) % 2147483647 end
    return ("%08x"):format(n)
end

-- A full store gives up `row`, the letter's whose identity `preImage` is, if any.
function GONE.give(store, row, preImage)
    local record = GONE.add(store, row)
    if record == nil or record.kind ~= "sale_invoice_observed" or type(preImage) ~= "string"
        or record.at < 0 or record.at >= 1e10 then
        return
    end
    local again = type(store.gone.again) == "string" and store.gone.again or ""
    again = again .. GONE.mark(preImage) .. ("%010.0f"):format(record.at)
    store.gone.again = again:sub(-GONE.AGAIN * MAX_LEDGER_SEEN_OBSERVATIONS)
    -- Older files know only the booking time. Keep the family, occurrence and expiry separately
    -- so even an older reader still understands every entry in `again`.
    local family = observationFamily(preImage)
    local occurrence = tonumber(preImage:match("(%d+)$"))
    local expiry = family and decodeRow(store, row) and decoded[12]
    if expiry and expiry < 1e10 and occurrence and occurrence >= 1 and occurrence <= MAX_INVOICE_OCCURRENCE then
        local clocks = type(store.gone.clocks) == "string" and store.gone.clocks or ""
        local note = GONE.mark(family) .. ("%02d%010.0f"):format(occurrence, expiry)
        store.gone.clocks = (clocks .. note):sub(-GONE.CLOCK_BYTES * MAX_LEDGER_SEEN_OBSERVATIONS)
    end
end

-- Where `again` names the letter, and `again` itself; nil where its row is in no sum.
function GONE.find(store, preImage)
    local again = type(store) == "table" and type(store.gone) == "table" and store.gone.again
    if type(again) ~= "string" then return nil end
    local mark, at = GONE.mark(preImage), 0
    repeat at = again:find(mark, at + 1, true) until at == nil or at % GONE.AGAIN == 1
    return at, again
end

-- A date alone is never evidence. Its full identity must still be in the sums.
function GONE.invoiceDates(store, wanted, out)
    local clocks = type(store.gone) == "table" and store.gone.clocks
    if type(clocks) ~= "string" or #clocks % GONE.CLOCK_BYTES ~= 0 then return end
    local names = {}
    for family in pairs(wanted) do names[GONE.mark(family)] = family end
    for i = 1, #clocks, GONE.CLOCK_BYTES do
        local family = names[clocks:sub(i, i + 7)]
        if family then
            local n = tonumber(clocks:sub(i + 8, i + 9))
            local expiry = tonumber(clocks:sub(i + 10, i + 19))
            if n and n >= 1 and n <= MAX_INVOICE_OCCURRENCE and validSafeInteger(expiry)
                and GONE.find(store, family .. n) then
                out[family] = out[family] or {}
                out[family][n] = expiry
            end
        end
    end
end

--- The expiry by occurrence of each invoice family in this inbox. Read the ledger once per
--- sweep, including the rows from before a sign-in. A row still present outranks the sums.
function BBB:LedgerInvoiceExpiries(wanted)
    local out = {}
    local function read(store, rows, prior)
        for _, row in ipairs(rows or {}) do
            local key = type(row) == "table" and (prior and row[4] or not prior and store.keys[row[1]])
            local family = observationFamily(key)
            if wanted[family] and decodeRow(store, row) and decoded[12] then
                local n = tonumber(key:match("(%d+)$"))
                if n and n >= 1 and n <= MAX_INVOICE_OCCURRENCE then
                    out[family] = out[family] or {}
                    out[family][n] = decoded[12]
                end
            end
        end
    end
    local store = readableStore(self)
    if store then
        GONE.invoiceDates(store, wanted, out)
        read(store, priorList(store), true)
        read(store, store.rows)
    end
    local before = peekLocal(true)
    if before then read(before, before.rows) end
    return out
end

-- The letter was booked again as `row`, so its first row leaves the sums.
function GONE.takeBack(store, preImage, row)
    local i, again = GONE.find(store, preImage)
    if i == nil then return end
    store.gone.again = again:sub(1, i - 1) .. again:sub(i + GONE.AGAIN)
    GONE.add(store, row, tonumber(again:sub(i + 8, i + 17)))
end

--- What the rows came to that the signed-in store gave up for room, by `scale`, "hour" or "day": `{ index, at,
--- kind, count, sale, purchase, cost }` each, `count` rows of one bucket and one way of trading. They name no
--- item. Shared: read only.
function BBB:LedgerGone(scale)
    local store = readableStore(self)
    if store == nil then return {} end
    local memo, wanted = GONE.cells(store), scale == "day" and "d" or "h"
    local out = memo.rows[wanted]
    if out ~= nil then return out end
    out = {}
    for _, cell in ipairs(memo.list) do
        for way, kind in ipairs(cell.scale == wanted and GONE.WAYS or {}) do
            local part = cell[way]
            if part ~= nil then
                local bought = way == 2 or way == 4
                out[#out + 1] = { index = cell.index, at = cell.index * (wanted == "d" and DAY_SECONDS or GONE.HOUR),
                    kind = kind, count = part[1], sale = bought and 0 or part[2], purchase = bought and part[2] or 0,
                    cost = part[3] }
            end
        end
    end
    memo.rows[wanted] = out
    return out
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

-- A full store gives up its oldest uploaded row, else its oldest row, and never the new one. With
-- sharing off nothing counts as uploaded, so protecting old rows would throw away every new sale.
local function uploadedForOverflow(store, ordinal, at, floor)
    if rowAcknowledged(store, ordinal, at, floor) then return true end
    if not validSafeInteger(ordinal) or not validSafeInteger(at) then return false end
    return ordinal <= legacyWatermark(store) and at > (floor or 0)
end

-- `counter`: which of the two counters it moves, after the sums have read them. Rows leave in booking order, and a row
-- booked late can be older than rows already gone, so the newest time taken is kept.
local function noteOverflow(store, row, key, counter)
    local at = type(row) == "table" and validSafeInteger(row[2]) and row[2] or nil
    if at ~= nil then GONE.give(store, row, key) end
    bumpCounter(store, counter)
    GONE.of(store).told = GONE.count(store.overflowSent) + GONE.count(store.overflowLost)
    store.overflowAt = GONE.later(store.overflowAt, at)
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
                local key = store.keys[ordinal]
                RC.removed(store, row, key)
                store.keys[ordinal] = nil
                rowsRemoved = rowsRemoved + 1
                noteOverflow(store, row, key, "overflowSent")
                return true
            end
            fallback = fallback or i
        end
    end
    if not fallback then return false end
    local row = table.remove(store.rows, fallback)
    local ordinal, key = type(row) == "table" and row[1] or nil, nil
    if ordinal ~= nil then
        key = store.keys[ordinal]
        RC.removed(store, row, key)
        store.keys[ordinal] = nil
    end
    rowsRemoved = rowsRemoved + 1
    noteOverflow(store, row, key, "overflowLost")
    return true
end

-- A sale booked again after its seen entry was forgotten: keep only the newer copy, the one that
-- can still be sent. The website drops a repeat.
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

-- Both eras share one cap.
local function heldRows(store)
    local prior = priorList(store)
    return #store.rows + (prior and #prior or 0)
end

-- The previous era's rows go first because they can never be sent, and neither overflow counter
-- includes them. The uploaded ones are the oldest.
local function evictPrior(store)
    local prior = priorList(store)
    if prior == nil or #prior == 0 then return false end
    local row = table.remove(prior, 1)
    if type(row) == "table" then
        RC.removed(store, row, row[4])
        GONE.give(store, row, row[4])
    end
    local carried = GONE.count(GONE.of(store).carried)
    GONE.tell(store, carried > 0 and 1 or 0, carried > 0 and 0 or 1, type(row) == "table" and row[2] or nil)
    store.gone.carried = math.max(0, carried - 1)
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

-- ── The local store's writes ────────────────────────────────────────────────

local function localCap()
    local cap = BBB.StoredBound(BBB.LEDGER_LOCAL_MAX, 1500)
    if cap > MAX_LEDGER_LOCAL_ROWS then cap = MAX_LEDGER_LOCAL_ROWS end
    if cap < 1 then cap = 1 end
    return cap
end

-- Handles damage as `ledgerStore` does.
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
-- admission and every view read (`readLocal`). Room, however it came, spends the count of rows
-- lost for good; refused sales still waiting stay counted.
local localRetentionAt = nil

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

-- The oldest time kept, and now; nil while the server's clock is unreadable.
local function localCutoff()
    local now = serverClock()
    if not now then return nil end
    local retain = BBB.StoredBound(BBB.LEDGER_RETAIN_DAYS, 90)
    if retain < 1 then retain = 1 end
    return now - retain * DAY_SECONDS, now
end

-- ── Trades with merchants, joined ───────────────────────────────────────────
--
-- Nothing leaves the local store to make room, and a farmer's visits would fill it in weeks. So on Retail
-- and WoW Forever one entry there stands for a good's sales to merchants in one hour, the finest step any
-- page counts by, and one for its purchases from them; and once no page counts a day by the hour any more,
-- one for the day. A joined sale stands at its last time, a joined purchase at its first. Two join only
-- where nothing between them moved units of the good, so its profit reads the same joined and apart, and
-- what was bought back joins nothing.
local MT = {
    SOLD = LEDGER_KIND_CODES.vendor_sale_observed, BOUGHT = LEDGER_KIND_CODES.vendor_purchase_observed,
    HOUR = 3600,
    -- Whole days counted by the hour: past the 194 hours a change may reach back (GoldSources.lua).
    DAYS = 9,
    -- The flag of what was bought back, in this store alone: the reader's rows carry none.
    BACK = 32,
    -- Kinds that move no unit a row could tell by: a listing its deposit alone, and a craft names only
    -- what it made, so LedgerProfit.lua speaks for it.
    STILL = { [LEDGER_KIND_CODES.post_observed] = true, [LEDGER_KIND_CODES.cancel_observed] = true,
        [LEDGER_KIND_CODES.craft_observed] = true },
}

-- One of those trades off its row, `head` its text before the count; nil for any other row.
function MT.read(row)
    if type(row) ~= "table" or not validSafeInteger(row[2]) or type(row[3]) ~= "string" then return nil end
    local head, kind, id, name, qty, gross =
        row[3]:match("^((%d+),%d+,%d+,(%d+),(%d*),)(%d+),(%d+),0,0,0,0,,$")
    kind = tonumber(kind)
    if kind ~= MT.SOLD and kind ~= MT.BOUGHT then return nil end
    return { row = row, head = head, kind = kind, id = id, name = name, qty = tonumber(qty),
        gross = tonumber(gross) }
end

-- Of any row: its kind, its item and its name's place in the list of names; nil for one that cannot be read.
function MT.goods(row)
    local packed = type(row) == "table" and row[3] or nil
    if type(packed) ~= "string" then return nil end
    local kind, id, name = packed:match("^(%d+),%d*,%d*,(%d*),(%d*),")
    return tonumber(kind), id, name
end

-- Whether a row of those cells may have moved units of `trade`'s good some other way. A trade by mail has a
-- name and no item, and a name never says which version of a green it is.
function MT.parts(trade, kind, id, name)
    if kind == nil then return true end
    if MT.STILL[kind] then return false end
    if id ~= "" then return id == trade.id and kind ~= trade.kind end
    return name == "" or trade.name == "" or name == trade.name
        or guardedSelf(BBB, "ItemRollsSuffixes", tonumber(trade.id)) == true
end

-- The time and the text of the entry that stands for two trades of one good, or nil where they stay apart.
function MT.pair(self, earlier, later)
    local qty, gross = earlier.qty + later.qty, earlier.gross + later.gross
    local from, till = earlier.row[2], later.row[2]
    if not validCount(qty, PG_INT4_MAX) or not validCopper(gross)
        or guardedSelf(self, "LedgerGoodMoved", tonumber(later.id), from, till) ~= false then
        return nil
    end
    return later.kind == MT.SOLD and math.max(from, till) or math.min(from, till),
        later.head .. token(qty) .. "," .. token(gross) .. ",0,0,0,0,,"
end

-- The trade in `row`, not in the store yet, into the entry of its hour. Answers whether one took it.
function MT.joinHour(self, store, row)
    local dayOf = BBB.LocalDayIndex
    local trade = BBB.FIRST_OPEN == true and type(dayOf) == "function" and MT.read(row) or nil
    if trade == nil then return false end
    local hour = math.floor(row[2] / MT.HOUR) * MT.HOUR
    for i = #store.rows, 1, -1 do
        local held = store.rows[i]
        if type(held) ~= "table" or not validSafeInteger(held[2]) or held[2] < hour then return false end
        local earlier = MT.read(held)
        if earlier ~= nil and earlier.head == trade.head and dayOf(held[2]) == dayOf(row[2]) then
            local at, packed = MT.pair(self, earlier, trade)
            if at == nil then return false end
            held[2], held[3] = at, packed
            return true
        end
        if MT.parts(trade, MT.goods(held)) then return false end
    end
    return false
end

-- Each local day past `days` whole ones before today that no call has joined yet: one entry a good and way.
-- `joined` is the start of the first day left by the hour. Answers whether any joined.
function MT.joinDays(self, store, now, days)
    local dayOf, blockOf = BBB.LocalDayIndex, BBB.LocalBlockIndex
    if BBB.FIRST_OPEN ~= true or type(dayOf) ~= "function" or type(blockOf) ~= "function" then return false end
    local from = validSafeInteger(store.joined) and store.joined or 0
    local before = now - blockOf(now, 1) % DAY_SECONDS - days * DAY_SECONDS
    if before <= from then return false end
    store.joined = before
    local old, open, gone, day = {}, {}, {}, nil
    for i, row in ipairs(store.rows) do
        local at = type(row) == "table" and row[2] or nil
        if validSafeInteger(at) and at >= from and at < before then old[#old + 1] = { row = row, i = i } end
    end
    -- By time: an invoice may be booked long after its moment.
    table.sort(old, function(a, b)
        if a.row[2] ~= b.row[2] then return a.row[2] < b.row[2] end
        return a.i < b.i
    end)
    for _, each in ipairs(old) do
        local row = each.row
        if dayOf(row[2]) ~= day then day, open = dayOf(row[2]), {} end
        local kind, id, name = MT.goods(row)
        for head, held in pairs(open) do
            if MT.parts(held, kind, id, name) then open[head] = nil end
        end
        local trade = MT.read(row)
        if trade ~= nil then
            local held, at, packed = open[trade.head], nil, nil
            if held ~= nil then at, packed = MT.pair(self, held, trade) end
            if at ~= nil then
                -- The one whose time stands keeps its place in the list.
                local kept = trade.kind == MT.SOLD and row or held.row
                gone[kept == row and held.row or row] = true
                kept[2], kept[3] = at, packed
                trade = MT.read(kept)
            end
            open[trade.head] = trade
        end
    end
    if next(gone) == nil then return false end
    local kept = {}
    for _, row in ipairs(store.rows) do
        if not gone[row] then kept[#kept + 1] = row end
    end
    store.rows = kept
    return true
end

local function maintainLocal(self, store)
    -- The rows lost for good are a full store's to count: one whose limit was raised has room again.
    if store.refused ~= 0 and #store.rows < localCap() then
        store.refused = 0
        views.n = views.n + 1
    end
    local cutoff, now = localCutoff()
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
    if removed > 0 then
        rowsRemoved = rowsRemoved + removed
        store.rows = kept
    end
    -- What joined has not left the Ledger, and no cost of it is carried on.
    if not MT.joinDays(self, store, math.floor(now), MT.DAYS) and removed == 0 then return end
    store.refused = 0
    views.n = views.n + 1
end

-- For reads: rows past the age limit leave first, so no total includes a row the next read would
-- drop.
local function readLocal(self)
    local held = peekLocal(false)
    if held then maintainLocal(self, held) end
    return held
end

-- Never drops a row to make room, even when the cap was lowered, because these rows are the only
-- copy.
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

-- The sale was booked again under an account, so its local copy leaves and is not counted twice.
local function retireLocalCopies(preImage)
    local held = peekLocal(false)
    if held == nil then return end
    retireDuplicates(held, preImage)
    forgetRefusal(held, preImage)
end

-- ── The one way into the ledger ─────────────────────────────────────────────
--
-- Every row passes here. Returns true, or false and one of `unsupported_kind`, `invalid_basis`,
-- `invalid_details`, `no_server_clock`, `store_unreadable` or `overflow`.
function BBB:RecordLedgerObservation(kind, details)
    -- A refusal can change a count the views show too.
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
    -- A bad name costs the name, never the row: most callers ignore a refusal, so a money row would
    -- vanish unnoticed.
    if cells.itemName ~= nil and not wireText(cells.itemName, MAX_LEDGER_ITEM_NAME_UNITS) then
        cells.itemName = nil
    end

    -- Store the identity exactly as given. The desktop app hashes it, so any change to the text is
    -- a second sale.
    local keyed = (LEDGER_OBSERVATION_KEY_KINDS[kind] or recovered) and true or false
    local preImage = details.preImage
    if keyed then
        if not wireText(preImage, MAX_LEDGER_PRE_IMAGE_UNITS) then
            return false, "invalid_details"
        end
    elseif preImage ~= nil then
        -- The desktop app drops a row whose kind takes no identity and has one.
        return false, "invalid_details"
    end
    -- An older desktop app cannot read this kind.
    if recovered and RC.schema(self) < RC.SCHEMA then return false, "unsupported_kind" end

    -- An invoice's identity is built from server time, so it needs the server's clock; other kinds
    -- take the addon's. With no clock nothing is booked.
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
    -- A row booked late, from a held invoice or a rebuilt mail, keeps its own time, never one in
    -- the future.
    local at = now
    if details.observedAt ~= nil then
        if not validSafeInteger(details.observedAt) or details.observedAt > now then
            return false, "invalid_details"
        end
        at = details.observedAt
    elseif recovered then
        return false, "invalid_details"
    end

    guardedSelf(self, "SealHardcoreFile")
    local store, isLocal = nil, false
    if self:CollectionGeneration() then
        store = ledgerStore(self)
    elseif laneEnabled() then
        -- The signed-in store already booked this sale.
        local history = keyed and not recovered and bookedHistory(self) or nil
        if RC.holds(history, preImage) or GONE.find(history, preImage) ~= nil then return true, "held" end
        store, isLocal = localStore(), true
    end
    if not store or (recovered and isLocal) then return false, "store_unreadable" end
    local character = playerName()
    if recovered and details.character ~= nil then
        character = boundedText(details.character, MAX_LEDGER_CHARACTER_BYTES)
            and details.character or nil
    end
    if not character then return false, "store_unreadable" end
    -- First, so that a row past the age limit makes room for this one.
    if isLocal then maintainLocal(self, store) else maintain(self, store) end
    if recovered and RC.holds(store, preImage) then return true, "held" end
    -- An emptied letter still needs its identity for retirement, but its old payment stays in its own ledger.
    if kind == "sale_invoice_observed" and details.invoiceType == "seller" and details.attachedMoneyCopper == 0
        and (RC.holds(store, preImage) or GONE.find(store, preImage)
            or not isLocal and RC.holds(peekLocal(false), preImage)) then
        rememberObservation(store, preImage, at)
        return true, "held"
    end

    local charIdx = intern(store.chars, character, MAX_LEDGER_CHARACTERS)
    if not charIdx then return false, "store_unreadable" end
    local nameIdx = nil
    if cells.itemName then
        local cap = isLocal and MAX_LEDGER_LOCAL_NAMES or MAX_LEDGER_ITEM_NAMES
        nameIdx = intern(store.names, cells.itemName, cap)
        if nameIdx == nil and compactNames(store) then
            nameIdx = intern(store.names, cells.itemName, cap)
        end
    end

    local ordinal = store.nextOrdinal
    cells.kindCode = kindCode
    cells.basisCode = LEDGER_BASIS_CODES[basis]
    cells.charIdx = charIdx
    cells.nameIdx = nameIdx
    if isLocal and details.back == true then cells.flags = MT.BACK end
    local row = { ordinal, at, packRow(cells) }
    local folded = isLocal and MT.joinHour(self, store, row)
    local admitted
    if folded then
        admitted = true
    elseif isLocal then
        -- Before a full store refuses a row it gives up the hours of earlier days, from the oldest on and no
        -- more than it needs: the shorter ranges count the later ones by the hour.
        for days = MT.DAYS - 1, 0, -1 do
            if #store.rows < localCap() then break end
            MT.joinDays(self, store, now, days)
        end
        -- A refused sale is not marked as seen, which would mean booked.
        admitted = admitLocalRow(store, row, keyed and preImage or nil, now)
    else
        admitted = admitRow(store, row, keyed, captureFloor(self))
    end
    if admitted and not folded then
        if recovered then
            store.keys[ordinal] = preImage
        elseif keyed then
            -- Only after the row is in, so a refused one never costs the copy it would replace.
            retireDuplicates(store, preImage)
            GONE.takeBack(store, preImage, row)
            store.keys[ordinal] = preImage
            rememberObservation(store, preImage, at)
            if isLocal then
                forgetRefusal(store, preImage)
            else
                retireLocalCopies(preImage)
            end
        end
        store.nextOrdinal = ordinal + 1
        -- Kept beside the row, because the desktop app drops a row with a cell it does not know.
        if kind == "purchase_observed" and details.press ~= nil then
            PF.tag(at, ordinal, details.press)
        end
    end
    -- After a refusal too, since the counts changed. Protected, so that an error in a page never
    -- costs the caller its row.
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

-- Whether this sale is already booked. A sale the full local store refused is not. A new capture
-- floor is applied first, so the seen-set cannot shrink in the middle of a sweep.
function BBB:LedgerObservationSeen(preImage)
    if type(preImage) ~= "string" then return false end
    local store, isLocal = peekStore(self)
    if store and type(store.seen) == "table" then
        -- A capture floor belongs to a consent, which the local store never has.
        if not isLocal then reconcileCaptureFloor(self, store) end
        if store.seen[preImage] ~= nil then return true end
    end
    if store and not isLocal then return false end
    local history = bookedHistory(self)
    if history == nil then return false end
    return (type(history.seen) == "table" and history.seen[preImage] ~= nil)
        or RC.holds(history, preImage) or GONE.find(history, preImage) ~= nil
end

-- For tests: this era's rows with every cell, oldest first. It removes nothing by age.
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

--- Whether a buyer's invoice with this name, count and price is already booked, with an expiry
--- within `expiryTolerance` where both are known. AHBuy.lua asks before it confirms a purchase from
--- an invoice. A check for an older twin also needs a dated invoice booked before the purchase.
function BBB:LedgerHoldsBuyerInvoice(invoice)
    if type(invoice) ~= "table" or type(invoice.itemName) ~= "string" then return false end
    local count, paid = tonumber(invoice.count), tonumber(invoice.bidCopper)
    if count == nil or paid == nil then return false end
    local expiry = tonumber(invoice.expiryEpoch)
    local bookedBefore = tonumber(invoice.bookedBefore)
    local tolerance = math.max(0, tonumber(invoice.expiryTolerance) or 0)
    local function holds(store, rows)
        for i = 1, rows and #rows or 0 do
            local ordinal, at, kind, _, _, itemName = decodeRow(store, rows[i])
            local held = decoded[12]
            if ordinal ~= nil and kind == "sale_invoice_observed"
                and math.floor((tonumber(decoded[11]) or 0) / LEDGER_FLAG_BUYER) % 2 == 1
                and itemName == invoice.itemName
                and decoded[6] == count and decoded[7] == paid
                and (expiry == nil or held == nil or math.abs(held - expiry) <= tolerance)
                and (not bookedBefore or (at and at < bookedBefore and expiry and held
                    and not self:LedgerObservationRetired(rows == store.rows and store.keys[ordinal]
                        or rows[i][4]))) then
                return true
            end
        end
        return false
    end
    local store, isLocal = peekStore(self)
    if store and type(store.rows) == "table" and holds(store, store.rows) then return true end
    -- One booked before the sign-in is the same letter.
    local before = not isLocal and peekLocal(false) or nil
    if before ~= nil and holds(before, before.rows) then return true end
    if store and not isLocal then return holds(store, priorList(store)) end
    -- Also look where another account booked it, including one the store has not moved on from yet.
    local history = readableStore(self)
    return history ~= nil and (holds(history, priorList(history)) or holds(history, history.rows))
end

-- ── Recovered rows: an auction mail no invoice was booked for ───────────────

-- The newest ledger schema the installed desktop app reads; 1 where it says nothing.
function RC.schema(self)
    local value = guardedSelf(self, "HelperMaxLedgerSchema")
    if type(value) ~= "number" then return 1 end
    return value
end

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

-- ── Whose store it is ───────────────────────────────────────────────────────

--- The name stamped on stores that a copied character file could bring along. The GUID is not used:
--- its realm part can differ for one session, and the character's own stores would then be refused.
function BBB.KeptOwner()
    return playerName()
end

--- Whose store it is: "none" with no stamp, "mine", or "foreign", which includes a live name that
--- cannot be read.
function BBB.KeptStanding(owner, name)
    if owner == nil then return "none" end
    if name == nil then return "foreign" end
    if BBB.KeptSameName(owner, name) or BBB.KeptSameName(name, owner) then return "mine" end
    return "foreign"
end

--- On WoW Forever a first name alone also matches: earlier builds stored it when the client gave no
--- surname.
function BBB.KeptSameName(name, live)
    if type(name) ~= "string" or type(live) ~= "string" then return false end
    if name == live then return true end
    -- The tag of a dead Hardcore character is no surname.
    if RC.fallen(name) or RC.fallen(live) then return false end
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

-- Nil where a store is there and cannot be read; it is never replaced.
function RC.make()
    local db = characterDb(true)
    if db[RC.KEY] == nil then
        db[RC.KEY] = { v = RC.SHAPE, owner = BBB.KeptOwner(), nextOrdinal = 1,
            refused = 0, rows = {}, keys = {}, chars = {}, names = {} }
    end
    return RC.peek()
end

-- A copied character file brings another character's rows, which are never this one's to write or
-- move. A store with no stamp is taken over only where every row in it is this character's.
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

-- What a row says about its auction mail, or nil. A purchase made with the addon's button counts,
-- because it claimed the invoice of the mail it won.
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

-- Rows of one family at one moment cannot be told apart in the mail history, so they are counted
-- together.
function RC.family(native)
    if native.subject then return "s" .. native.subject end
    return "p" .. tostring(native.qty) .. "\030" .. tostring(native.itemId or native.itemName)
end

-- How many other records of this family stand at `at`. A store that cannot be read counts as
-- infinite, so nothing is taken as proven.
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

-- Up to `through`, a removed row may have booked any mail, so no mail taken by then is rebuilt.
function RC.bar(through)
    if BBB.FIRST_OPEN ~= true or not validSafeInteger(through) then return end
    local store = RC.make()
    if not store then return end
    if not validSafeInteger(store.lostThrough) or through > store.lostThrough then
        store.lostThrough = through
    end
end

-- The rows could not be read, so bar every mail that could still belong to one of them.
function RC.loseAll(self)
    local now = addonClock(self)
    if now then RC.bar(math.floor(now) + RC.LIFETIME) end
end

function RC.tombNative(tomb)
    if type(tomb) ~= "table" or not validSafeInteger(tomb.a) then return nil end
    if tomb.s ~= nil and type(tomb.s) ~= "string" then return nil end
    return { at = tomb.a, subject = tomb.s, money = tomb.m, buyer = tomb.b, itemId = tomb.i,
        itemName = tomb.n, qty = tomb.q }
end

-- A row is leaving for good, and with it the proof that its mail was booked. Unless the mail
-- history has marked enough mails of this family, keep a short note in its place until the mail is
-- too old to be rebuilt; without it the sale would be rebuilt and counted twice. A row no mail can
-- be matched to bars every mail of its lifetime.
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

-- The fourth of at least eleven parts of the identity Mail.lua builds.
function RC.senderOf(preImage)
    if type(preImage) ~= "string" or preImage:sub(1, 1) == "\031" then return nil end
    local parts = {}
    for part in (preImage .. "\030"):gmatch("(.-)\030") do parts[#parts + 1] = part end
    if #parts < 11 or parts[4] == "" then return nil end
    return parts[4]
end

-- The fifth part. A subject may contain the separator, so the six parts after it are counted from
-- the end.
function RC.subjectOf(preImage)
    if type(preImage) ~= "string" then return nil end
    local parts = {}
    for part in (preImage .. "\030"):gmatch("(.-)\030") do parts[#parts + 1] = part end
    if #parts < 11 then return nil end
    return table.concat(parts, "\030", 5, #parts - 6)
end

-- Call this on every path that drops a row for good. A recovered row needs no note: its mail is
-- marked as rebuilt.
function RC.removed(store, row, key)
    if BBB.FIRST_OPEN ~= true then return end
    if type(BBB.LedgerRowLeft) == "function" then
        pcall(BBB.LedgerRowLeft, BBB, views.recordOf(store, row))
    end
    local native = RC.nativeOf(store, row, key)
    if native == nil then return end
    -- The seen entry still proves the sale; `RC.unseen` runs when that goes.
    if type(key) == "string" and type(store.seen) == "table" and store.seen[key] ~= nil then
        return
    end
    RC.lose(native, row)
end

-- The seen entry was the last proof of a sale whose row is already gone.
function RC.unseen(store, preImage, at)
    if BBB.FIRST_OPEN ~= true or not validSafeInteger(at) or RC.holds(store, preImage) then
        return
    end
    RC.lose({ at = at, subject = RC.subjectOf(preImage) }, nil)
end

-- Every row store of this character, or nil if any one cannot be read: a mail rebuilt from partial
-- evidence would stand beside its own row once the rest reads again.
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

function RC.detailsOf(store, row)
    local ordinal, at, kind, _, character, itemName = decodeRow(store, row)
    if ordinal == nil or kind ~= RC.KIND then return nil end
    local buyer = decoded[11] == LEDGER_FLAG_BUYER
    return { invoiceType = buyer and "buyer" or "seller", count = decoded[6],
        itemId = decoded[4], itemName = itemName, moneyCopper = decoded[10],
        occurrence = decoded[13], observedAt = at, preImage = store.keys[ordinal],
        character = character }
end

-- An invoice is only uploaded with a realm name, and so is a recovered row.
function RC.uploadable(self)
    return RC.schema(self) >= RC.SCHEMA and self:CollectionGeneration() ~= nil
        and guardedSelf(self, "GetUploadRealmName") ~= nil
end

--- Store one auction mail that no row accounts for. `details`: `invoiceType`, `count`, `itemId?`,
--- `itemName?`, `moneyCopper` (a sale's only), `occurrence`, `observedAt` (when it was taken) and
--- `preImage`. Returns true, with "held" where it is already kept, or false and the reason.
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

--- Move the waiting rows to the upload store once the desktop app can read them; a row it refuses
--- keeps waiting. Returns how many moved.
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
        if details and not RC.fallen(details.character) then
            ok, done = pcall(self.RecordLedgerObservation, self, RC.KIND, details)
        end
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

-- `stamped` is for a `<name>-<realm>` value, which also names a realm.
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
-- and any other jump is rows that left, but behind a row whose day was joined (MT.joinDays), whose
-- entries still stand for them. A recovered row is stamped with its mail's take and
-- dates nothing; rows after a gap that are all recovered date nothing the store kept, save in
-- a store that never lost a row: one era, from its first ordinal.
function RC.horizonOf(store, lists)
    local previous, gap, from, lost = nil, true, nil, false
    local joined, before = validSafeInteger(store.joined) and store.joined or 0, 0
    for _, list in ipairs(lists) do
        local rows, carried = list[1], list[2]
        local first = true
        for i = 1, #rows do
            local row = rows[i]
            local ordinal = type(row) == "table" and row[1] or nil
            if validSafeInteger(ordinal) and validSafeInteger(row[2]) then
                if (previous ~= nil and ordinal ~= previous + 1 and ordinal ~= 1 and before >= joined)
                    or (previous == nil and ordinal ~= 1)
                    or (first and not carried and previous ~= nil and ordinal ~= 1) then
                    gap, lost = true, true
                end
                first = false
                previous, before = ordinal, row[2]
                local _, _, kind = decodeRow(store, row)
                if gap and kind ~= RC.KIND then from, gap = row[2], false end
            end
        end
    end
    if gap and previous ~= nil and (lost or #lists > 1) then return math.huge end
    return from
end

--- What the ledger knows about auction mail, for MailHistory.lua; empty if any store cannot be
--- read. `natives` are the mails already accounted for: invoice rows, seen sales with no row,
--- purchases by the addon's button and notes of removed rows. `horizon` is when the record
--- starts, and `lostThrough` the time up to which a removed row may have booked any mail.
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
-- filter: it is a claim about the client, not about a range. Its `trades` leaves out what a merchant
-- sold, as the Dashboard's cards do.

local function summableCopper(value)
    if not validCopper(value) then return 0 end
    return value
end

local function hasFlag(flags, bit)
    local value = tonumber(flags) or 0
    return math.floor(value / bit) % 2 == 1
end

--- A row's money. `sale`, `purchase`, `cost` and `mailed` are what it adds to the totals, and
--- `cost` can be negative; `shown`, `feeShown` and `netShown` are its own columns, never negative,
--- because `FormatMoney` refuses that. A post's or cancel's gross is the asking price, which nobody
--- paid, so only its fee and deposit count. A sale is credited with the deposit its mail returned,
--- as the website does.
local function rowMoney(kind, grossCell, feeCell, depositCell, attachedCell, flags)
    local gross = summableCopper(grossCell)
    local fee = summableCopper(feeCell)
    local deposit = summableCopper(depositCell)
    local attached = summableCopper(attachedCell)
    local sale, purchase, cost, mailed = 0, 0, 0, 0
    local shown, feeShown, netShown = gross, 0, 0
    local returned = 0
    if kind == "sale_invoice_observed" then
        if hasFlag(flags, LEDGER_FLAG_BUYER) then
            purchase = gross
            netShown = gross
        else
            sale = gross
            -- The mail's money beyond the bid less the cut is the returned deposit.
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
        -- A rebuilt purchase has no price, and nothing stands in for one.
        shown = 0
        if not hasFlag(flags, LEDGER_FLAG_BUYER) then
            sale = attached
            netShown = attached
        end
    elseif kind == "vendor_sale_observed" then
        sale = gross
        netShown = gross
    elseif kind == "post_observed" then
        cost = deposit
        feeShown = deposit
        netShown = deposit
    elseif kind == "cancel_observed" then
        -- The totals net the refund against the cost; the row shows both.
        cost = fee - deposit
        feeShown = fee
        netShown = deposit
        returned = deposit
    elseif kind == "mail_sent_observed" then
        -- Gold mailed away buys nothing, even when it pays a COD. A COD amount is only asked for,
        -- so the row shows the gold attached.
        mailed = attached
        shown = attached
        netShown = attached
    else
        -- A craft moves no money.
        shown = 0
    end
    if netShown < 0 then netShown = 0 end
    return sale, purchase, cost, mailed, shown, feeShown, netShown, returned
end

--- Nil for a row with neither name nor id, which belongs to no item.
local function itemKeyOf(itemName, itemId)
    if type(itemName) == "string" and itemName ~= "" then return itemName end
    if itemId ~= nil then return "i:" .. itemId end
    return nil
end

--- A row's figures, kept while the row and its names are unchanged and shared by every summary:
--- read it, never write to it. The cache is keyed weakly by the row, because a field on the row
--- itself would be saved to disk.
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
        -- A post whose deposit the client did not state: unknown, where `fee` reads 0.
        depositUnread = kind == "post_observed" and decoded[9] == nil or nil,
    }
    views.records[held] = { record = record, packed = held[3], charIdx = decoded[3],
        nameIdx = decoded[5] }
    return record
end
views.recordOf = summaryRowOf

-- A craft is stored under its recipe's name ("Smelt Bronze"), and the pages count it for what it made: its row
-- goes by the name that another row (`names`, by item id) or the client gives that item, else by the id alone.
-- Kept beside the row's own record until the name moves.
views.crafts = setmetatable({}, { __mode = "k" })
local function byProduct(row, names)
    if row.kind ~= "craft_observed" or row.itemId == nil then return row end
    local name = names[row.itemId]
    if not name then
        local items = rawget(_G, "C_Item")
        name = BBB.PlainValue(BBB.ClientCall(type(items) == "table" and items.GetItemNameByID or nil, row.itemId))
        if type(name) ~= "string" or name == "" then name = guardedSelf(BBB, "SavedItemName", row.itemId) end
    end
    local made = views.crafts[row]
    if made == nil or made.itemName ~= name then
        made = {}
        for key, value in pairs(row) do made[key] = value end
        made.itemName, made.itemKey = name, itemKeyOf(name, row.itemId)
        views.crafts[row] = made
    end
    return made
end

--- Totals over the rows `filter` admits (`kind`, `character`, `since`, and `living` for all but a
--- dead Hardcore character's). A `limit` is ignored, because a total over part of the rows would be
--- wrong. `classes` ignores the filter: it says what this client has ever recorded. The records in
--- `rows` are shared: read them, never write.
function BBB:LedgerSummary(filter)
    if type(filter) ~= "table" then filter = nil end
    local kind = filter and filter.kind or nil
    local character = filter and filter.character or nil
    local since = filter and tonumber(filter.since) or nil
    local living = filter and filter.living == true

    local out = {
        rows = {}, storedRows = 0,
        sales = 0, purchases = 0, fees = 0, mailed = 0, net = 0, depositsBack = 0,
        classes = {}, itemsByKey = {}, characters = {},
    }
    local charNet, charOrder = {}, {}

    -- Every row on record, and the name each item has on them; none for an item with two, whose versions they are.
    local read, names = {}, {}
    local function gather(from, list)
        for i = 1, #list do
            local row = summaryRowOf(from, list[i])
            read[#read + 1] = row
            if row and row.itemId and row.itemName and row.kind ~= "craft_observed" then
                local held = names[row.itemId]
                names[row.itemId] = (held == nil or held == row.itemName) and row.itemName or false
            end
        end
    end

    local function take(row)
        out.storedRows = out.storedRows + 1
        if row.sale > 0 then out.classes.sales = true end
        local bought = row.purchase > 0 or (row.kind == RC.KIND and row.buyer)
        if bought then out.classes.purchases = true end
        if row.sale > 0 or bought and row.kind ~= "vendor_purchase_observed" then out.classes.trades = true end
        if row.fee > 0 or row.returned > 0 then out.classes.fees = true end
        if row.mailed > 0 then out.classes.mailed = true end
        if (kind == nil or row.kind == kind)
            and (character == nil or row.character == character)
            and (since == nil or row.at >= since)
            and not (living and RC.fallen(row.character)) then
            out.rows[#out.rows + 1] = row
            out.sales = out.sales + row.sale
            out.purchases = out.purchases + row.purchase
            -- `fees` is net of returned deposits; `depositsBack` lets a page say why it differs
            -- from the rows.
            out.fees = out.fees + row.cost
            out.depositsBack = out.depositsBack + row.returned
            out.mailed = out.mailed + row.mailed
            local key = row.itemKey
            if key ~= nil then
                local item = out.itemsByKey[key]
                if item == nil then
                    item = {
                        key = key, itemName = row.itemName,
                        inQty = 0, outQty = 0, grossIn = 0, grossOut = 0, net = 0, saleQty = 0, saleGross = 0,
                    }
                    out.itemsByKey[key] = item
                end
                local qty = row.qty or 0
                if row.sale > 0 then
                    item.outQty, item.grossIn = item.outQty + qty, item.grossIn + row.sale
                    -- Auction sales only: a vendor's price would lower the average.
                    if row.kind == "sale_invoice_observed" then
                        item.saleQty = item.saleQty + qty
                        item.saleGross = item.saleGross + row.sale
                    elseif row.kind ~= RC.KIND then
                        item.vendorSold = true
                    else
                        -- Sold at auction at a price the rebuilt row does not have.
                        item.unpricedSale = true
                    end
                end
                if bought then
                    item.inQty, item.grossOut = item.inQty + qty, item.grossOut + row.purchase
                end
                -- The id its rows agree on; two under one name (quality tiers) are neither.
                if item.itemId == nil then
                    item.itemId = row.itemId
                elseif row.itemId ~= nil and item.itemId ~= row.itemId then
                    item.itemId = false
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

    -- Each row is read through the store that holds its names.
    local localHeld = readLocal(self)
    if localHeld then gather(localHeld, localHeld.rows) end
    local store = readableStore(self)
    if store then
        gather(store, priorList(store) or {})
        gather(store, store.rows)
    end
    local waiting = RC.peek()
    if waiting then gather(waiting, waiting.rows) end
    for i = 1, #read do take(byProduct(read[i], names)) end
    if out.storedRows == 0 then return out end
    out.net = out.sales - out.purchases - out.fees - out.mailed

    for _, item in pairs(out.itemsByKey) do
        -- The player's own average, never a market price; nil where nothing sold at auction.
        if item.saleQty > 0 then
            item.average = math.floor(item.saleGross / item.saleQty)
        end
        item.saleQty, item.saleGross = nil, nil
    end
    for i = 1, #charOrder do
        out.characters[i] = { character = charOrder[i], net = charNet[charOrder[i]] }
    end
    -- By size, so that a leftover character with one row does not push the one being played off the
    -- list.
    table.sort(out.characters, function(a, b)
        local av, bv = a.net, b.net
        if av < 0 then av = -av end
        if bv < 0 then bv = -bv end
        if av == bv then return a.character < b.character end
        return av > bv
    end)

    return out
end

-- ── The press record ────────────────────────────────────────────────────────
--
-- Which of the addon's presses bought each purchase row, for LedgerProfit.lua: the row itself
-- cannot say, since the desktop app's reader holds it to its cells.

-- The most purchases the press record names; the SavedVariables budget reads it off this
-- declaration.
local MAX_LEDGER_PRESS_TAGS = 2000

-- The presses a purchase row may name, by their code in the press record.
PF.PRESSES = { "shopping", "watch", "watch_deals", "market_deals" }
PF.KEY = "ledgerPress"
PF.SHAPE = 1
PF.parsed = {}
PF.PRESS_CODE = {}
for code, press in ipairs(PF.PRESSES) do PF.PRESS_CODE[press] = code end

-- Which button bought each purchase row: `<at>:<ordinal>:<code>;...`, oldest first. The time is
-- needed because every store and era numbers its rows from 1. The desktop app does not read it, and
-- a record of another shape is never written over.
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

-- Parsed once per string; a malformed entry is skipped.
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

-- Past the cap the oldest entry leaves.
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

-- For tests: the rows the desktop app would send now, by its own rules.
BBB._seams.LedgerDrainSet = function()
    local out = {}
    if not syncAllowed(BBB) then return out end
    local store, isLocal = peekStore(BBB)
    -- The app sends the local store by rules of its own (`sync/older_ledger.rs`).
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

-- Counts and switches for the pages and `/bbb tasks`. With no account in force (`localOnly`) they
-- describe the local store, else the signed-in one. `localRefused` is refused sales still waiting
-- plus rows lost for good.
function BBB:LedgerState()
    local store, isLocal = peekStore(self)
    if store and not isLocal then maintain(self, store) end
    local isStandalone = standalone(self)
    local localOnly = isStandalone or not self:CollectionGeneration()
    local localHeld = readLocal(self)
    local localRows, localRefused = 0, 0
    if localHeld then
        localRows = #localHeld.rows
        localRefused = refusedRowCount(localHeld)
    end
    -- Older rows share the cap but are never sent. A store still scoped to another account is all
    -- history until the next row is written.
    local prior = 0
    local readable, current = readableStore(self)
    if readable then
        local held = priorList(readable)
        prior = held and #held or 0
        if not current then prior = prior + #readable.rows end
    end
    -- The local store counts against its own cap, so other rows are left out here.
    local rows = localOnly and localRows or prior
    if store and not isLocal then rows = rows + #store.rows end
    local overflowSent, overflowLost, overflowAt, unsummedAt = 0, 0, nil, nil
    -- A store still scoped to another account is read as it stands.
    if readable and not localOnly then
        overflowSent, overflowLost, overflowAt = GONE.all(readable)
        unsummedAt = GONE.unsummed(readable)
    end
    return {
        rows = rows,
        priorRows = prior,
        overflowSent = overflowSent,
        overflowLost = overflowLost,
        overflowAt = overflowAt,
        unsummedAt = unsummedAt,
        unkeyable = tonumber(self.ledgerUnkeyableObservations) or 0,
        capacity = localOnly and localCap() or queueCap(),
        retainDays = BBB.StoredBound(BBB.LEDGER_RETAIN_DAYS, 90),
        enabled = laneEnabled(),
        standalone = isStandalone,
        localOnly = localOnly,
        localRows = localRows,
        localCapacity = localCap(),
        localRefused = localRefused,
        localNearFull = localOnly
            and localRows >= math.ceil(localCap() * LOCAL_WARN_SHARE) or false,
    }
end

--- A number that moves whenever `BBB:LedgerSummary` or `BBB:LedgerState` may answer differently, so
--- an open page repaints only then. A new switch or cap that those two read must be compared here too,
--- as the sharing switch is, which the pages speak of.
function BBB:LedgerRevision()
    local store, isLocal = peekStore(self)
    if store and not isLocal then maintain(self, store) end
    local held = readLocal(self)
    local readable, current = readableStore(self)
    local prior = readable and priorList(readable) or nil
    local lane, generation, alone = laneEnabled(), self:CollectionGeneration(), standalone(self)
    local localRows = held and held.rows or nil
    local rows = readable and readable.rows or nil
    local mark = views
    local consent, queue, kept = syncAllowed(self), queueCap(), localCap()
    local retain = BBB.StoredBound(BBB.LEDGER_RETAIN_DAYS, 90)
    if mark.consent ~= consent or mark.queue ~= queue or mark.kept ~= kept or mark.retain ~= retain then
        mark.consent, mark.queue, mark.kept, mark.retain = consent, queue, kept, retain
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

-- ── The local store's clear ─────────────────────────────────────────────────
--
-- Only the player's own confirmed press may call this.

--- How many rows `BBB:LedgerLocalClear(before)` would remove. A row with no readable date counts
--- only when everything is cleared (`before` nil).
function BBB:LedgerLocalClearCount(before)
    local store = readLocal(self)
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

--- Remove the local rows from before `before`, or all for nil. The seen and refused sets stay, so
--- an invoice still in the mailbox is not booked again. Returns true and how many, or false.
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

-- ── Item flow: where items came from and went ───────────────────────────────
--
-- A store of its own, so that no item row can push out a money row. It is written only while its
-- own switch in the desktop app is on, and rows leave once uploaded. A row is `{ ordinal, at, cells
-- }`; the cells are kind, basis, character, item, name, quantity, sub-code, source or quest id,
-- counterparty kind, copper, and a merged loot row's count and last time.

if BBB.ITEM_FLOW_ENABLED == nil then BBB.ITEM_FLOW_ENABLED = true end

BBB.ITEM_FLOW_QUEUE_MAX = BBB.ITEM_FLOW_QUEUE_MAX or 1500

local MAX_ITEM_FLOW_ROWS = 2000

-- On players' disks, so never renumber one; `savedvars/character_db/ledger.rs` holds the same
-- tables. 1 to 8 belong to the money rows.
local IF = {
    KEY = "itemFlow",
    KIND_CODES = {
        loot_observed = 9,
        item_received_observed = 10,
        item_given_observed = 11,
        item_removed_observed = 12,
    },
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
    -- Fishing and unknown sources have neither id nor name.
    NAMED_SOURCES = { creature = true, object = true, item = true, quest = true, salvage = true },
    CELLS = 12,
    MAX_ITEM_FLOW_NAMES = 256,
    MAX_QTY = 1000000,
    MAX_LOOT_COUNT = 100000,
    -- How long one source's loot of one item keeps adding to the same row.
    MERGE_SECONDS = 3600,
    -- Rows this session may still add to. The game writes the file only at a reload, logout or
    -- exit, so the desktop app never sees a row before its last change; rows loaded from disk are
    -- never changed.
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

-- Call this when any row leaves, or a merge would write into a removed row.
function IF.forget(store)
    IF.merges = {}
    IF.mergeStore = store
end

function IF.floor(self)
    if type(self.ItemHistoryCaptureFloor) ~= "function" then return 0 end
    local ok, floor = pcall(self.ItemHistoryCaptureFloor, self)
    if not ok or type(floor) ~= "number" or floor < 0 or floor ~= math.floor(floor) then
        return 0
    end
    return floor
end

-- On a change of account the rows are dropped, since no page shows them and they could never be
-- sent; `IF.keep` first notes the removals. Damage to `nextOrdinal` or `rows` refuses the write,
-- and the rest is reset.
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

-- The store as it stands, also one of an earlier sign-in or with none in force.
function IF.held()
    if not laneEnabled() then return nil end
    local db = characterDb()
    local store = db and db[IF.KEY]
    if type(store) ~= "table" or type(store.rows) ~= "table" or type(store.chars) ~= "table"
        or type(store.names) ~= "table" then
        return nil
    end
    return store
end

function IF.peek(self)
    local store = IF.held()
    local generation = store ~= nil and self:CollectionGeneration() or nil
    if not generation or store.generation ~= generation then return nil end
    return store
end

-- As `BBB:ReleaseRulesetLedgerBinding`, for this store's own market.
function BBB:ReleaseRulesetItemFlowBinding() releaseBinding(self, IF.peek(self)) end

-- Uploaded, or recorded before the player shared item history, so it will never be sent.
function IF.spent(store, row, floor)
    if type(row) ~= "table" then return true end
    local ordinal, at = row[1], row[2]
    if not validSafeInteger(ordinal) or not validSafeInteger(at) then return true end
    return ordinal <= (tonumber(store.uploadedThru) or 0) or at <= floor
end

-- Walks the rows only when the oldest is done, because the oldest always finishes first.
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

-- 0 for a row that cannot be read.
function IF.kindOf(row)
    local packed = type(row) == "table" and row[3] or nil
    return type(packed) == "string" and tonumber(packed:match("^(%d+),")) or 0
end

-- A full queue gives up the oldest row of its most common kind, so a flood of mail cannot push out
-- loot and removals.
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

-- Every row given up here is lost, because uploaded rows have already left.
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
        -- An object's name could be another player's, so only its id is kept.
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
        -- Selling to a vendor and handing in a quest are recorded as other kinds.
        if not received and who == "npc" then return nil end
        local copper = d.proceedsCopper
        if received then copper = d.costCopper end
        if copper ~= nil then
            -- A move between the player's own characters carries no money.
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

-- Drops a row that breaks the desktop app's rules, and never repairs one.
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

-- Add a loot to the open row for the same source and item, or return nil and the key a new row
-- opens under. A row already uploaded is never changed.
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

--- Recording needs the item history switch on in the desktop app and an app that reads ledger
--- schema 2. Unlike the ledger, nothing is recorded without them.
function BBB:ItemFlowArmed()
    return laneEnabled() and switchOn(BBB.ITEM_FLOW_ENABLED)
        and self:CollectionGeneration() ~= nil
        and IF.granted(self)
        and IF.helperSchema(self) >= 2
end

--- The one way into the item store. `details` has `basis`, `itemId`, `qty` and, per kind, `source`
--- (loot), `via` with `from` and `costCopper?` (received), `via` with `to` and `proceedsCopper?`
--- (given), or `reason` and `quest?` (removed). Never pass another character's name: `from` and
--- `to` are kinds. Returns true, with "merged" for a loot added to an open row, or false and the
--- reason.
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
    -- Before the store: a change of account keeps removals only while the character has a name.
    local character = playerName()
    if not character then return false, "store_unreadable" end
    guardedSelf(self, "SealHardcoreFile")
    local store = IF.store(self)
    if not store then return false, "store_unreadable" end
    IF.maintain(self, store)
    -- The desktop app could never send a row with no market (CN, or WoW Forever's Hardcore while it
    -- is shut), so none is written.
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
-- Average costs replay every removal, so losing one with its uploaded row would change them. On
-- Retail and WoW Forever `ledgerLeft` keeps `<at>:<itemId>:<qty>:<via>;...`, oldest first; `via` is
-- 1 for mail, 2 for a trade, 3 and 4 for the goods of a letter sent and of one that came back, once
-- the mail history has let it go, and 0 for anything else. The desktop app does not read it.
local MAX_LEDGER_LEFT_ROWS = 2000
IF.LEFT_KEY = "ledgerLeft"
IF.LEFT_SHAPE = 1
IF.LEFT_VIA = { mail = 1, trade = 2, letter = 3, back = 4 }
IF.LEFT_WORD = { "mail", "trade", "letter", "back" }
IF.leftParsed, IF.leftWrites = {}, 0

function IF.leftShaped(held)
    return type(held) == "table" and held.v == IF.LEFT_SHAPE and type(held.rows) == "string"
end

-- With `create`, a record another character's copied file brought is replaced.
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

-- Parsed once per string; a malformed entry is skipped.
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

-- `gone`, each `{ at, itemId, qty, via }`, after what the record holds.
function IF.keepLeft(gone)
    local held = #gone > 0 and IF.left(true) or nil
    if held == nil then return end
    local list = {}
    local kept = IF.leftEntries(held).list
    for i = 1, #kept do list[i] = kept[i] end
    for _, each in ipairs(gone) do
        list[#list + 1] = ("%.0f:%.0f:%.0f:%d"):format(each.at, each.itemId, each.qty,
            IF.LEFT_VIA[each.via] or 0)
    end
    local from = #list > MAX_LEDGER_LEFT_ROWS and #list - MAX_LEDGER_LEFT_ROWS + 1 or 1
    held.rows = table.concat(list, ";", from)
    IF.leftWrites = IF.leftWrites + 1
end

-- Call this before rows leave the item store. Only this character's removals are kept.
function IF.keep(store, rows)
    if BBB.FIRST_OPEN ~= true then return end
    local live = BBB.KeptOwner()
    if live == nil then return end
    local gone = {}
    for i = 1, #rows do
        local record = IF.decode(store, rows[i])
        if record ~= nil and (record.kind == "item_removed_observed"
            or record.kind == "item_given_observed")
            and BBB.KeptStanding(record.character, live) == "mine" then
            gone[#gone + 1] = record
        end
    end
    IF.keepLeft(gone)
end

-- This character's item-flow rows that say units left its bags with no money: salvaged, opened,
-- handed in, destroyed, or given away by mail or trade; first those whose rows have left the
-- store, from the record kept of them, and there the letters the mail history let go. What left the
-- bags counts whatever the sign-in: `IF.store` keeps an earlier one's rows only at the next event.
function IF.leaves(live)
    local out = {}
    local held = IF.left(false)
    if held ~= nil and (live == nil or BBB.KeptStanding(held.owner, live) == "mine") then
        for _, entry in ipairs(IF.leftEntries(held).records) do
            out[#out + 1] = { at = entry.at, itemId = entry.itemId, qty = entry.qty,
                via = entry.via }
        end
    end
    local store = IF.held()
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

-- ── A Hardcore character on a normal realm ──────────────────────────────────
--
-- A dead Hardcore character can move to another ruleset, and this file with it. It starts a new record
-- there, and what it traded before is never sent as that realm's (docs/game-versions.md). Those rows
-- stay readable under the character's name with a tag, which makes them another's wherever a name is
-- asked.
RC.FALLEN = " (Hardcore)"

function RC.fallen(name)
    return type(name) == "string" and name:sub(-#RC.FALLEN) == RC.FALLEN
end

-- The mark this session found: the id of the Hardcore realm that the file was last saved on, or nil. What
-- a logout writes is for the next one.
function RC.marked()
    local db = RC.mark == nil and characterDb() or nil
    if db then RC.mark = type(db.hardcore) == "number" and db.hardcore end
    return RC.mark or nil
end

--- Whether the character is still on the realm that was Hardcore when it last left.
function BBB:WasHardcoreHere()
    local id = RC.marked()
    return id ~= nil and id == guardedSelf(self, "RegionRealmId")
end

-- Whether a marked file is on another realm, `market` is a normal one, and nothing has sealed it yet. Its
-- rows may be a Hardcore character's, so they wait.
function RC.undecided(self, market)
    return RC.marked() ~= nil and not BBB.IsHardcoreRealm(market.realm) and not self:WasHardcoreHere()
end

-- A yes that is late comes within seconds of the login.
RC.LATE_SECONDS = 60

function RC.clock()
    local now = BBB.PlainValue(BBB.ClientCall(_G.GetTime))
    return type(now) == "number" and now or nil
end

--- At a logout. A yes first heard now marks nothing. A session that heard only no, and for longer than a
--- yes is late, takes a wrong mark back.
function BBB:NoteHardcoreFile()
    local db, now = characterDb(), RC.clock()
    if db == nil or (RC.heard == nil and not self:WasHardcoreHere()) then return end
    local denied = guardedSelf(self, "ForeverRulesetNormal") == true
    if RC.heard ~= nil then
        if not denied and (now == nil or now ~= RC.heardAt) then db.hardcore = RC.heard end
    elseif denied and now and RC.since and now - RC.since >= RC.LATE_SECONDS then
        db.hardcore = nil
    end
end

--- Asked at the login and before a trade is booked. The game can fail to say Hardcore for a moment, and
--- a seal cannot be undone: only a plain no on another realm seals, in a session that heard no yes.
--- `RC.heard` is the realm of that yes, `RC.heardAt` when it first came.
function BBB:SealHardcoreFile()
    local db, here, now = characterDb(), guardedSelf(self, "RegionRealmId"), RC.clock()
    RC.since = RC.since or now
    if guardedSelf(self, "ForeverRulesetHardcore") == true then
        RC.heard, RC.heardAt = here or RC.heard, RC.heardAt or now
        return
    end
    if RC.marked() == nil or RC.heard ~= nil or here == nil or self:WasHardcoreHere()
        or guardedSelf(self, "ForeverRulesetNormal") ~= true then
        return
    end
    -- The next capture says whose the recipes are.
    if type(db.professions) == "table" then db.professions.identity = nil end
    -- No page shows these, and they could never be sent.
    db[IF.KEY] = nil
    IF.forget(nil)
    -- The second is Mail.lua's: another's is replaced, never booked.
    for _, key in ipairs({ IF.LEFT_KEY, "heldInvoices" }) do
        local held = db[key]
        if type(held) == "table" and type(held.owner) == "string" and not RC.fallen(held.owner) then
            held.owner = held.owner .. RC.FALLEN
        end
    end
    for _, key in ipairs({ "ledger", LOCAL_LEDGER_KEY, RC.KEY }) do
        local chars = type(db[key]) == "table" and db[key].chars or nil
        for i, who in pairs(type(chars) == "table" and chars or {}) do
            if type(who) == "string" and not RC.fallen(who) then chars[i] = who .. RC.FALLEN end
        end
    end
    local store = db.ledger
    if type(store) == "table" then
        startEra(store, store.generation)
        -- The Dashboard's month begins again as well.
        if type(store.gone) == "table" then store.gone.sums, store.gone.before = "", nil end
    end
    RC.mark, db.hardcore = false, nil
    -- Nor is any mail taken until now booked as a sale made here.
    local at = addonClock(self)
    if at then RC.bar(math.floor(at)) end
    views.n = views.n + 1
end

-- For tests: the current item rows, decoded, oldest first.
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

-- For tests.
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

-- What LedgerProfit.lua (Retail and WoW Forever) takes at load: the press behind each purchase
-- row, the removals the item-flow record names with a mark that moves whenever one may have
-- changed, the way to keep more beside them, the clock, and whether a name is one a row can hold.
BBB._ledgerShared = {
    presses = function() return PF.entries(PF.record(false)).map end,
    leaves = function(live) return IF.leaves(live) end,
    leavesMark = function()
        local store, held = IF.held(), IF.left(false)
        return tostring(store and store.nextOrdinal) .. "/" .. tostring(held and #held.rows) .. "/" .. IF.leftWrites
    end,
    keepLeft = function(gone) IF.keepLeft(gone) end,
    clock = function() return addonClock(BBB) end,
    nameFits = function(name) return wireText(name, MAX_LEDGER_ITEM_NAME_UNITS) end,
}
