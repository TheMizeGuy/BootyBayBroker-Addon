-- Locations.lua — per-location capture and coverage verdicts.
--
-- Banks WHERE this character's stock is, as nine blocks per character, each with its
-- own coverage verdict, clock and rows, so the website's move solver can tell "nothing
-- there" from "we could not look".
--
-- CONSENT FIRST: every entry point returns early unless
-- BBB:CharacterCollectionAllowed(region) holds (as Collectors.lua's
-- EnsureCharacterEntry). The delivered settings map only NARROWS inside that grant.
-- Core:ApplyCollectionPolicy clears `db.global.locations` whole on either character
-- revocation arm.
--
-- Captured: `bags`, `equipped`, `bank`, `reagent_bank`, `warband_bank`, `auctions` (a
-- re-read of OwnedAuctions.lua's ledger), `mail` (a re-read of Mail.lua's attachment
-- sweep, owner 2026-09-25; it stays LOCAL: the helper still sends the `mail` block
-- without rows, savedvars_locations.rs), and `unknown` for rows the container map
-- could not attribute. `guild_bank` is always present (the block set is complete or
-- refused) and never carries rows: guild-bank contents stay deferred (ESC-04), and no
-- guild-bank read or tab query is ever issued.
--
-- Store shape, the desktop parser's contract (savedvars_locations.rs):
--   BootyBayBrokerDB.global.locations["<REGION>/<normalizedRealm>/<name>"] = {
--     at = <server seconds>, ordinal = <monotonic per generation>,
--     collectionGeneration = <the grant this was captured under>,
--     identity = { region, realm, normalizedRealm, name, gameVersion },
--     settings = { version = <int>, map = { <the eight switchable locations> } },
--     blocks = { { loc, cov, at, trunc, scope, amb = { <ids> }, ambRows,
--                  ambTrunc, rows = { {id, variant, qty}, … } }, … } }
-- Rows are NUMERIC triples (the helper composes `i:<id>[:<variant>]`): string keys
-- would add fresh constants to a file near PUC 5.1's ceiling. Collectors.lua's
-- AGGREGATE BUDGET block bills these terms.
--
-- Every client call is feature-detected and pcall'd; every `for` bound goes through
-- Containers.lua's ceilings.

local _, BBB = ...

local Locations = {}
BBB.Locations = Locations

-- The closed location vocabulary. The ORDER is the desktop's `LOCATION_KINDS` and the
-- server's `PLAN_LOCATION_KINDS`: completeness counts nine names, and the settings
-- hash walks the first eight.
local LOCATION_KINDS = {
    "bags", "equipped", "bank", "reagent_bank", "warband_bank",
    "mail", "auctions", "guild_bank", "unknown",
}

-- The eight SWITCHABLE locations (`unknown` is an outcome, not a place).
local SETTING_LOCATIONS = {
    "bags", "equipped", "bank", "reagent_bank", "warband_bank",
    "mail", "auctions", "guild_bank",
}

