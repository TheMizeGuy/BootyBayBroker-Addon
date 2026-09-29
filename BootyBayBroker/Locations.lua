-- Locations.lua — per-location capture and coverage verdicts.
--
-- The character lane already banks WHAT this character owns (Inventory.lua's
-- bag/bank rows, OwnedAuctions.lua's listing ledger). This file banks WHERE it is,
-- as nine blocks per character, each carrying its own coverage verdict, its own
-- clock and its own rows — so the website's move solver can tell "there is nothing
-- there" from "we could not look".
--
-- THE CONSENT GATE IS FIRST, and it is this module's one P0. Every entry point
-- below returns early unless BBB:CharacterCollectionAllowed(region) holds, exactly
-- as Collectors.lua:EnsureCharacterEntry does over Bridge.lua's policy flag + valid
-- collectionGeneration + upload-supported region. The delivered per-location
-- settings map NARROWS inside that grant and never substitutes for it: the
-- guild-bank switch being on with no grant writes nothing. There is no
-- `allowLocalOnly` analogue here — a location block is inventory, not gold — and
-- Core:ApplyCollectionPolicy clears `db.global.locations` whole in BOTH arms of the
-- character revocation, including the local-gold downgrade, because a new
-- `db.global.*` table invisible to that function retains, after a revocation,
-- exactly the data the revocation withdrew.
--
-- WHAT THIS FILE DOES NOT CAPTURE, and why that is a ruling rather than a gap.
-- Conductor ruling ESC-04 (docs/specs/economy-suite/00-conductor-rulings.md B.4)
-- deferred GUILD-BANK CONTENTS and MAIL-ATTACHMENT ITEMS out of this program as new
-- data classes. The guild-bank half still stands, so the `guild_bank` block is present
-- in the nine (the block set is complete or the whole entry is refused, desktop
-- savedvars_locations.rs) and carries NO rows, ever — and `QueryGuildBankTab` is never
-- issued, nor any guild-bank READ. addon/Probe.lua's guild-bank rows already refuse
-- that call as an ACTION with a throttle of unknown shape; a collector issuing it per
-- tab on frame open would be the automatic server-request loop the probe declines to
-- make.
--
-- THE MAIL HALF WAS REVERSED by the owner on 2026-09-25 ("Yes, track mail contents":
-- items sitting in the mailbox count in the character's holdings, the way TSM counts
-- them). The `mail` block is therefore OBSERVED, and it is a re-read in the shape of
-- the `auctions` block's: Mail.lua's sweep reads the attachments while the mailbox is
-- open and banks them on the character record (`entry.mail`), and this block re-reads
-- that reading — its rows, its clock and its completeness — with no inbox call of its
-- own. The reading stays LOCAL: the helper sends the `mail` block on the wire exactly
-- as it always has, `not_observed` (or `disabled`) with no rows, because the ingest
-- contract says mail-attachment items are not collected
-- (desktop/src-tauri/src/savedvars_locations.rs states the rule where it is applied).
--
-- WHAT IT DOES CAPTURE: `bags`, `equipped`, `bank`, `reagent_bank`,
-- `warband_bank` (the player's own stock, inside the existing disclosure),
-- `auctions`, which is a re-read of the ledger OwnedAuctions.lua already banked —
-- no new query, no new data class — and `mail`, the same kind of re-read over
-- Mail.lua's reading. `unknown` is the block for a row the resolved container map
-- could not attribute.
--
-- THE STORE SHAPE is the desktop parser's contract, field for field
-- (desktop/src-tauri/src/savedvars_locations.rs, ES-LOG-11):
--
--   BootyBayBrokerDB.global.locations["<REGION>/<normalizedRealm>/<name>"] = {
--     at = <server seconds>, ordinal = <monotonic per generation>,
--     collectionGeneration = <the grant this was captured under>,
--     identity = { region, realm, normalizedRealm, name, gameVersion },
--     settings = { version = <int>, map = { <the eight switchable locations> } },
--     blocks = { { loc, cov, at, trunc, scope, amb = { <ids> }, ambRows,
--                  ambTrunc, rows = { {id, variant, qty}, … } }, … } }
--
-- Rows are NUMERIC triples and the helper composes `i:<id>[:<variant>]`: item keys
-- as strings would add up to 60 000 fresh literals to a SavedVariables chunk that is
-- already past PUC 5.1's 262 143-constant ceiling at its documented caps, where
-- integers repeat literals the file already holds. Collectors.lua's AGGREGATE
-- BUDGET block holds the measurement and bills the location terms; read it there
-- rather than a figure restated here.
--
-- CLIENT SURFACE: every client call is feature-detected and pcall'd, and every
-- count that feeds a `for` bound goes through Containers.lua's ceilings first — an
-- unbounded `for` limit is a frozen client, not a slow loop.

local ADDON_NAME, BBB = ...

local Locations = {}
BBB.Locations = Locations

-- The closed location vocabulary, in Wave 3 §3.1 declaration order. This ORDER is
-- the desktop's `LOCATION_KINDS` and the server's `PLAN_LOCATION_KINDS`, and it is
-- load-bearing twice: the block-set completeness rule counts nine distinct names,
-- and the canonical settings serialization the helper hashes walks the first eight.
local LOCATION_KINDS = {
    "bags", "equipped", "bank", "reagent_bank", "warband_bank",
    "mail", "auctions", "guild_bank", "unknown",
}

-- The eight SWITCHABLE locations — the vocabulary minus `unknown`, which is a
-- capture outcome rather than a place anybody can switch off.
local SETTING_LOCATIONS = {
    "bags", "equipped", "bank", "reagent_bank", "warband_bank",
    "mail", "auctions", "guild_bank",
}

-- The five coverage verdicts. `disabled` is the applied settings map's answer,
-- `unsupported` is a statement about the CLIENT, `not_observed` is a statement
-- about a read that has not happened, and the two observing verdicts are the only
-- ones that may carry rows or a clock.
local COVERAGE_VERDICTS = {
    "observed", "partial", "not_observed", "unsupported", "disabled",
}
local OBSERVING = { observed = true, partial = true }

-- The locations whose stock belongs to a SHARED scope rather than to the capturing
-- character. `warband_bank` is the literal `account`; `guild_bank` would be
-- `<guild>-<normalizedRealm>` if this program collected it, which ESC-04 still says it
-- does not — so the entry exists to keep one vocabulary and the scope is never
-- composed, because a non-observing shared block has no stock to attribute.
local SHARED_SCOPE = { warband_bank = true, guild_bank = true }
local ACCOUNT_SCOPE_KEY = "account"

-- ESC-04's deferred data classes, as they stand. Named as a SET rather than tested
-- inline, so a later story that lands the follow-up lane removes one line rather than
-- hunting for the four places a location can be read — which is how `mail` left it
-- when the owner reversed that half of the ruling on 2026-09-25.
local DEFERRED_CONTENTS = { guild_bank = true }

-- W3-D5's default map: everything on except the guild bank, which is off precisely
-- so an account can opt IN to a third party's property. Used until a delivered map
-- is accepted, and fallen back to when a delivered one is refused and no earlier
-- one was ever accepted.
local DEFAULT_SETTINGS_VERSION = 1
local function defaultSettingsMap()
    local map = {}
    for _, location in ipairs(SETTING_LOCATIONS) do
        map[location] = (location ~= "guild_bank")
    end
    return map
end

-- Equipped slots. Nineteen is the whole paper-doll on every supported client, and
-- it is a CONSTANT rather than a client read because no client publishes a count:
-- INVSLOT_LAST_EQUIPPED exists on some builds and not others, so it is consulted
-- when present and bounded either way.
local EQUIPPED_SLOTS = 19
local MAX_EQUIPPED_SLOTS = 40

-- Retail's published reagent-bank container id, used only as a fallback when the
-- client publishes the global without a usable value. The reagent bank is DERIVED
-- BY CALLABILITY here and never pinned per flavor: the capability matrix records it
-- as `[D?]` on Retail and UNKNOWN on MoP, so "unsupported on every currently
-- supported client" is the TEST's expected value per flavor, not this code's
-- behaviour. A client that re-exposes a reagent bank reports it.
local REAGENT_BANK_FALLBACK = -3

-- ── Bounds ──────────────────────────────────────────────────────────────────
-- Every cap is read through BBB.StoredBound at CALL time so a hand-edited
-- SavedVariables (or a test) cannot hand a `for` bound a NaN, and so the budget
-- block in Collectors.lua bills the LIVE value rather than a transcription.

-- Bounds a RECORD, the rows of all nine blocks together, rather than one sweep; how
-- that holds across sweeps is stated above fitToKeyCap.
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

-- The wire's own integer bounds, restated here as the numbers the store may hold.
-- The desktop drops a row outside them; refusing it at the writer costs one row
-- instead of one block's credibility.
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
-- The frame clock for the work budget (an elapsed-time question inside one turn,
-- and it cannot be moved backwards by a time sync) and the server clock for the
-- stamps the wire carries. Mirrors Inventory.lua's nowSeconds/ServerNow split.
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
    -- A client publishing neither clock reads a constant, which spends the whole
    -- sweep in one turn rather than mis-measuring it — slower to yield, never wrong.
    return 0
end

local function serverNow(self)
    local ok, value = pcall(self.ServerNow, self)
    return safeInteger(ok and value, 1, 2 ^ 53 - 1)
end

-- ── The container read surface ──────────────────────────────────────────────
-- Resolved at CALL time rather than captured at file load: this module loads after
-- Containers.lua in every TOC, but the client globals themselves
-- are replaced between test setups and can be replaced by another addon in game.
local function containerNumSlots(bag)
    local modern = _G.C_Container
    if type(modern) == "table" and type(modern.GetContainerNumSlots) == "function" then
        local ok, slots = pcall(modern.GetContainerNumSlots, bag)
        return safeInteger(ok and slots, 0, 500) or 0
    end
    local legacy = _G.GetContainerNumSlots
    if type(legacy) == "function" then
        local ok, slots = pcall(legacy, bag)
        return safeInteger(ok and slots, 0, 500) or 0
    end
    return 0
end

-- itemId, stackCount, link for one slot, or nil for an empty one. The LINK is what
-- separates this reader from Inventory.lua's: the shipped readers count stacks and
-- a base id is the right key for counting, while a row that will be MOVED needs the
-- variant, and a guessed variant is not a smaller answer but a wrong one.
local function containerItem(bag, slot)
    local modern = _G.C_Container
    if type(modern) == "table" and type(modern.GetContainerItemInfo) == "function" then
        local ok, info = pcall(modern.GetContainerItemInfo, bag, slot)
        if not ok or type(info) ~= "table" then return nil end
        return info.itemID, info.stackCount, info.hyperlink
    end
    local legacy = _G.GetContainerItemInfo
    if type(legacy) == "function" then
        -- texture, itemCount, locked, quality, readable, lootable, itemLink,
        -- isFiltered, noValue, itemID, isBound
        local ok, _, count, _, _, _, _, link, _, _, itemID = pcall(legacy, bag, slot)
        if not ok then return nil end
        return itemID, count, link
    end
    return nil
end

-- Carried containers: backpack (0), the equipped bag slots, and the reagent bag
-- where the client has one. Derived through Containers.lua's ceilings, never from
-- a raw global, and deliberately EXCLUDING the keyring, the reagent bank and the
-- Warband tabs — each of which has its own block or its own exclusion.
local function carriedContainers()
    local containers = BBB.Containers
    local bags = { 0 }
    local count = containers.bagSlotCount(_G.NUM_BAG_SLOTS) or 4
    for i = 1, count do bags[#bags + 1] = i end
    if containers.hasReagentBag() then
        -- THE TYPE at both depths. `Enum` is an ordinary global any addon in the
        -- chain can assign, and `_G.Enum and _G.Enum.BagIndex` reaches the index for
        -- every truthy value it can hold — where it raises, out of a walk the bank
        -- and mailbox surfaces both start from. Containers.lua's bankWalk states the
        -- same rule; the fallback below is what an absent enum already took.
        local enum = _G.Enum
        local bagIndex = type(enum) == "table" and enum.BagIndex or nil
        local published = type(bagIndex) == "table"
            and containers.containerIndex(bagIndex.ReagentBag)
        bags[#bags + 1] = published or (count + 1)
    end
    return bags
end

-- ── Module state ────────────────────────────────────────────────────────────
-- ALL character-scoped RAM state in ONE table, so claimStateFor resets it as a SET
-- rather than a field at a time — Inventory.lua's rule, and for its reason: a
-- forgotten reset is a bank belief that survives a character switch and authorizes
-- a read of containers that answer nothing.
--
--   bankOpen / mailOpen — beliefs about the world, maintained from the same
--                         BANKFRAME_* / MAIL_* events the shipped collectors use.
--                         A belief, not evidence: a turn that finds one false
--                         abandons the sweep for the block it guards.
--   inboxVouched        — a post-MAIL_SHOW MAIL_INBOX_UPDATE has landed this visit.
--                         Mail.lua's `BBB:OnMailInboxUpdate` records why the belief alone is not
--                         enough: MAIL_INBOX_UPDATE also fires for mail arriving
--                         while the player is nowhere near a mailbox.
--   blocks              — the nine blocks as last derived, seeded from the stored
--                         record so an unchanged block carries its previous verdict
--                         and clock forward across a reload.
--   sweep               — the job queue of an in-flight chunked sweep, or nil.
--   batch               — a collection batch is in flight (MailAdapter raises it),
--                         so capture is suppressed and re-run once at the end.
--   settings            — the applied settings record, {version, map}.
--   rescanAt / rescanArmed / deferred — the bag and bank-slot capture throttle
--                         (see throttledCapture): the frame time of the last
--                         leading-edge capture, whether a trailing one is queued, and
--                         the triggers it owes, as a set.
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
        -- The widest read each block has answered with this session, which is the
        -- floor a later read of the same block is measured against — the bank's
        -- seeded from the stored width until this session reads one (see
        -- OnLocationsBankOpened). Reset with the rest of the set on a character
        -- switch: another character's bank is not this one's completeness floor.
        widest = {},
        -- Per bank VISIT, cleared by OnLocationsBankOpened: the frame time of the
        -- visit's first bank-group read, and the bank-group blocks the visit has
        -- installed a read for (see walkContainers' narrow-read refusal).
        bankFirstReadAt = nil,
        bankInstalled = {},
    }
end
state = freshState(nil)

local function claimStateFor(key)
    if not key or key == state.owner then return end
    state = freshState(key)
end

-- ── The consent gate ────────────────────────────────────────────────────────
-- One predicate, called by every entry point. Answers the region too, because a
-- caller that re-read it could get a different one.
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
--
-- W3-D27's delivery leg: the server resolves the account's per-location settings,
-- the characters response carries them, the helper persists them and renders them
-- into the EXISTING APP_INFO policy write as a `locationSettings` sub-table
-- (desktop savedvars.rs's location_settings_field). This reads that sub-table
-- through the payload Bridge already banked and applies W3 §3.4's two rules: the
-- HIGHEST settingsVersion wins, and a block that is not self-consistent is
-- REJECTED rather than silently adopted, falling back to the last accepted map and
-- then to the default.
--
-- WHAT "SELF-CONSISTENT" MEANS HERE, and the one thing this side deliberately does
-- not do. The helper refuses to RENDER a block whose sha256 does not describe its
-- own map (LocationSettingsBlock::is_in_contract, which recomputes it), so a block
-- that reaches AppData.lua has already been hashed by the process that will hash
-- the capture. §5.2's L1 is the reason this side does not recompute it: the addon
-- banks the applied map and the helper computes the sha256, because a pure-Lua
-- sha256 is ~200 lines of bitwise code inside a client with no guaranteed bit
-- library, to produce a value the helper is about to serialize anyway — and the
-- property W3-D27 wants ("the hash describes the capture") holds either way,
-- because the helper hashes the addon's own record of what it APPLIED, not the
-- live settings row. So this validates version, completeness and hash SHAPE, which
-- is everything a reader without a digest can falsify.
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

-- The settings this capture APPLIES. Resolved per sweep rather than cached at
-- init, because AppData.lua is re-read on a /reload and the helper can advance the
-- version mid-session.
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

-- Seed the RAM block set from the stored record, so an unchanged block carries its
-- previous coverage and clock forward. A record from another collection generation
-- is not this grant's to carry, so it seeds nothing.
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
--
-- One accumulator per block walk. Rows are keyed by (id, variant) so two stacks of
-- one item in one location are ONE positional row with a summed quantity — the
-- helper merges again on its side, and a store that did not would spend a
-- constant-table slot and a node per stack for nothing.
--
-- L7's ambiguity rule lives here: a slot whose variant the canonical key format
-- cannot represent (a negative or oversized Classic suffix, any Retail bonus-id
-- list) is counted under its BASE key and the base key is listed in `amb`. The
-- COUNT is not in doubt; the identity is. Marking the whole block `partial`
-- instead would make every Retail capture partial — Retail bags routinely hold
-- bonus-ID gear — and freeze the account's logistics for a reason that has nothing
-- to do with the reagents it actually moves.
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
--
-- FALSE is the caller's cue to lower the block's completeness, and it means one
-- thing only: nothing in this read could name the item. A row the key cap refused
-- WAS attributed and says so through `truncated`, which lowers the verdict on its
-- own — two different facts, so they stay two different signals.
--
-- `fallbackId` is the id the client answered for a slot whose LINK it has not
-- cached yet (the GET_ITEM_INFO_RECEIVED race, which is open at exactly the moment
-- the entering-world sweep runs). It names WHAT is in the slot while leaving the
-- variant unknown, so it takes the same answer an unrepresentable variant does:
-- counted under the base key, listed in `amb`. Never a shortcut past the link — it
-- is read only when the link named nothing — because a link that IS cached carries
-- the variant this file exists to preserve.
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
        -- Clamped rather than wrapped: a wrapped quantity is a plausible-looking
        -- lie and a clamped one is at worst a bound the reader can see.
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

-- Install the accumulator onto a block with its verdict. `exemptAmbiguousTruncated`
-- is the `auctions` block's exemption (§5.1 item 2): no destructive family computes
-- over it and it is never a move endpoint, so a truncated ambiguity list there
-- withholds no safety property — while an active auctioneer routinely exceeds the
-- key cap and would otherwise refuse action-task generation account-wide for a
-- block nothing acts on.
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

-- A block that observed nothing. Rows, ambiguity and scope are cleared with it:
-- the desktop refuses a non-observing block that carries a clock, and the ingest
-- refuses one that carries items, so a stored contradiction would cost the whole
-- capture rather than the one field.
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
--
-- Each returns true when it published a verdict onto the block, false when the
-- walk was ABANDONED — the liveness gate found the frame shut mid-sweep — in which
-- case the previous block stands untouched and its clock does not move. That is
-- the definition of "interrupted": a sweep spanning many turns can straddle
-- BANKFRAME_CLOSED or MAIL_CLOSED, and turns 3..N would then read a shut frame,
-- get 0 slots without raising, complete, and publish `observed` with a fabricated
-- empty list — inverting the "unknown is not zero" property the whole coverage
-- vocabulary is built on and feeding a phantom surplus to a vendor or destroy plan.

-- The walk is RESUMABLE (A4-9). The turn budget used to be consulted only between
-- blocks, so one block — a whole bank, every Warband tab — was walked inside the
-- frame that asked for it however large it was. With `resume` (the sweep) the walk
-- checks the turn's budget after every container and, with more to read, parks its
-- progress on the sweep and answers "yield"; the next turn picks it up where it
-- stopped. A walk that finds its progress belongs to another block starts afresh.
-- Nothing is installed until the last container is read, so a parked walk is never
-- half a block on disk.

-- The blocks only an open bank frame can read.
local BANK_GROUP = { bank = true, reagent_bank = true, warband_bank = true }

local function walkContainers(self, block, containers, at, scope, budget, liveness, resume)
    local progress = resume and resume.progress
    if progress and progress.loc ~= block.loc then progress = nil end
    local accumulator, slotsSeen, first
    -- Whether every OCCUPIED slot this walk saw could be named. An occupied slot the
    -- accumulator could not attribute is a read that under-reports the stock it is
    -- about to claim coverage of, and `observed` over an absent row is the exact
    -- inversion of "unknown is not zero" — worse than a `partial` verdict, because a
    -- solver acts on the first and declines to act on the second. walkEquipped has
    -- held this rule since it shipped; this is the container walk's half of it.
    local named
    if progress then
        containers, accumulator = progress.containers, progress.accumulator
        slotsSeen, named, first = progress.slotsSeen, progress.named, progress.index
    else
        accumulator, slotsSeen, named, first = newAccumulator(budget.remaining), 0, true, 1
    end
    if resume then resume.progress = nil end
    for index = first, #containers do
        local bag = containers[index]
        if liveness and not liveness() then return false end
        local slots = containerNumSlots(bag)
        slotsSeen = slotsSeen + slots
        for slot = 1, slots do
            local itemId, count, link = containerItem(bag, slot)
            if itemId or link then
                -- The id is the FALLBACK, not a second key. A slot answers both when
                -- the client has the item's data and an id ALONE while it is still
                -- fetching it, and the id-only reading is a real bag state rather
                -- than a corrupt one: counted under the base key, variant unknown.
                if not accumulator:add(link, count, budget.ambiguousCap, itemId) then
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
        -- Inventory.lua's trust gate (`scanBankIntoCache`), AGGREGATE exactly as the
        -- shipped one is: the container API answers 0 slots for a container it cannot read,
        -- which is indistinguishable from an empty one — and from an equipped bag
        -- SLOT with no bag in it, which is the ordinary state of most players'
        -- fourth bag. Only "zero across the whole set" is evidence that the client
        -- did not answer, and installing an empty read over a good one is not a
        -- smaller snapshot but a WRONG one.
        return false
    end
    -- The visit's anchor for BANK_NARROW_MIN_SEPARATION (below), stamped on the first
    -- bank-group read that got past the trust bail — installed or refused, and never
    -- advanced within the visit, Inventory.lua's `bankFirstReadAt` rule.
    local bankGroup = BANK_GROUP[block.loc]
    if bankGroup and not state.bankFirstReadAt then state.bankFirstReadAt = frameSeconds() end
    -- The completeness floor, the shipped bank gate's other half: a read NARROWER
    -- than the widest this block has already answered with is a frame that has
    -- stopped answering for part of itself. Recorded per block rather than per
    -- visit, because the blocks that need it (bank, reagent bank, Warband) are read
    -- on their own trigger and the carried bags are not read against a floor at all.
    local floor = state.widest[block.loc]
    local complete = named
    if floor and slotsSeen < floor then
        -- MARK, never refuse — EXCEPT a bank-group block's first read of the visit,
        -- Inventory.lua's scanBankIntoCache rule for the same client fact. That read is
        -- not newer evidence about the containers that did not answer (a bank bag
        -- whose container cache has not repopulated since the zone-in answers 0
        -- slots, like an empty bag slot), and installing it deletes their rows while
        -- the block still reads as the bank — carried into every later session. So
        -- the reading the block holds stands, until the narrow answer has held for
        -- BANK_NARROW_MIN_SEPARATION: a bank that really narrowed is then taken, and
        -- marked. The floor survives the session because OnLocationsBankOpened seeds
        -- it from the width the character record's bank rows were read at.
        if bankGroup and not state.bankInstalled[block.loc] then
            local separation = math.max(0, BBB.StoredBound(BBB.BANK_NARROW_MIN_SEPARATION, 10))
            if (frameSeconds() - state.bankFirstReadAt) < separation then return false end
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
                -- A link the key grammar cannot name at all. The slot is occupied
                -- and unreadable, which is a partial read rather than an empty one.
                complete = false
            end
        end
        budget.rows = budget.rows + 1
    end
    budget.remaining = accumulator.remaining
    accumulator:install(block, complete, at)
    return true
end

-- The bank, in the container map Containers.lua owns. `unsupported` is NEVER this
-- block's answer: a missing BANK_CONTAINER names the OTHER API (retail 11.2+'s
-- character bank TABS), not an absent bank — ECW-W3-17's stated trap — so an
-- unknown layout is `not_observed`, which says "we could not look" rather than
-- "this client has no bank".
local function walkBank(self, block, at, budget, liveness, resume)
    -- With the frame shut this answers only for a block holding no reading: capture()
    -- carries one that does (carriedWhileShut), here and for the two walks below.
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

-- The reagent bank, DERIVED BY CALLABILITY. The client publishes a container id for
-- it or it has none; a positive capability signal is a published index the
-- container API answers slots for.
local function walkReagentBank(self, block, at, budget, liveness)
    -- Bounded HERE rather than through Containers.containerIndex, whose floor is
    -- BANK_CONTAINER (-1) precisely because the keyring (-2) and the reagent bank
    -- (-3) sit below it and every OTHER walk in this addon must refuse them. This
    -- is the one walk whose subject is that container, so it states its own floor
    -- against the same ceiling rather than widening the shared one.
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

-- The Warband bank: account-scoped stock, so the block carries the `account`
-- shared-scope key. `unsupported` when C_Bank is absent, when the Account bank type
-- is not published, or when the client publishes a viewable-type list that does not
-- name it — each of which is a statement about the client rather than about a read
-- that has not happened.
local function warbandTabs()
    local bank = _G.C_Bank
    if type(bank) ~= "table" or type(bank.FetchPurchasedBankTabIDs) ~= "function" then
        return nil
    end
    -- The same type test at both depths as the reagent-bag read above. An
    -- unreadable namespace answers `unsupported` through the safeInteger refusal
    -- below, which is already this function's answer for a client that does not
    -- publish the Account bank type at all.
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

-- Whether the stored character record under this key belongs to a character that was
-- deleted and recreated under the same name — Collectors.lua's rule
-- (`BBB.CharacterRecordRecreated`, a stored level above the live one), asked here
-- because a login sweep runs before any collector has replaced that record, and the
-- key carries no identity token: the dead character's ledger, mailbox and stored
-- location blocks would all be read as this one's. Feature-detected, and false where
-- the rule cannot be asked, which is the behaviour before it existed.
local function recreatedRecord(entry)
    local rule = BBB.CharacterRecordRecreated
    if type(rule) ~= "function" then return false end
    return rule(entry, BBB.ClientCall(_G.UnitLevel, "player")) and true or false
end

-- ── An owned listing's end of life ──────────────────────────────────────────
--
-- OwnedAuctions.lua re-reads the owner list only at an auction house, so a listing
-- that expired or sold while the player was away stays an ACTIVE row until the next
-- visit — while its items come home in the mailbox, or its money does. The band it
-- was read in bounds how long it could still have run from that reading: Medium ends
-- within 2 h, Long within 12 h (or the client's own Long edge, where that is later),
-- and Very Long within 48 h, the longest listing any house offers. Band 1 is Short,
-- but it is also the value the ledger stores for a row that stated no band
-- (OwnedAuctions.lua `clampBand`), so it takes the 48-hour ceiling, as does any band
-- that does not read. Past its ceiling a listing has certainly ended.
local OWNED_BAND_CEILING_SECONDS = { [2] = 2 * 3600, [3] = 12 * 3600 }
local LONGEST_LISTING_SECONDS = 48 * 3600

--- Whether an owned listing read at `readAt` in time-left `band` (1..4) has certainly
--- ended by `now`, both in server seconds. False wherever either clock does not read:
--- a listing is ended only on evidence. The one rule for every reader of the ledger —
--- this file's auctions block and the Dashboard's item value and listings count.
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

-- The auction block reads the ledger OwnedAuctions.lua already banked. No new
-- query — the owner list is a server request with its own debounce and its own
-- visit gate, and a location sweep issuing one would be a second, unpaced caller
-- on the same slot. Base keys only, by construction: the stored 6-tuple carries no
-- variant field, so a variant here would be invented rather than read.
--
-- A ledger banked under another collection generation is not this grant's to carry,
-- the mail block's rule. The login sweep runs before any collector has replaced the
-- previous era's character record (EnsureCharacterEntry), so without it the new
-- generation's first location record relabelled the old era's listings as its own.
--
-- The block keeps the READING's clock, and holds the listings that could still be at
-- the house at `now`, the sweep's own clock: one past its end of life
-- (`BBB.OwnedAuctionEnded`) is in the mailbox or sold, and the site counts this
-- block's stock toward a restock floor beside the mail block that reads it there.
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
        -- A SOLD row is money on its way to the mailbox, not an item at the house
        -- (Dashboard.lua and AHCancel.lua read it the same way). The wire's `{k,q}`
        -- carries no status, and the site counts this block's stock toward a
        -- restock floor, so a sold stack counted here was stock the account no
        -- longer has, until the next visit replaced the ledger.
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

-- The mail block re-reads the reading Mail.lua banked on the character record (the
-- owner's 2026-09-25 reversal of ESC-04's mail half), in the auction block's shape and
-- for its reason: the inbox is walked once, inside Mail.lua's throttled sweep, and a
-- second walk here would be a second caller on the same mail UI rebuild. So it takes no
-- frame belief either — the reading was taken while the mailbox answered, and Mail.lua's
-- own trust gates decided that it was one.
--
-- Its clock is the READING's (`mail.at`), not this sweep's, exactly as the auction
-- block dates itself by the ledger's `at`: a login sweep a week after the last visit
-- must not re-date a week-old mailbox. A reading from another collection generation is
-- not this grant's to carry, and a record with no reading — a character that has not
-- opened a mailbox under this grant — is `not_observed`, never an empty mailbox.
--
-- Base keys only, by construction: the reading keeps an item id and a count, so a
-- variant here would be invented rather than read. A row the reading's own bounds
-- refuse lowers the block to `partial` rather than vanishing from a total that claims
-- to be whole.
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
--
-- A throttle bounds FREQUENCY, not cost, and one sweep is materially larger than
-- anything the shipped throttles were sized against. So this takes the scanner's
-- chunked-turn shape (Scanner.lua's SCAN_ROWS_PER_TICK / SCAN_WORK_BUDGET_MS):
-- rows per turn and a per-turn millisecond budget, continuation across
-- C_Timer.After, pcall containment per turn, and a partial sweep that NEVER
-- publishes a block.
--
-- IT ALSO YIELDS TO A RUNNING SCAN CRAWL. SCAN_WORK_BUDGET_MS is a per-FRAME norm
-- rather than a per-consumer allowance, and a BAG_UPDATE_DELAYED-triggered sweep
-- can otherwise run beside a paged crawl and put two budgets in one frame. This is
-- a READ of the scanner's own published state (GetScanProgress().running), never a
-- new lever: the yield costs a frame, and the crawl's pacing is untouched.
local function crawlInFlight(self)
    if type(self.GetScanProgress) ~= "function" then return false end
    local ok, progress = pcall(self.GetScanProgress, self)
    return ok and type(progress) == "table" and progress.running and true or false
end

-- The container walks take the sweep as their `resume` handle (see walkContainers).
local WALKS = {
    bags = function(self, ctx, block)
        return walkContainers(self, block, carriedContainers(), ctx.at, nil, ctx.budget,
            nil, ctx)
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
    -- ESC-04's one remaining deferred class. It still answers a verdict.
    guild_bank = function(self, ctx, block)
        markUnobserved(block, "not_observed")
        return true
    end,
    -- Rows the resolved container map could not attribute. The walks above iterate
    -- exactly the containers the map names, so this is normally empty — and it is
    -- re-derived only on the publish path, which is what keeps a bag update at two
    -- blocks rather than three.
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

-- Which blocks a trigger invalidates. Every cost statement in this file is about a
-- full nine-block sweep, and nothing said a BAG_UPDATE_DELAYED may re-read only
-- `bags` — so the obvious implementation re-walks all nine on every bag update, and
-- the chunked-turn budget bounds per-frame cost rather than total work per trigger.
-- An unchanged block carries its previous clock and verdict forward, which is also
-- what makes the per-block clocks meaningful rather than nine copies of one time.
local TRIGGER_BLOCKS = {
    bags = { "bags", "equipped" },
    bank = { "bank", "reagent_bank", "warband_bank" },
    mail = { "mail" },
    equipment = { "equipped" },
    auctions = { "auctions" },
    all = LOCATION_KINDS,
}

-- Whether a sweep that names a bank-group block with the frame SHUT carries the block
-- forward instead of walking it. Spec 07 §9.3's coverage table makes the bank
-- `not_observed` only when the frame was "never opened this session and no cached
-- read", and the shut-frame sweeps are the publish path's — a loading screen, the end
-- of a collection batch — which learn nothing about what is inside the bank: a block
-- holding a reading (this session's, or the stored record's under this grant) keeps
-- it, verdict and clock with it, like any block the trigger never named. The walk
-- still runs for a block holding no reading, whose honest answer is `not_observed`,
-- and for one the applied map switched off, because `disabled` is the account's own
-- choice rather than a fact about the frame and lands on whichever sweep comes next.
local function carriedWhileShut(location, block, settings)
    return BANK_GROUP[location] and not state.bankOpen and OBSERVING[block.cov]
        and settings.map[location] and true or false
end

local function publish(self, key, region, generation, blocks, settings)
    -- THE WOW FOREVER RULESET, re-read at the write (Bridge.lua `ConfirmRulesetKey`).
    -- `key` and `region` were fixed when the sweep STARTED, and a sweep spans timer
    -- turns: one that began under a normal reading and finishes after the client
    -- reports Hardcore would write this Hardcore character's locations back under the
    -- normal key — after the ruleset reset had withdrawn them, and with nothing left
    -- to withdraw them again. Refused, and a contradiction re-keys the session.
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

    -- The ordinal is the desktop's transmission watermark VALUE, so it must be
    -- monotonic within a generation and must survive a reload. Derived from the
    -- table rather than from a session counter for exactly that reason.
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

    -- Newest record per character; prune by oldest capture when the character cap
    -- is hit, never the current character. PruneCharacters' rule, one table over.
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
--
-- LOCATIONS_MAX_KEYS_PER_CHARACTER is what Collectors.lua's AGGREGATE BUDGET bills per
-- character, so it bounds the rows of all nine blocks of one stored record TOGETHER.
-- A sweep re-walks only the blocks its trigger invalidates (TRIGGER_BLOCKS) and
-- carries the rest forward, so a budget seeded with the whole cap per sweep let each
-- trigger spend it once: bags 3,000 + equipped 40 + the bank group 3,000 + auctions
-- 500 in one record. Two steps hold the sum, and every cut they make is stated.
--
-- SIZING, in capture() where the job list is final: the budget is the cap less the
-- rows of every block the sweep will NOT re-walk, a bank-group block the shut frame
-- carries forward (carriedWhileShut) among them. Those rows are the current
-- statement of a place this trigger had no reason to doubt (a bag update must not
-- erode a bank reading only a bank visit can renew), so they are reserved. A block
-- the sweep DOES re-walk is being replaced, so its old rows count against nothing:
-- its re-walk reuses its own share, and so do the blocks beside it, which is what
-- lets a withdrawal land in the bags out of the bank's old share instead of being
-- refused for it. Reserving the re-walked blocks too would size an open-bank bag
-- update's bags against a bank block that same sweep is about to replace.
--
-- THE FIT, the sweep's last act before publish(), is for what sizing cannot see
-- coming, so it MEASURES the record rather than trusting the running count:
--   * an abandoned walk (a frame shut mid-sweep, zero slots across the set, a raise)
--     leaves its previous rows standing, and sizing never reserved them: the walks
--     beside it may already have spent that share;
--   * a record this invariant did not write (the per-sweep budget before it, a hand
--     edit, a cap lowered since) can hold more than the cap in blocks the sweep never
--     re-walks, and seedBlocks carries those in as they are.
-- Any excess is cut first from a block the sweep set out to re-read and could not
-- (the trigger itself called those rows stale, and a fresh reading beats them), then
-- from the carried-forward blocks, and last, a line sizing never lets it reach, from
-- this sweep's own reads; within each rank from the END of LOCATION_KINDS, so the
-- auction ledger (never a move endpoint, §5.1 item 2) gives way before any stock a
-- move can use. It runs beside publish() rather than inside it because the ranks are
-- the sweep's, and publish() has no other caller.

-- Cut a block to its first `keep` rows and state it the way Accumulator:install
-- states the key cap's own cut: `trunc`, with an observing verdict lowered to
-- `partial`. A non-observing block's rows are no observation (the desktop drops them
-- as a contradiction), so there is no verdict to lower. The FIRST rows are kept
-- because they are the walk's own order, so a cut reads as the cap having stopped
-- that walk sooner. A fresh table rather than a trim in place: publish() hands the
-- RAM rows to the stored record, and the record still on disk must go on describing
-- exactly what it claimed until the new one replaces it. Returns the rows kept.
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

-- One block's walk, with the settings map consulted first. Extracted because the
-- turn loop below has two exits — the budget one and the no-timer one — and two
-- copies of "which walk, under which switch, and what an abandoned walk means"
-- would be two chances for them to disagree about a verdict.
local function runSweepJob(self, sweep, location)
    local walk, block = WALKS[location], sweep.blocks[location]
    if not (walk and block) then return end
    if not sweep.settings.map[location] and location ~= "unknown" then
        -- A location the applied map says is off is `disabled`, never
        -- `not_observed`: the two are different facts and only one of them is the
        -- account's own choice.
        markUnobserved(block, "disabled")
        sweep.fresh[location] = true
        return
    end
    local ok, published = pcall(walk, self, sweep, block)
    if ok and published == "yield" then return "yield" end
    if not ok or not published then
        -- The walk was abandoned (a frame shut mid-sweep) or raised. The previous
        -- block stands and its clock does not move, and its rows, which sizing never
        -- reserved, are what fitToKeyCap cuts first.
        sweep.abandoned = true
        return
    end
    -- Set once and never cleared: when a close-time flush (OnLocationsBankClosed)
    -- re-reads this block inside the walk that then abandons it, the block still
    -- holds this sweep's reading.
    sweep.fresh[location] = true
end

local function runSweepTurn(self)
    local sweep = state.sweep
    if not sweep then return end

    -- The scanner's crawl owns the frame it is running in. Yield the TURN rather
    -- than spending a budget beside it; the sweep is fully resumable.
    if crawlInFlight(self) then
        if type(_G.C_Timer) == "table" and type(_G.C_Timer.After) == "function" then
            pcall(_G.C_Timer.After, 0, function() runSweepTurn(self) end)
            return
        end
        -- No timer to resume from, so there is nothing to yield TO: spending the
        -- turn here is strictly better than dropping the sweep on the floor.
    end

    local budget = sweep.budget
    budget.rows = 0
    local started = frameSeconds()
    local limit = rowsPerTick()
    local milliseconds = workBudgetMs() / 1000

    local hasTimer = type(_G.C_Timer) == "table" and type(_G.C_Timer.After) == "function"
    -- The budget is a PACING device, not a correctness one, so it is only consulted
    -- where there is a timer to resume from. A client with no C_Timer finishes the
    -- sweep in this turn rather than leaving it half-walked for ever. Published on
    -- the sweep so a container walk can ask it between containers, not only this
    -- loop between blocks.
    sweep.shouldYield = function()
        return hasTimer and (budget.rows >= limit
            or (milliseconds > 0 and (frameSeconds() - started) >= milliseconds))
    end
    while sweep.next <= #sweep.jobs do
        -- A walk that parked itself mid-block keeps its job; the next turn resumes it.
        if runSweepJob(self, sweep, sweep.jobs[sweep.next]) == "yield" then break end
        sweep.next = sweep.next + 1
        if sweep.shouldYield() then break end
    end

    if sweep.next <= #sweep.jobs then
        pcall(_G.C_Timer.After, 0, function() runSweepTurn(self) end)
        return
    end

    state.sweep = nil
    fitToKeyCap(sweep)
    publish(self, sweep.key, sweep.region, sweep.generation, sweep.blocks, sweep.settings)
end

-- Start (or extend) a sweep over the blocks a trigger invalidates. `trigger` is one
-- TRIGGER_BLOCKS name or a list of them, whose blocks are walked as one union.
local function capture(self, trigger)
    local region = grant(self)
    if not region then return false end
    if state.batch then
        -- MAIL_INBOX_UPDATE is both a capture trigger and the event every inbox take
        -- fires, so an unsuppressed twelve-mail collection would schedule up to
        -- twelve full sweeps. The batch raises a flag and we re-capture once at the
        -- end.
        state.pendingAfterBatch = true
        return false
    end
    local key = self:GetCharacterKey(region)
    if not key then return false end
    claimStateFor(key)
    local generation = self:CollectionGeneration()
    if not generation then return false end
    -- A record keyed here by a character that was deleted and recreated under this
    -- name is not this character's to carry: its blocks leave RAM and disk before
    -- anything is seeded from them (see recreatedRecord). Asked on every capture,
    -- because the character record keeps the dead level until a collector replaces it.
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

    -- A trigger that lands while a sweep is in flight REPLACES it rather than
    -- queueing behind it: both sweeps write into the same block set, and the new
    -- one's job list is the newer statement of what is stale. What the replaced
    -- sweep had NOT reached yet is carried over behind it (A4-8) — dropped, a bag
    -- update landing inside the login sweep stranded `auctions` and `unknown`, and
    -- one landing inside a bank sweep stranded the Warband block, until some later
    -- trigger happened to name them again.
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
    -- A bank-group block the shut frame cannot re-read leaves the job list here, while
    -- it is still final, so the sizing below reserves its rows and the fit ranks it
    -- as carried forward: a bags reading that grew across a loading screen must not
    -- spend the bank's share of the key cap (see carriedWhileShut).
    local walked = {}
    for _, location in ipairs(jobs) do
        if carriedWhileShut(location, blocks[location], settings) then
            seen[location] = nil
        else
            walked[#walked + 1] = location
        end
    end
    jobs = walked
    -- The key cap's SIZING (stated above fitToKeyCap), done HERE because this is where
    -- the job list is final: a block the replaced sweep had not reached is in it, so
    -- it is re-walked out of the pool rather than reserved beside it.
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
        -- The fit's ranks: the blocks sizing reserved, and those this sweep has
        -- published a verdict onto.
        reserved = reserved,
        fresh = {},
        budget = { rows = 0, remaining = math.max(0, keyCap() - held),
            ambiguousCap = ambiguousCap() },
    }
    runSweepTurn(self)
    return true
end

-- ── The bag and bank-slot throttle (A4-9) ───────────────────────────────────
--
-- BAG_UPDATE_DELAYED fires per change — a vendor-all, a looting burst, a bank sort —
-- and every one started a sweep whose first turn walked every carried bag (and, with
-- the bank open, the whole bank) inside the event. Inventory.lua bounds the same
-- burst with a leading edge and one trailing read; this is that shape. The first
-- trigger of a window captures at once, so a lone move lands immediately; the rest
-- collapse into ONE trailing capture over the union of what they asked for.
--
-- Declared HERE rather than in Constants.lua, like Inventory.lua's
-- BANK_RESCAN_THROTTLE beside the code it bounds, and read at call time through the
-- shared stored-bound rule: an unreadable value is the shipped window, never 0,
-- while an explicit 0 still means "no throttle".
BBB.LOCATIONS_RESCAN_THROTTLE = BBB.LOCATIONS_RESCAN_THROTTLE or 0.5 -- seconds

local function runDeferred(self)
    local deferred = state.deferred
    state.deferred = nil
    state.rescanArmed = false
    if not deferred then return end
    local triggers = {}
    for _, name in ipairs({ "bags", "bank" }) do
        if deferred[name] then triggers[#triggers + 1] = name end
    end
    if #triggers == 0 then return end
    state.rescanAt = frameSeconds()
    capture(self, triggers)
end

local function throttledCapture(self, triggers)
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
    -- The owner the trailing read was armed for: a character switch replaces the
    -- whole state set, and a stale timer must not read the next character's bags.
    local owner = state.owner
    local armed = BBB.ClientAfter(throttle, function()
        if state.owner ~= owner or not state.rescanArmed then return end
        runDeferred(self)
    end)
    -- No timer to serve the deferral: read now rather than never.
    if armed == false then runDeferred(self) end
end

-- Finish an in-flight sweep in this call rather than across turns. For the one
-- moment that cannot wait for the next frame: the bank closing, after which every
-- bank job would abandon. Bounded, so a sweep that never ends costs a bounded loop.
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
-- Every one of them is a listener on Collectors' fan-out, at a priority BEHIND the
-- shipped consumers, and every one of them re-checks the consent grant: a
-- revocation lands as a fresh AppData.lua policy and nothing re-registers events.

function BBB:OnLocationsEnteringWorld()
    local region = grant(self)
    if not region then return end
    claimStateFor(self:GetCharacterKey(region))
    -- Neither frame can be open across a zone change, a portal or a login. The
    -- cheap way to drop a stale belief that would otherwise authorize a read of
    -- containers that answer nothing. Dropping the belief retires no READING: the
    -- sweep below carries the bank group's last one forward (carriedWhileShut).
    state.bankOpen = false
    state.mailOpen = false
    state.inboxVouched = false
    capture(self, "all")
end

-- A bag update is a BANK update too while the bank is open (A4-4). A move into or
-- out of a bank bag or a bank tab fires BAG_UPDATE/BAG_UPDATE_DELAYED — Classic's
-- PLAYERBANKSLOTS_CHANGED covers the generic slots and the bag slots, and Retail's
-- bank listens to BAG_UPDATE — so re-walking `bags` alone left a deposit in NEITHER
-- block and counted a withdrawal in BOTH, which is the phantom surplus the header
-- names, reached by an ordinary bank visit.
function BBB:OnLocationsBagUpdate()
    local triggers = { "bags" }
    if state.bankOpen then triggers[2] = "bank" end
    throttledCapture(self, triggers)
end

-- The width the character record's bank rows were read at (`inventory.bankSlots`,
-- Inventory.lua), which is the width of this file's bank block too: both walk
-- Containers.bankContainersToScan. Nil where there is none to trust, which is the old
-- behaviour exactly: no floor. A stale width is inert — the worst it does is hold a
-- narrow first read back for one separation — but a dead character's (see
-- recreatedRecord) is not this one's.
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
    -- A new visit gets a fresh separation anchor and a fresh "installed this visit"
    -- set: both answer questions about the visit. The completeness floor does not, and
    -- a floor that starts empty in a new session leaves that session's first bank read
    -- — the one most likely to be narrow — unguarded, so the bank block's floor starts
    -- from the width its rows were read at when this session has read no bank yet.
    state.bankFirstReadAt = nil
    state.bankInstalled = {}
    if not state.widest.bank then state.widest.bank = storedBankWidth(self, key) end
    capture(self, "bank")
end

function BBB:OnLocationsBankSlots()
    throttledCapture(self, { "bank" })
end

function BBB:OnLocationsBankClosed()
    if not grant(self) then return end
    claimStateFor(self:GetCharacterKey())
    -- A deferred bank read and a bank sweep still in flight are FLUSHED first, while
    -- the belief still stands: the close is the one read that cannot be retried, and
    -- a move deferred by the throttle would otherwise end the visit in neither block.
    -- Whether the containers still answer here is undocumented, so the flush is safe
    -- under both answers — a shut frame reads 0 slots, which walkContainers refuses
    -- to install, and the previous block stands.
    if state.bankOpen then
        if state.rescanArmed then runDeferred(self) end
        finishSweepNow(self)
    end
    -- The belief drops before anything LATER runs: a close-time sweep must read the
    -- frame as shut, which is what makes the straddle case abandon rather than
    -- publish a fabricated empty bank.
    state.bankOpen = false
end

function BBB:OnLocationsMailShow()
    if not grant(self) then return end
    claimStateFor(self:GetCharacterKey())
    state.mailOpen = true
    -- MAIL_SHOW alone does not vouch for the inbox: the interval between it and
    -- the first MAIL_INBOX_UPDATE is the one in which a live client answers zero
    -- mails for a mailbox that is not empty.
    state.inboxVouched = false
end

function BBB:OnLocationsMailInboxUpdate()
    if not grant(self) then return end
    claimStateFor(self:GetCharacterKey())
    if not state.mailOpen then return end
    -- The belief only. The `mail` block is re-read when Mail.lua has banked a new
    -- reading (OnLocationsMailbox below): this event reaches the fan-out before that
    -- throttled sweep has run, so a re-read here would bank the previous visit's items.
    state.inboxVouched = true
end

-- Mail.lua's sweep has written a new mailbox reading on this character's record: re-read
-- the `mail` block over it. Behind the same grant as every entry point here, and inside
-- a collection batch it waits for the batch's own re-capture like any other trigger.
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

function BBB:OnLocationsEquipmentChanged()
    capture(self, "equipment")
end

function BBB:OnLocationsOwnedAuctions()
    capture(self, "auctions")
end

-- MailAdapter raises this for the duration of an inbox collection batch, so twelve
-- takes cost one capture rather than twelve.
function BBB:SetLocationCaptureBatch(active)
    state.batch = active and true or false
    if not state.batch and state.pendingAfterBatch then
        state.pendingAfterBatch = false
        capture(self, "all")
    end
end

-- ── Init ────────────────────────────────────────────────────────────────────
--
-- The bank events below are already registered by Inventory.lua with a BARE
-- RegisterEvent (`BBB:InitInventory`), and AceEvent binds exactly ONE callback per
-- (addon, event): a second bare registration here would silently REPLACE the shipped
-- bank capture on the consented characters lane — with no error and no test that
-- would notice.
--
-- So this ADOPTS each shipped handler onto Collectors' fan-out at priority 0 before
-- registering its own listener behind it. AddEventListener re-asserts
-- RegisterEvent(event, "DispatchEvent") on every call, so after this runs the one
-- AceEvent callback is the fan-out and both handlers fire, in the shipped order.
-- Core:WireVersionGatedCollectors wires this file AFTER Inventory and OwnedAuctions
-- for exactly that reason: a bare registration made after ours would take the
-- callback back.
--
-- The three MAIL events adopt nothing. Mail.lua's handlers ride that file's own
-- private event frame (`BBB:InitMail` / `BBB:InitMailInvoices`), which no AceEvent
-- registration can replace — adopting them here as well would run each one twice per
-- event and walk the inbox twice.
--
-- Each registration is pcall'd SEPARATELY. AddEventListener ends in a bare
-- RegisterEvent, which RAISES on an event the client does not publish (the reason
-- OwnedAuctions.lua's `BBB:InitOwnedAuctions` states), and losing one listener must
-- cost one block rather than the module.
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
        -- The shipped handler is adopted only when it EXISTS: DispatchEvent reports
        -- a listener registered under a name the addon does not define, and a
        -- registration for a collector this flavor does not carry would spend that
        -- report on a file that was never meant to be there.
        if row.shipped and type(self[row.shipped]) == "function" then
            pcall(self.AddEventListener, self, row.event, row.shipped, 0)
        end
        pcall(self.AddEventListener, self, row.event, row.mine, 20)
    end
    pcall(self.AddEventListener, self, "PLAYER_ENTERING_WORLD",
        "OnLocationsEnteringWorld", 20)
end

-- Collectors.lua's EnsureCharacterEntry calls this when it replaces the character
-- record under `key` because the character was deleted and recreated under the same
-- name — the half of recreatedRecord's rule for a collector that got there first, after
-- which the character record no longer carries the dead level this file tests. A
-- record a sweep of THIS session published is already this character's own (every
-- capture asks recreatedRecord before it seeds anything), so it stays; one this session
-- has not touched is the dead character's and leaves disk before a sweep can seed it.
function BBB:DropInheritedLocationRecord(key)
    if not key or (state.owner == key and state.blocks) then return end
    local stored = self:GlobalTable("locations")
    if stored then stored[key] = nil end
end

-- ── Read-only accessors ─────────────────────────────────────────────────────
-- For /bbb locations (ES-LOG-20), the logistics surfaces and the suite. Copies,
-- because a caller that could mutate the live blocks could move a clock without
-- taking a reading.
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

Locations.LOCATION_KINDS = LOCATION_KINDS
Locations.SHARED_SCOPE_LOCATIONS = SHARED_SCOPE
Locations.ACCOUNT_SCOPE_KEY = ACCOUNT_SCOPE_KEY
Locations.SETTING_LOCATIONS = SETTING_LOCATIONS
Locations.COVERAGE_VERDICTS = COVERAGE_VERDICTS
Locations.DEFERRED_CONTENTS = DEFERRED_CONTENTS
Locations.TRIGGER_BLOCKS = TRIGGER_BLOCKS
Locations.defaultSettingsMap = defaultSettingsMap