-- The two coverage verdicts that may carry rows or a clock. The others are
-- `not_observed`, `unsupported` (a statement about the client) and `disabled` (the
-- applied settings map's answer).
local OBSERVING = { observed = true, partial = true }

-- The scope a `warband_bank` block's stock belongs to, rather than the capturing
-- character's.
local ACCOUNT_SCOPE_KEY = "account"

-- The default map: everything on but the guild bank (a third party's property, so
-- opt-in). Used until a delivered map is accepted.
local DEFAULT_SETTINGS_VERSION = 1
local function defaultSettingsMap()
    local map = {}
    for _, location in ipairs(SETTING_LOCATIONS) do
        map[location] = (location ~= "guild_bank")
    end
    return map
end

-- Equipped slots: nineteen on every supported client. No client publishes a count;
-- INVSLOT_LAST_EQUIPPED is consulted where present, bounded either way.
local EQUIPPED_SLOTS = 19
local MAX_EQUIPPED_SLOTS = 40

-- Retail's reagent-bank container id, a fallback for a global without a usable value.
-- The reagent bank is derived by callability, never pinned per flavor, so a client
-- that re-exposes one reports it.
local REAGENT_BANK_FALLBACK = -3

-- ── Bounds ──────────────────────────────────────────────────────────────────
-- Read through BBB.StoredBound at call time, so no `for` bound can be NaN and the
-- Collectors.lua budget bills the live value.

-- Bounds a RECORD (all nine blocks' rows), not one sweep; see fitToKeyCap.
local function keyCap()
    return math.max(0, math.floor(BBB.StoredBound(BBB.LOCATIONS_MAX_KEYS_PER_CHARACTER, 3000)))
end

local function characterCap()
    return math.max(1, math.floor(BBB.StoredBound(BBB.LOCATIONS_MAX_CHARACTERS, 20)))
end

local function ambiguousCap()
    return math.max(0, math.floor(BBB.StoredBound(BBB.LOCATIONS_MAX_AMBIGUOUS_KEYS, 64)))
end

local function rowsPerTick()
    return math.max(1, math.floor(BBB.StoredBound(BBB.LOCATIONS_ROWS_PER_TICK, 500)))
end

local function workBudgetMs()
    return math.max(0, BBB.StoredBound(BBB.LOCATIONS_WORK_BUDGET_MS, 2))
end

-- The wire's integer bounds: the desktop drops a row outside them, so the writer
-- refuses it and costs one row rather than the block.
local MAX_ITEM_ID = 9999999
local MAX_ITEM_VARIANT = 99999
local PG_INT4_MAX = 2147483647

local function safeInteger(value, lo, hi)
    local n = tonumber(value)
    if not n or n ~= n or n ~= math.floor(n) then return nil end
    if n < lo or n > hi then return nil end
    return n
end

-- ── Clocks ──────────────────────────────────────────────────────────────────
-- The frame clock for the work budget (immune to time syncs); the server clock for
-- wire stamps. Inventory.lua's nowSeconds/ServerNow split.
local function frameSeconds()
    local get = _G.GetTime
    if type(get) == "function" then
        local ok, value = pcall(get)
        local n = tonumber(ok and value)
        if n and n == n then return n end
    end
    local time = _G.time
    if type(time) == "function" then
        local ok, value = pcall(time)
        local n = tonumber(ok and value)
        if n and n == n then return n end
    end
    -- No clock reads a constant: the sweep runs in one turn, slower to yield, never
    -- wrong.
    return 0
end

-- The work budget's clock in milliseconds, or nil: the client holds GetTime for the whole
-- frame, so only the profiling clock can see a turn's own elapsed time.
local function workClockMs()
    local clock = rawget(_G, "debugprofilestop")
    if type(clock) ~= "function" then return nil end
    local ok, value = pcall(clock)
    local n = tonumber(ok and value)
    if n and n == n then return n end
    return nil
end

local function serverNow(self)
    local ok, value = pcall(self.ServerNow, self)
    return safeInteger(ok and value, 1, 2 ^ 53 - 1)
end

-- ── The container read surface ──────────────────────────────────────────────
-- Containers.lua's contained read, resolved per walk (the client globals can be
-- replaced, by tests or another addon). A container claiming more slots than this
-- reads as one that did not answer.
local MAX_CONTAINER_SLOTS = 500

-- ── Module state ────────────────────────────────────────────────────────────
-- ALL character-scoped RAM state in ONE table, so claimStateFor resets it as a set (a
-- forgotten field is a bank belief surviving a character switch).
--   bankOpen / mailOpen — beliefs from the BANKFRAME_* / MAIL_* events; a turn that
--                         finds one false abandons that block's sweep.
--   inboxVouched        — a post-MAIL_SHOW MAIL_INBOX_UPDATE has landed this visit
--                         (the event also fires away from a mailbox).
--   blocks              — the nine blocks as last derived, seeded from the stored
--                         record so an unchanged block keeps its verdict and clock.
--   sweep               — an in-flight chunked sweep's job queue, or nil.
--   batch               — a MailAdapter collection batch is in flight: capture is
--                         suppressed and re-run once at the end.
--   settings            — the applied settings record, {version, map}.
--   rescanAt / rescanArmed / deferred — throttledCapture's leading-edge time,
--                         queued trailing capture, and owed triggers.
local state
local function freshState(owner)
    return {
        owner = owner,
        bankOpen = false,
        mailOpen = false,
        inboxVouched = false,
        blocks = nil,
        sweep = nil,
        batch = false,
        pendingAfterBatch = false,
        settings = nil,
        rescanAt = nil,
        rescanArmed = false,
        deferred = nil,
        -- Each block's widest read this session, the floor a later read is measured
        -- against (the bank's seeded from the stored width; OnLocationsBankOpened).
        widest = {},
        -- Per bank VISIT (cleared by OnLocationsBankOpened): the first bank-group read's
        -- frame time and the blocks installed (walkContainers' narrow-read refusal), and
        -- the visit's one re-read of a held-back read (armBankRecheck).
        bankFirstReadAt = nil,
        bankInstalled = {},
        bankRecheck = nil,
    }
end
state = freshState(nil)

-- A state no character owned yet is this character's own visit, named late: it is kept.
local function claimStateFor(key)
    if not key or key == state.owner then return end
    if state.owner == nil then
        state.owner = key
        return
    end
    state = freshState(key)
end

-- ── The consent gate ────────────────────────────────────────────────────────
-- One predicate for every entry point; it answers the region too, so callers cannot
-- re-read a different one.
local function grant(self)
    if type(self.GetUploadRegionKey) ~= "function" then return nil end
    local ok, region = pcall(self.GetUploadRegionKey, self)
    if not ok or not region then return nil end
    if type(self.CharacterCollectionAllowed) ~= "function" then return nil end
    local allowed
    ok, allowed = pcall(self.CharacterCollectionAllowed, self, region)
    if not ok or not allowed then return nil end
    return region
end

-- ── The applied settings map ────────────────────────────────────────────────
-- The server resolves per-location settings, the helper renders them into APP_INFO as
-- `locationSettings` (savedvars.rs location_settings_field), and this applies two
-- rules: the HIGHEST settingsVersion wins, and a block that is not self-consistent is
-- REJECTED (falling back to the last accepted map, then the default). The helper
-- already refuses to render a block whose sha256 does not describe its map, and it
-- hashes the record of what the addon APPLIED, so this side checks version,
-- completeness and hash SHAPE without a Lua sha256.
local function validSettingsBlock(block)
    if type(block) ~= "table" then return nil end
    local version = safeInteger(block.settingsVersion, 1, PG_INT4_MAX)
    if not version then return nil end
    local delivered = block.settingsMap
    if type(delivered) ~= "table" then return nil end
    local map = {}
    for _, location in ipairs(SETTING_LOCATIONS) do
        local value = delivered[location]
        if type(value) ~= "boolean" then return nil end
        map[location] = value
    end
    local hash = block.settingsHash
    if type(hash) ~= "string" or #hash ~= 64 or hash:find("[^0-9a-f]") then return nil end
    return { version = version, map = map }
end

local function deliveredSettings(self)
    local payload = self.appInfo
    if type(payload) ~= "table" then return nil end
    return validSettingsBlock(payload.locationSettings)
end

-- The settings this capture APPLIES, resolved per sweep (the helper can advance the
-- version mid-session).
local function appliedSettings(self)
    local delivered = deliveredSettings(self)
    local current = state.settings
    if delivered and (not current or delivered.version > current.version) then
        state.settings = delivered
        return delivered
    end
    if current then return current end
    state.settings = { version = DEFAULT_SETTINGS_VERSION, map = defaultSettingsMap() }
    return state.settings
end

Locations.appliedSettings = function(self) return appliedSettings(self or BBB) end

-- ── Block scaffolding ───────────────────────────────────────────────────────

local function emptyBlock(location)
    return {
        loc = location,
        cov = "not_observed",
        at = nil,
        trunc = false,
        scope = nil,
        amb = {},
        ambRows = nil,
        ambTrunc = false,
        rows = {},
    }
end

-- Seed the RAM block set from the stored record, carrying coverage and clock forward;
-- a record from another collection generation seeds nothing.
local function seedBlocks(self, key, generation)
    local blocks = {}
    for _, location in ipairs(LOCATION_KINDS) do blocks[location] = emptyBlock(location) end
    local stored = self:GlobalTable("locations")
    local record = stored and key and stored[key]
    if type(record) == "table" and record.collectionGeneration == generation
        and type(record.blocks) == "table" then
        for _, block in ipairs(record.blocks) do
            if type(block) == "table" and blocks[block.loc] then
                local carried = blocks[block.loc]
                carried.cov = block.cov
                carried.at = block.at
                carried.trunc = block.trunc and true or false
                carried.scope = block.scope
                carried.ambRows = block.ambRows
                carried.ambTrunc = block.ambTrunc and true or false
                if type(block.amb) == "table" then
                    for i, id in ipairs(block.amb) do carried.amb[i] = id end
                end
                if type(block.rows) == "table" then
                    for i, row in ipairs(block.rows) do carried.rows[i] = row end
                end
            end
        end
    end
    return blocks
end

local function blocksFor(self, key, generation)
    if not state.blocks then state.blocks = seedBlocks(self, key, generation) end
    return state.blocks
end

-- ── The row accumulator ─────────────────────────────────────────────────────
-- One per block walk. Rows are keyed by (id, variant), so two stacks of one item are
-- one row with a summed quantity. A slot whose variant the key format cannot represent
-- is counted under its BASE key and the key listed in `amb`: the count is certain, the
-- identity is not. Marking the block `partial` instead would make every Retail capture
-- partial (bonus-ID gear) and freeze logistics for reagents it never moves.
local Accumulator = {}
Accumulator.__index = Accumulator

local function newAccumulator(remaining)
    return setmetatable({
        keys = {},
        rows = {},
        ambiguous = {},
        ambiguousOrder = {},
        ambiguousRows = 0,
        ambiguousTruncated = false,
        truncated = false,
        remaining = remaining,
    }, Accumulator)
end

function Accumulator:noteAmbiguous(itemId, cap)
    self.ambiguousRows = self.ambiguousRows + 1
    if self.ambiguous[itemId] then return end
    if #self.ambiguousOrder >= cap then
        self.ambiguousTruncated = true
        return
    end
    self.ambiguous[itemId] = true
    self.ambiguousOrder[#self.ambiguousOrder + 1] = itemId
end

-- add(link, count, cap [, fallbackId]) -> whether the read was ATTRIBUTED to a key.
-- False means nothing could name the item (the caller lowers completeness); a row the
-- key cap refused was attributed and says so through `truncated`. `fallbackId` is the
-- id a slot answers before its link is cached (GET_ITEM_INFO_RECEIVED): read only
-- when the link named nothing, and counted under the base key with the variant
-- unknown.
function Accumulator:add(link, count, cap, fallbackId)
    local quantity = safeInteger(count, 1, PG_INT4_MAX)
    if not quantity then return false end
    local itemId, variant, representable = BBB.Containers.ParseItemLink(link)
    itemId = safeInteger(itemId, 1, MAX_ITEM_ID)
    if not itemId then
        itemId = safeInteger(fallbackId, 1, MAX_ITEM_ID)
        if not itemId then return false end
        variant, representable = nil, false
    end
    if not representable then
        self:noteAmbiguous(itemId, cap)
        variant = nil
    end
    variant = safeInteger(variant, 1, MAX_ITEM_VARIANT) or 0
    local key = itemId * (MAX_ITEM_VARIANT + 1) + variant
    local row = self.keys[key]
    if row then
        -- Clamped, not wrapped: a wrapped quantity is a plausible-looking lie.
        row[3] = math.min(row[3] + quantity, PG_INT4_MAX)
        return true
    end
    if self.remaining <= 0 then
        self.truncated = true
        return true
    end
    self.remaining = self.remaining - 1
    row = { itemId, variant, quantity }
    self.keys[key] = row
    self.rows[#self.rows + 1] = row
    return true
end

-- Install the accumulator onto a block with its verdict. `exemptAmbiguousTruncated` is
-- the `auctions` block's exemption: nothing destructive computes over it and it is
-- never a move endpoint, while an active auctioneer routinely passes the key cap.
function Accumulator:install(block, complete, at, scope, exemptAmbiguousTruncated)
    block.rows = self.rows
    block.amb = self.ambiguousOrder
    block.ambRows = self.ambiguousRows
    block.ambTrunc = (not exemptAmbiguousTruncated) and self.ambiguousTruncated or false
    block.trunc = self.truncated
    block.cov = (complete and not self.truncated) and "observed" or "partial"
    block.at = at
    block.scope = scope
end

-- A block that observed nothing, cleared whole: the desktop refuses a non-observing
-- block with a clock and the ingest one with items, either costing the whole capture.
local function markUnobserved(block, verdict)
    block.cov = verdict
    block.at = nil
    block.trunc = false
    block.scope = nil
    block.amb = {}
    block.ambRows = nil
    block.ambTrunc = false
    block.rows = {}
end

-- ── The per-location walks ──────────────────────────────────────────────────
-- Each returns true when it published a verdict, false when ABANDONED (the liveness
-- gate found the frame shut mid-sweep); the previous block then stands with its clock.
-- Otherwise a sweep straddling BANKFRAME_CLOSED would read 0 slots and publish an
-- `observed` empty list: "unknown is not zero" inverted.
--
-- The container walk is RESUMABLE: given the sweep as `resume`, it checks the turn's
-- budget after every container and parks its progress (answering "yield") when more
-- remains. Nothing is installed until the last container is read.

-- The blocks only an open bank frame can read.
local BANK_GROUP = { bank = true, reagent_bank = true, warband_bank = true }

local capture

-- A held-back narrow read is re-read once its separation has passed, at most once per
-- visit: a player standing at an unchanged bank fires no other bank event, so the held
-- rows would otherwise stand until one came.
local function armBankRecheck(self, delay)
    if state.bankRecheck then return end
    local visit = {}
    state.bankRecheck = visit
    BBB.ClientAfter(delay, function()
        if state.bankRecheck ~= visit or not state.bankOpen then return end
        capture(self, "bank")
    end)
end

local function walkContainers(self, block, containers, at, scope, budget, liveness, resume)
    local progress = resume and resume.progress
    if progress and progress.loc ~= block.loc then progress = nil end
    local accumulator, slotsSeen, first
    -- Whether every OCCUPIED slot could be named. An unattributed slot under-reports,
    -- and `observed` over a missing row is worse than `partial` (a solver acts on the
    -- first). walkEquipped holds the same rule.
    local named
    if progress then
        containers, accumulator = progress.containers, progress.accumulator
        slotsSeen, named, first = progress.slotsSeen, progress.named, progress.index
    else
        accumulator, slotsSeen, named, first = newAccumulator(budget.remaining), 0, true, 1
    end
    if resume then resume.progress = nil end
    local api = BBB.Containers.readApi()
    local scratch = {}
    for index = first, #containers do
        local bag = containers[index]
        if liveness and not liveness() then return false end
        local slots = api and BBB.Containers.slotCountOf(api, bag, MAX_CONTAINER_SLOTS) or 0
        slotsSeen = slotsSeen + slots
        for slot = 1, slots do
            local held = BBB.Containers.readSlot(api, bag, slot, scratch)
            if held and (held.itemId or held.link) then
                -- The id is the FALLBACK, not a second key: an id alone is a real
                -- state while the client is still fetching the item's data.
                if not accumulator:add(held.link, held.count, budget.ambiguousCap,
                    held.itemId) then
                    named = false
                end
            end
            budget.rows = budget.rows + 1
        end
        if resume and index < #containers and resume.shouldYield and resume.shouldYield() then
            resume.progress = { loc = block.loc, containers = containers, index = index + 1,
                accumulator = accumulator, slotsSeen = slotsSeen, named = named }
            return "yield"
        end
    end
    budget.remaining = accumulator.remaining
    if slotsSeen == 0 then
        -- Inventory.lua's aggregate trust gate (scanBankIntoCache): 0 slots is what an
        -- unreadable container answers, indistinguishable from an empty one, so only
        -- zero across the whole set means the client did not answer.
        return false
    end
    -- The visit's anchor for BANK_NARROW_MIN_SEPARATION, stamped on its first
    -- bank-group read past the trust bail and never advanced (Inventory.lua's rule).
    local bankGroup = BANK_GROUP[block.loc]
    if bankGroup and not state.bankFirstReadAt then state.bankFirstReadAt = frameSeconds() end
    -- The completeness floor: a read NARROWER than this block's widest is a frame that
    -- stopped answering for part of itself. Per block, since the bank-group blocks are
    -- read on their own trigger and the carried bags have no floor.
    local floor = state.widest[block.loc]
    local complete = named
    if floor and slotsSeen < floor then
        -- MARK, never refuse, EXCEPT a bank-group block's first read of the visit
        -- (Inventory.lua's scanBankIntoCache rule): a bank bag whose cache has not
        -- repopulated answers 0 slots, and installing that deletes its rows for good.
        -- The held reading stands until the narrow answer persists for
        -- BANK_NARROW_MIN_SEPARATION. OnLocationsBankOpened seeds the floor from the
        -- stored bank width.
        if bankGroup and not state.bankInstalled[block.loc] then
            local separation = math.max(0, BBB.StoredBound(BBB.BANK_NARROW_MIN_SEPARATION, 10))
            local waited = frameSeconds() - state.bankFirstReadAt
            if waited < separation then
                armBankRecheck(self, separation - waited)
                return false
            end
        end
        complete = false
    else
        state.widest[block.loc] = slotsSeen
    end
    if bankGroup then state.bankInstalled[block.loc] = true end
    accumulator:install(block, complete, at, scope)
    return true
end

local function walkEquipped(self, block, at, budget)
    local getter = _G.GetInventoryItemLink
    if type(getter) ~= "function" then
        markUnobserved(block, "unsupported")
        return true
    end
    local last = safeInteger(_G.INVSLOT_LAST_EQUIPPED, 1, MAX_EQUIPPED_SLOTS) or EQUIPPED_SLOTS
    local accumulator = newAccumulator(budget.remaining)
    local complete = true
    for slot = 1, last do
        local ok, link = pcall(getter, "player", slot)
        if not ok then
            complete = false
        elseif type(link) == "string" then
            local itemId = BBB.Containers.ParseItemLink(link)
            if itemId then
                accumulator:add(link, 1, budget.ambiguousCap)
            else
                -- Occupied but unnameable: a partial read, not an empty one.
                complete = false
            end
        end
        budget.rows = budget.rows + 1
    end
    budget.remaining = accumulator.remaining
    accumulator:install(block, complete, at)
    return true
end

-- The bank, in Containers.lua's map. Never `unsupported`: a missing BANK_CONTAINER
-- means the tab API, not an absent bank, so an unknown layout is `not_observed`.
local function walkBank(self, block, at, budget, liveness, resume)
    -- With the frame shut this answers only for a block holding no reading: capture()
    -- carries one that does (carriedWhileShut), here and in the two walks below.
    if not state.bankOpen then
        markUnobserved(block, "not_observed")
        return true
    end
    local containers = BBB.Containers.bankContainersToScan()
    if #containers == 0 then
        markUnobserved(block, "not_observed")
        return true
    end
    return walkContainers(self, block, containers, at, nil, budget, liveness, resume)
end

-- The reagent bank, derived by callability: a published container id the container
-- API answers slots for.
local function walkReagentBank(self, block, at, budget, liveness)
    -- Bounded here, not through Containers.containerIndex, whose -1 floor exists so
    -- every other walk refuses this container; this is the one walk about it.
    local published = safeInteger(_G.REAGENTBANK_CONTAINER,
        REAGENT_BANK_FALLBACK, BBB.Containers.MAX_CONTAINER_INDEX)
    if not published then
        markUnobserved(block, "unsupported")
        return true
    end
    if not state.bankOpen then
        markUnobserved(block, "not_observed")
        return true
    end
    return walkContainers(self, block, { published }, at, nil, budget, liveness)
end

-- The Warband bank: account-scoped stock (scope `account`). `unsupported` when C_Bank
-- or the Account bank type is absent, or a viewable-type list omits it: statements
-- about the client, not about a missing read.
local function warbandTabs()
    local bank = _G.C_Bank
    if type(bank) ~= "table" or type(bank.FetchPurchasedBankTabIDs) ~= "function" then
        return nil
    end
    -- Type-tested at both depths; an unreadable enum answers `unsupported` through the
    -- safeInteger refusal below.
    local enum = _G.Enum
    local bankTypes = type(enum) == "table" and enum.BankType or nil
    local bankType = type(bankTypes) == "table" and bankTypes.Account or nil
    if safeInteger(bankType, 0, 64) == nil then return nil end
    if type(bank.FetchViewableBankTypes) == "function" then
        local ok, viewable = pcall(bank.FetchViewableBankTypes)
        if not ok or type(viewable) ~= "table" then return nil end
        local named = false
        for _, value in ipairs(viewable) do
            if value == bankType then named = true end
        end
        if not named then return nil end
    end
    local ok, tabs = pcall(bank.FetchPurchasedBankTabIDs, bankType)
    if not ok or type(tabs) ~= "table" then return nil end
    local containers = {}
    for _, id in ipairs(tabs) do
        local index = BBB.Containers.containerIndex(id)
        if index then containers[#containers + 1] = index end
    end
    return containers
end

local function walkWarbandBank(self, block, at, budget, liveness, resume)
    local containers = warbandTabs()
    if not containers then
        markUnobserved(block, "unsupported")
        return true
    end
    if not state.bankOpen then
        markUnobserved(block, "not_observed")
        return true
    end
    if #containers == 0 then
        markUnobserved(block, "not_observed")
        return true
    end
    return walkContainers(self, block, containers, at, ACCOUNT_SCOPE_KEY, budget, liveness,
        resume)
end

-- Whether the stored record under this key belongs to a deleted-and-recreated character
-- of the same name (Collectors.lua's BBB.CharacterRecordRecreated). Asked because the
-- login sweep runs before any collector replaces that record. False where the rule
-- cannot be asked.
local function recreatedRecord(entry)
    local rule = BBB.CharacterRecordRecreated
    if type(rule) ~= "function" then return false end
    local _, _, class = BBB.ClientCallAll(_G.UnitClass, "player")
    return rule(entry, BBB.ClientCall(_G.UnitLevel, "player"), class) and true or false
end

-- ── An owned listing's end of life ──────────────────────────────────────────
-- The owner list is re-read only at an auction house, so a listing that ended while
-- away stays ACTIVE. Its band bounds how long it could still run from that reading:
-- Medium 2 h, Long 12 h (or the client's later Long edge), Very Long 48 h. Band 1 is
-- Short but also the ledger's value for a row with no band (OwnedAuctions.lua
-- clampBand), so it takes the 48-hour ceiling, as does an unreadable band.
local OWNED_BAND_CEILING_SECONDS = { [2] = 2 * 3600, [3] = 12 * 3600 }
local LONGEST_LISTING_SECONDS = 48 * 3600

--- Whether a listing read at `readAt` in time-left `band` (1..4) has certainly ended by
--- `now` (server seconds). False where either clock does not read. The one rule for
--- the auctions block and the Dashboard's item value and listings count.
function BBB.OwnedAuctionEnded(band, readAt, now)
    readAt, now = tonumber(readAt), tonumber(now)
    if readAt == nil or now == nil or readAt ~= readAt or now ~= now then return false end
    local elapsed = now - readAt
    if elapsed <= OWNED_BAND_CEILING_SECONDS[2] then return false end
    band = tonumber(band)
    local ceiling = OWNED_BAND_CEILING_SECONDS[band] or LONGEST_LISTING_SECONDS
    if elapsed <= ceiling then return false end
    if band == 3 and type(BBB.AuctionLongBandEdgeHours) == "function" then
        local ok, hours = pcall(BBB.AuctionLongBandEdgeHours)
        hours = ok and tonumber(hours) or nil
        if hours ~= nil and hours == hours and hours <= 48 and elapsed <= hours * 3600 then
            return false
        end
    end
    return true
end

-- The auctions block re-reads the ledger OwnedAuctions.lua banked; no new query (the
-- owner list is a paced server request). Base keys only: the stored tuple has no
-- variant. A ledger from another collection generation is not this grant's to carry
-- (the login sweep runs before EnsureCharacterEntry replaces it). The block keeps the
-- READING's clock and holds only listings that could still be at the house at `now`:
-- the site counts this stock toward a restock floor beside the mail block.
local function walkAuctions(self, block, key, generation, now, budget)
    local characters = self:GlobalTable("characters")
    local entry = characters and key and characters[key]
    local auctions = type(entry) == "table" and entry.auctions or nil
    if type(auctions) ~= "table" or type(auctions.entries) ~= "table"
        or entry.collectionGeneration ~= generation or recreatedRecord(entry) then
        markUnobserved(block, "not_observed")
        return true
    end
    local at = safeInteger(auctions.at, 1, 2 ^ 53 - 1)
    if not at then
        markUnobserved(block, "not_observed")
        return true
    end
    local accumulator = newAccumulator(budget.remaining)
    for _, row in ipairs(auctions.entries) do
        -- A SOLD row is money bound for the mailbox, not an item at the house
        -- (Dashboard.lua and AHCancel.lua agree).
        if type(row) == "table" and tonumber(row[6]) ~= 1
            and not BBB.OwnedAuctionEnded(row[5], at, now) then
            local itemId = safeInteger(row[1], 1, MAX_ITEM_ID)
            local quantity = safeInteger(row[2], 1, PG_INT4_MAX)
            if itemId and quantity then
                accumulator:add(("item:%d"):format(itemId), quantity, budget.ambiguousCap)
            end
        end
        budget.rows = budget.rows + 1
    end
    budget.remaining = accumulator.remaining
    accumulator:install(block, not auctions.truncated, at, nil, true)
    return true
end

-- The mail block re-reads Mail.lua's banked reading (owner 2026-09-25), in the auction
-- block's shape: the inbox is walked once, in Mail.lua's throttled sweep, so no frame
-- belief is needed. Its clock is the READING's (`mail.at`), so a login sweep never
-- re-dates an old mailbox. No reading under this grant is `not_observed`, never an
-- empty mailbox. Base keys only; a row the reading's bounds refuse lowers the block to
-- `partial`.
local function walkMail(self, block, key, generation, budget)
    local characters = self:GlobalTable("characters")
    local entry = characters and key and characters[key]
    local reading = type(entry) == "table" and entry.mail or nil
    if type(reading) ~= "table" or type(reading.items) ~= "table"
        or entry.collectionGeneration ~= generation or recreatedRecord(entry) then
        markUnobserved(block, "not_observed")
        return true
    end
    local at = safeInteger(reading.at, 1, 2 ^ 53 - 1)
    if not at then
        markUnobserved(block, "not_observed")
        return true
    end
    local accumulator = newAccumulator(budget.remaining)
    local complete = reading.truncated ~= true
    for _, row in ipairs(reading.items) do
        local itemId = type(row) == "table" and safeInteger(row[1], 1, MAX_ITEM_ID) or nil
        local quantity = type(row) == "table" and safeInteger(row[2], 1, PG_INT4_MAX) or nil
        if itemId and quantity then
            accumulator:add(("item:%d"):format(itemId), quantity, budget.ambiguousCap)
        else
            complete = false
        end
        budget.rows = budget.rows + 1
    end
    budget.remaining = accumulator.remaining
    accumulator:install(block, complete, at)
    return true
end

-- ── The sweep ───────────────────────────────────────────────────────────────
-- The scanner's chunked-turn shape (SCAN_ROWS_PER_TICK / SCAN_WORK_BUDGET_MS): rows and
-- milliseconds per turn, continuation across C_Timer.After, pcall per turn, and a
-- partial sweep never publishes a block. It also YIELDS to a running scan crawl
-- (GetScanProgress().running, a read): the budget is per frame, not per consumer.
local function crawlInFlight(self)
    if type(self.GetScanProgress) ~= "function" then return false end
    local ok, progress = pcall(self.GetScanProgress, self)
    return ok and type(progress) == "table" and progress.running and true or false
end

-- The container walks take the sweep as their `resume` handle (see walkContainers).
local WALKS = {
    bags = function(self, ctx, block)
        return walkContainers(self, block, BBB.Containers.carriedBags(), ctx.at, nil,
            ctx.budget, nil, ctx)
    end,
    equipped = function(self, ctx, block)
        return walkEquipped(self, block, ctx.at, ctx.budget)
    end,
    bank = function(self, ctx, block)
        return walkBank(self, block, ctx.at, ctx.budget, function() return state.bankOpen end,
            ctx)
    end,
    reagent_bank = function(self, ctx, block)
        return walkReagentBank(self, block, ctx.at, ctx.budget,
            function() return state.bankOpen end)
    end,
    warband_bank = function(self, ctx, block)
        return walkWarbandBank(self, block, ctx.at, ctx.budget,
            function() return state.bankOpen end, ctx)
    end,
    auctions = function(self, ctx, block)
        return walkAuctions(self, block, ctx.key, ctx.generation, ctx.at, ctx.budget)
    end,
    mail = function(self, ctx, block)
        return walkMail(self, block, ctx.key, ctx.generation, ctx.budget)
    end,
    -- Guild-bank contents stay deferred (ESC-04); it still answers a verdict.
    guild_bank = function(self, ctx, block)
        markUnobserved(block, "not_observed")
        return true
    end,
    -- Rows the container map could not attribute: normally empty, and re-derived
    -- only on the publish path.
    unknown = function(self, ctx, block)
        block.cov = "observed"
        block.at = ctx.at
        block.trunc = false
        block.scope = nil
        block.amb = {}
        block.ambRows = 0
        block.ambTrunc = false
        block.rows = {}
        return true
    end,
}

-- Which blocks a trigger invalidates: a bag update re-reads two blocks, not nine, and
-- an unchanged block carries its clock and verdict forward (which is what makes the
-- per-block clocks meaningful).
local TRIGGER_BLOCKS = {
    bags = { "bags", "equipped" },
    bank = { "bank", "reagent_bank", "warband_bank" },
    mail = { "mail" },
    equipment = { "equipped" },
    auctions = { "auctions" },
    all = LOCATION_KINDS,
}

-- Whether a sweep naming a bank-group block with the frame SHUT carries the block
-- forward instead of walking it. Shut-frame sweeps (a loading screen, a batch's end)
-- learn nothing about the bank, so a block holding a reading keeps it, verdict and
-- clock. The walk still runs for a block with no reading (`not_observed`) and for one
-- the map switched off (`disabled` is the account's choice, not a frame fact).
local function carriedWhileShut(location, block, settings)
    return BANK_GROUP[location] and not state.bankOpen and OBSERVING[block.cov]
        and settings.map[location] and true or false
end

local function publish(self, key, region, generation, blocks, settings)
    -- The WoW Forever ruleset, re-read at the write (Bridge.lua ConfirmRulesetKey): the
    -- sweep spans timer turns, and one that started under a normal reading must not
    -- write a Hardcore character's locations under the normal key.
    if type(self.ConfirmRulesetKey) == "function" and not self:ConfirmRulesetKey(region) then
        return false
    end
    local stored = self:GlobalTable("locations")
    if not stored then return false end
    local at = serverNow(self)
    if not at then return false end

    local identity = {
        region = region,
        realm = self:GetRealmDisplayName(),
        normalizedRealm = self:GetUploadRealmName(),
        name = key:match("[^/]+$"),
        gameVersion = self:GetGameVersion(),
    }
    for _, field in ipairs({ "region", "realm", "normalizedRealm", "name", "gameVersion" }) do
        if type(identity[field]) ~= "string" or identity[field] == "" then return false end
    end

    -- The ordinal is the desktop's transmission watermark: monotonic within a
    -- generation and across reloads, so derived from the table, not a counter.
    local highest = 0
    local existing = stored[key]
    for _, record in pairs(stored) do
        if type(record) == "table" and record.collectionGeneration == generation then
            local ordinal = safeInteger(record.ordinal, 1, 2 ^ 53 - 1)
            if ordinal and ordinal > highest then highest = ordinal end
        end
    end
    if type(existing) == "table" then
        local previous = safeInteger(existing.ordinal, 1, 2 ^ 53 - 1)
        if previous and previous > highest then highest = previous end
    end

    local ordered = {}
    for i, location in ipairs(LOCATION_KINDS) do
        local block = blocks[location]
        ordered[i] = {
            loc = block.loc,
            cov = block.cov,
            at = OBSERVING[block.cov] and block.at or nil,
            trunc = block.trunc and true or false,
            scope = block.scope,
            amb = block.amb,
            ambRows = OBSERVING[block.cov] and block.ambRows or nil,
            ambTrunc = block.ambTrunc and true or false,
            rows = block.rows,
        }
    end

    stored[key] = {
        at = at,
        ordinal = highest + 1,
        collectionGeneration = generation,
        identity = identity,
        settings = { version = settings.version, map = settings.map },
        blocks = ordered,
    }

    -- Past the character cap, prune the oldest capture, never the current character
    -- (PruneCharacters' rule).
    local cap = characterCap()
    local count = 0
    for _ in pairs(stored) do count = count + 1 end
    while count > cap do
        local oldestKey, oldestAt
        for candidate, record in pairs(stored) do
            if candidate ~= key then
                local capturedAt = type(record) == "table"
                    and safeInteger(record.at, 1, 2 ^ 53 - 1) or 0
                if not oldestKey or capturedAt < oldestAt then
                    oldestKey, oldestAt = candidate, capturedAt
                end
            end
        end
        if not oldestKey then break end
        stored[oldestKey] = nil
        count = count - 1
    end
    return true
end

-- ── The key cap bounds the RECORD, not the sweep ────────────────────────────
-- LOCATIONS_MAX_KEYS_PER_CHARACTER (billed by Collectors.lua's AGGREGATE BUDGET) bounds
-- all nine blocks of one record TOGETHER. A sweep re-walks only its trigger's blocks and
-- carries the rest, so a per-sweep budget let each trigger spend the whole cap. Two
-- steps hold the sum:
--
-- SIZING (in capture(), where the job list is final): the budget is the cap less the
-- rows of every block the sweep will NOT re-walk, including bank-group blocks carried
-- while the frame is shut. A re-walked block is being replaced, so its old rows reserve
-- nothing (a withdrawal can land in the bags out of the bank's old share).
--
-- THE FIT (fitToKeyCap, just before publish()) MEASURES the record, for what sizing
-- cannot see: an abandoned walk's rows still standing, or a record this rule did not
-- write (a hand edit, a lowered cap). Excess is cut first from blocks the sweep set out
-- to re-read and could not, then from carried-forward blocks, last from this sweep's
-- own reads; within each rank from the END of LOCATION_KINDS, so the auction ledger
-- gives way before stock a move can use.

-- Cut a block to its first `keep` rows (the walk's own order) and state it as the key
-- cap does: `trunc`, an observing verdict lowered to `partial`. A fresh table, since
-- the stored record still holds the old rows until the new one replaces it. Returns
-- the rows kept.
local function cutRows(block, keep)
    local rows = block.rows
    if #rows <= keep then return #rows end
    local kept = {}
    for i = 1, keep do kept[i] = rows[i] end
    block.rows = kept
    if OBSERVING[block.cov] then
        block.trunc = true
        block.cov = "partial"
    end
    return keep
end

local function fitToKeyCap(sweep)
    local blocks = sweep.blocks
    local excess = -keyCap()
    for _, location in ipairs(LOCATION_KINDS) do
        excess = excess + #blocks[location].rows
    end
    -- Rank 1: set out to re-read and could not; 2: carried forward; 3: re-read.
    for rank = 1, 3 do
        for index = #LOCATION_KINDS, 1, -1 do
            if excess <= 0 then return end
            local location = LOCATION_KINDS[index]
            local own = sweep.fresh[location] and 3 or sweep.reserved[location] and 2 or 1
            if own == rank then
                local block = blocks[location]
                local held = #block.rows
                excess = excess - (held - cutRows(block, math.max(0, held - excess)))
            end
        end
    end
end

-- One block's walk, the settings map consulted first; shared by the turn loop's two
-- exits so they cannot disagree about a verdict.
local function runSweepJob(self, sweep, location)
    local walk, block = WALKS[location], sweep.blocks[location]
    if not (walk and block) then return end
    if not sweep.settings.map[location] and location ~= "unknown" then
        -- Off in the applied map is `disabled` (the account's choice), never
        -- `not_observed`.
        markUnobserved(block, "disabled")
        sweep.fresh[location] = true
        return
    end
    local ok, published = pcall(walk, self, sweep, block)
    if ok and published == "yield" then return "yield" end
    if not ok or not published then
        -- Abandoned or raised: the previous block stands with its clock, and its
        -- unreserved rows are what fitToKeyCap cuts first.
        sweep.abandoned = true
        return
    end
    -- Never cleared: a close-time flush (OnLocationsBankClosed) can re-read the block
    -- inside a walk that then abandons, and the block still holds this sweep's reading.
    sweep.fresh[location] = true
end

-- How often a sweep parked behind a scan crawl asks again: the crawl runs for minutes, and
-- each ask builds the scanner's progress table.
local CRAWL_RECHECK_SECONDS = 0.25
local resumeSweep

local function runSweepTurn(self)
    local sweep = state.sweep
    if not sweep then return end

    -- The scanner's crawl owns this frame: yield the turn (the sweep is resumable).
    if crawlInFlight(self) then
        if type(_G.C_Timer) == "table" and type(_G.C_Timer.After) == "function" then
            pcall(_G.C_Timer.After, CRAWL_RECHECK_SECONDS, resumeSweep)
            return
        end
        -- No timer to resume from: spend the turn rather than drop the sweep.
    end

    local budget = sweep.budget
    budget.rows = 0
    local started = workClockMs()
    local limit = rowsPerTick()
    local milliseconds = workBudgetMs()

    local hasTimer = type(_G.C_Timer) == "table" and type(_G.C_Timer.After) == "function"
    -- The budget paces; it is consulted only where a timer can resume the sweep, so a
    -- client with no C_Timer finishes in this turn. Published on the sweep so a
    -- container walk can ask it between containers.
    sweep.shouldYield = function()
        if not hasTimer then return false end
        if budget.rows >= limit then return true end
        if milliseconds <= 0 or started == nil then return false end
        local now = workClockMs()
        return now ~= nil and (now - started) >= milliseconds
    end
    while sweep.next <= #sweep.jobs do
        -- A walk that parked itself mid-block keeps its job; the next turn resumes it.
        if runSweepJob(self, sweep, sweep.jobs[sweep.next]) == "yield" then break end
        sweep.next = sweep.next + 1
        if sweep.shouldYield() then break end
    end

    if sweep.next <= #sweep.jobs then
        pcall(_G.C_Timer.After, 0, resumeSweep)
        return
    end

    state.sweep = nil
    fitToKeyCap(sweep)
    publish(self, sweep.key, sweep.region, sweep.generation, sweep.blocks, sweep.settings)
end

resumeSweep = function() runSweepTurn(BBB) end

-- Start (or extend) a sweep over the blocks a trigger invalidates. `trigger` is one
-- TRIGGER_BLOCKS name or a list of them, whose blocks are walked as one union.
capture = function(self, trigger)
    local region = grant(self)
    if not region then return false end
    if state.batch then
        -- Every inbox take fires MAIL_INBOX_UPDATE, so a batch suppresses capture and
        -- re-captures once at its end.
        state.pendingAfterBatch = true
        return false
    end
    local key = self:GetCharacterKey(region)
    if not key then return false end
    claimStateFor(key)
    local generation = self:CollectionGeneration()
    if not generation then return false end
    -- A record left by a deleted-and-recreated character of this name leaves RAM and
    -- disk before anything is seeded from it; asked every capture, because the
    -- character record keeps the dead level until a collector replaces it.
    local characters = self:GlobalTable("characters")
    if recreatedRecord(characters and characters[key]) then
        local stored = self:GlobalTable("locations")
        if stored then stored[key] = nil end
        state.blocks = nil
    end
    local blocks = blocksFor(self, key, generation)
    local settings = appliedSettings(self)
    local at = serverNow(self)
    if not at then return false end

    local jobs = {}
    local seen = {}
    local triggers = type(trigger) == "table" and trigger or { trigger }
    for _, name in ipairs(triggers) do
        for _, location in ipairs(TRIGGER_BLOCKS[name] or TRIGGER_BLOCKS.all) do
            if not seen[location] then
                seen[location] = true
                jobs[#jobs + 1] = location
            end
        end
    end

    -- A trigger during an in-flight sweep REPLACES it (both write the same block set),
    -- and the replaced sweep's unreached jobs are carried over behind it, so no block is
    -- stranded until some later trigger names it.
    local replaced = state.sweep
    if replaced and replaced.key == key and replaced.generation == generation then
        for index = replaced.next, #replaced.jobs do
            local location = replaced.jobs[index]
            if not seen[location] then
                seen[location] = true
                jobs[#jobs + 1] = location
            end
        end
    end
    -- Bank-group blocks the shut frame cannot re-read leave the job list here, so
    -- sizing reserves their rows and the fit ranks them carried forward.
    local walked = {}
    for _, location in ipairs(jobs) do
        if carriedWhileShut(location, blocks[location], settings) then
            seen[location] = nil
        else
            walked[#walked + 1] = location
        end
    end
    jobs = walked
    -- The key cap's SIZING (see above fitToKeyCap), here because the job list is final.
    local reserved, held = {}, 0
    for _, location in ipairs(LOCATION_KINDS) do
        if not seen[location] then
            reserved[location] = true
            held = held + #blocks[location].rows
        end
    end
    state.sweep = {
        key = key,
        region = region,
        generation = generation,
        blocks = blocks,
        settings = settings,
        at = at,
        jobs = jobs,
        next = 1,
        abandoned = false,
        -- The fit's ranks: blocks sizing reserved, and blocks this sweep published.
        reserved = reserved,
        fresh = {},
        budget = { rows = 0, remaining = math.max(0, keyCap() - held),
            ambiguousCap = ambiguousCap() },
    }
    runSweepTurn(self)
    return true
end

-- ── The bag and bank-slot throttle ──────────────────────────────────────────
-- BAG_UPDATE_DELAYED fires per change (a vendor-all, a looting burst, a bank sort).
-- Inventory.lua's shape: the first trigger of a window captures at once, the rest
-- collapse into ONE trailing capture over the union of what they asked for. Declared
-- beside the code it bounds and read through BBB.StoredBound: an unreadable value is
-- the shipped window, an explicit 0 means no throttle.
BBB.LOCATIONS_RESCAN_THROTTLE = BBB.LOCATIONS_RESCAN_THROTTLE or 0.5 -- seconds

-- The trigger lists the throttled handlers pass, built once: capture() only reads them.
local DEFERRABLE = { "bags", "bank", "equipment" }
local BAGS_TRIGGER = { "bags" }
local BAGS_AND_BANK_TRIGGER = { "bags", "bank" }
local BANK_TRIGGER = { "bank" }
local EQUIPMENT_TRIGGER = { "equipment" }

local function runDeferred(self)
    local deferred = state.deferred
    state.deferred = nil
    state.rescanArmed = false
    if not deferred then return end
    local triggers = {}
    for _, name in ipairs(DEFERRABLE) do
        if deferred[name] then triggers[#triggers + 1] = name end
    end
    if #triggers == 0 then return end
    state.rescanAt = frameSeconds()
    capture(self, triggers)
end

local function throttledCapture(self, triggers)
    -- No grant, no timer: capture() would refuse the trailing read anyway.
    if not grant(self) then return end
    local throttle = math.max(0, BBB.StoredBound(BBB.LOCATIONS_RESCAN_THROTTLE, 0.5))
    local now = frameSeconds()
    if not state.rescanAt or now - state.rescanAt >= throttle then
        state.rescanAt = now
        capture(self, triggers)
        return
    end
    state.deferred = state.deferred or {}
    for _, name in ipairs(triggers) do state.deferred[name] = true end
    if state.rescanArmed then return end
    state.rescanArmed = true
    -- The state the trailing read was armed on: claimStateFor replaces it for the next
    -- character, whose bags a stale timer must not read, and keeps it for one named late.
    local armedState = state
    local armed = BBB.ClientAfter(throttle, function()
        if state ~= armedState or not state.rescanArmed then return end
        runDeferred(self)
    end)
    -- No timer to serve the deferral: read now rather than never.
    if armed == false then runDeferred(self) end
end

-- Finish an in-flight sweep now, for the bank closing (every bank job would abandon
-- next frame). Bounded.
local function finishSweepNow(self)
    local passes = 0
    while state.sweep and passes < 64 do
        passes = passes + 1
        local sweep = state.sweep
        runSweepTurn(self)
        if state.sweep == sweep and sweep.next > #sweep.jobs then break end
    end
end

-- ── Event handlers ──────────────────────────────────────────────────────────
-- Listeners on Collectors' fan-out, behind the shipped consumers; each re-checks the
-- consent grant, since a revocation arrives as AppData.lua policy and re-registers
-- nothing.

function BBB:OnLocationsEnteringWorld(event)
    local region = grant(self)
    if not region then return end
    claimStateFor(self:GetCharacterKey(region))
    -- Neither frame survives a zone change or login; dropping the belief retires no
    -- READING (the sweep carries the bank group's forward, carriedWhileShut). The realm
    -- edge's replay (Core.lua) is no world entry and leaves both.
    if event ~= "BBB_REALM_SETTLED" then
        state.bankOpen = false
        state.mailOpen = false
        state.inboxVouched = false
    end
    capture(self, "all")
end

-- While the bank is open a bag update is a BANK update too: moves between bags and
-- bank fire BAG_UPDATE_DELAYED, and re-walking `bags` alone would lose a deposit and
-- double a withdrawal.
function BBB:OnLocationsBagUpdate()
    throttledCapture(self, state.bankOpen and BAGS_AND_BANK_TRIGGER or BAGS_TRIGGER)
end

-- The width the character record's bank rows were read at (`inventory.bankSlots`;
-- both walk Containers.bankContainersToScan), or nil (no floor). A stale width only
-- holds a narrow first read back one separation; a recreated character's is ignored.
local function storedBankWidth(self, key)
    local characters = key and self:GlobalTable("characters")
    local entry = characters and characters[key]
    local inventory = type(entry) == "table" and entry.inventory or nil
    if type(inventory) ~= "table" or recreatedRecord(entry) then return nil end
    return safeInteger(inventory.bankSlots, 1, PG_INT4_MAX)
end

function BBB:OnLocationsBankOpened()
    if not grant(self) then return end
    local key = self:GetCharacterKey()
    claimStateFor(key)
    state.bankOpen = true
    -- A new visit resets the separation anchor, the installed set and the re-read (a
    -- timer the last visit armed stands down). The floor is not per visit: with no bank
    -- read this session it starts from the stored width, so the session's first
    -- (likeliest narrow) read is guarded.
    state.bankFirstReadAt = nil
    state.bankInstalled = {}
    state.bankRecheck = nil
    if not state.widest.bank then state.widest.bank = storedBankWidth(self, key) end
    capture(self, "bank")
end

function BBB:OnLocationsBankSlots()
    throttledCapture(self, BANK_TRIGGER)
end

function BBB:OnLocationsBankClosed()
    if not grant(self) then return end
    claimStateFor(self:GetCharacterKey())
    -- FLUSH a deferred bank read and an in-flight sweep while the belief stands: the
    -- close is the read that cannot be retried. If the containers no longer answer, a
    -- 0-slot read is refused by walkContainers and the previous block stands.
    if state.bankOpen then
        if state.rescanArmed then runDeferred(self) end
        finishSweepNow(self)
    end
    -- Then drop the belief, so a later sweep abandons rather than publishing an empty
    -- bank.
    state.bankOpen = false
end

function BBB:OnLocationsMailShow()
    if not grant(self) then return end
    claimStateFor(self:GetCharacterKey())
    state.mailOpen = true
    -- MAIL_SHOW alone does not vouch: until the first MAIL_INBOX_UPDATE a live client
    -- answers zero mails for a non-empty mailbox.
    state.inboxVouched = false
end

function BBB:OnLocationsMailInboxUpdate()
    if not grant(self) then return end
    claimStateFor(self:GetCharacterKey())
    if not state.mailOpen then return end
    -- The belief only: this event precedes Mail.lua's throttled sweep, so the `mail`
    -- block is re-read on OnLocationsMailbox instead.
    state.inboxVouched = true
end

-- Mail.lua banked a new mailbox reading: re-read the `mail` block (inside a collection
-- batch, deferred like any trigger).
function BBB:OnLocationsMailbox()
    if not grant(self) then return end
    claimStateFor(self:GetCharacterKey())
    capture(self, "mail")
end

function BBB:OnLocationsMailClosed()
    if not grant(self) then return end
    claimStateFor(self:GetCharacterKey())
    state.mailOpen = false
    state.inboxVouched = false
end

-- Throttled like a bag update: an equipment-set swap fires one event per slot.
function BBB:OnLocationsEquipmentChanged()
    throttledCapture(self, EQUIPMENT_TRIGGER)
end

function BBB:OnLocationsOwnedAuctions()
    capture(self, "auctions")
end

-- MailAdapter raises this for an inbox collection batch: one capture, not one per take.
function BBB:SetLocationCaptureBatch(active)
    state.batch = active and true or false
    if not state.batch and state.pendingAfterBatch then
        state.pendingAfterBatch = false
        capture(self, "all")
    end
end

-- ── Init ────────────────────────────────────────────────────────────────────
-- Inventory.lua registers the bank events bare (`BBB:InitInventory`), and AceEvent
-- binds ONE callback per (addon, event), so a second bare registration would silently
-- replace the shipped bank capture. Instead each shipped handler is ADOPTED onto
-- Collectors' fan-out at priority 0, with this file's listener behind it; that is why
-- Core:WireVersionGatedCollectors wires this file after Inventory and OwnedAuctions.
-- The MAIL events adopt nothing: Mail.lua's handlers ride its own private frame.
-- Each registration is pcall'd separately (RegisterEvent raises on an unpublished
-- event), so losing one costs one block.
local ADOPTED = {
    { event = "BAG_UPDATE_DELAYED", shipped = "OnBagUpdate", mine = "OnLocationsBagUpdate" },
    { event = "BANKFRAME_OPENED", shipped = "OnBankOpened", mine = "OnLocationsBankOpened" },
    { event = "BANKFRAME_CLOSED", shipped = "OnBankClosed", mine = "OnLocationsBankClosed" },
    { event = "PLAYERBANKSLOTS_CHANGED", shipped = "OnBankSlotsChanged",
      mine = "OnLocationsBankSlots" },
    { event = "MAIL_SHOW", shipped = nil, mine = "OnLocationsMailShow" },
    { event = "MAIL_INBOX_UPDATE", shipped = nil, mine = "OnLocationsMailInboxUpdate" },
    { event = "MAIL_CLOSED", shipped = nil, mine = "OnLocationsMailClosed" },
    { event = "PLAYER_EQUIPMENT_CHANGED", shipped = nil,
      mine = "OnLocationsEquipmentChanged" },
}

function BBB:InitLocations()
    state = freshState(nil)
    for _, row in ipairs(ADOPTED) do
        -- Adopted only when it EXISTS: DispatchEvent reports a listener the addon does
        -- not define.
        if row.shipped and type(self[row.shipped]) == "function" then
            pcall(self.AddEventListener, self, row.event, row.shipped, 0)
        end
        pcall(self.AddEventListener, self, row.event, row.mine, 20)
    end
    pcall(self.AddEventListener, self, "PLAYER_ENTERING_WORLD",
        "OnLocationsEnteringWorld", 20)
end

-- Collectors.lua's EnsureCharacterEntry calls this when it replaces a recreated
-- character's record (after which recreatedRecord can no longer tell). A record this
-- session's sweep published is already this character's and stays; any other leaves
-- disk before a sweep can seed from it.
function BBB:DropInheritedLocationRecord(key)
    if not key or (state.owner == key and state.blocks) then return end
    local stored = self:GlobalTable("locations")
    if stored then stored[key] = nil end
end

-- ── Read-only accessors ─────────────────────────────────────────────────────
-- For /bbb locations, the logistics surfaces and the suite. Copies: a caller holding the
-- live blocks could move a clock without a reading.
function BBB:LocationsState()
    local settings = state.settings
    return {
        owner = state.owner,
        bankOpen = state.bankOpen,
        mailOpen = state.mailOpen,
        inboxVouched = state.inboxVouched,
        sweeping = state.sweep ~= nil,
        settingsVersion = settings and settings.version or nil,
    }
end

function BBB:LocationRecord(key)
    local stored = self:GlobalTable("locations")
    if not stored then return nil end
    if key then return stored[key] end
    local region = self:GetUploadRegionKey()
    local own = region and self:GetCharacterKey(region)
    return own and stored[own] or nil
end
