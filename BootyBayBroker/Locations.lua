-- Records where this character's stock is, as nine blocks per character, each with its own coverage
-- verdict, clock and rows, so a reader can tell "nothing there" from "we could not look". Every
-- entry point needs the player's consent (`grant`). The desktop parser (savedvars_locations.rs)
-- reads this store's shape. Rows are number triples `{ id, variant, qty }`, not strings, because
-- every distinct string adds a constant to a saved file that is near Lua 5.1's limit.

local _, BBB = ...

-- The desktop app's `LOCATION_KINDS` and the website's `PLAN_LOCATION_KINDS` hold the same names in
-- the same order: completeness counts all nine, and the settings hash walks the first eight.
local LOCATION_KINDS = {
    "bags", "equipped", "bank", "reagent_bank", "warband_bank",
    "mail", "auctions", "guild_bank", "unknown",
}

-- `unknown` is an outcome, not a place, so it has no switch.
local SETTING_LOCATIONS = {
    "bags", "equipped", "bank", "reagent_bank", "warband_bank",
    "mail", "auctions", "guild_bank",
}

-- The two verdicts that may carry rows or a clock. The others are `not_observed`, `unsupported`
-- (the client has no such place) and `disabled` (switched off in the settings).
local OBSERVING = { observed = true, partial = true }

-- Warband bank stock belongs to the account, not to the character that read it.
local ACCOUNT_SCOPE_KEY = "account"

-- Used until a delivered map is accepted. The guild bank is off because it is not the player's own.
local DEFAULT_SETTINGS_VERSION = 1
local function defaultSettingsMap()
    local map = {}
    for _, location in ipairs(SETTING_LOCATIONS) do
        map[location] = (location ~= "guild_bank")
    end
    return map
end

-- Used where the client does not publish `INVSLOT_LAST_EQUIPPED`.
local EQUIPPED_SLOTS = 19
local MAX_EQUIPPED_SLOTS = 40

-- ── Bounds ──────────────────────────────────────────────────────────────────
--
-- `BBB.StoredBound` keeps NaN out of a `for` bound.

-- Bounds all nine blocks of a record together, not one sweep; see `fitToKeyCap`.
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

-- The desktop app drops a row outside these bounds, so the row is refused here instead.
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
--
-- `GetTime` for intervals, since a time sync does not move it; server time for the stored stamps.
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
    return 0
end

-- `GetTime` stands still for the whole frame, so only the profiling clock can time a turn.
-- Milliseconds, or nil.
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
--
-- A container that claims more slots than this reads as one that did not answer.
local MAX_CONTAINER_SLOTS = 500

-- ── Module state ────────────────────────────────────────────────────────────
--
-- All per-character memory lives in this one table, so a character switch resets all of it. `blocks`
-- starts from the stored record, so an unchanged block keeps its verdict and clock. `batch`: a mail
-- to send is being filled, and one capture runs at its end. `signIn`: the generation of the website
-- sign-in whose `blocks` and `settings` these are.
local state
local function freshState(owner)
    return {
        owner = owner,
        signIn = nil,
        bankOpen = false,
        mailOpen = false,
        blocks = nil,
        sweep = nil,
        batch = false,
        pendingAfterBatch = false,
        settings = nil,
        rescanAt = nil,
        rescanArmed = false,
        deferred = nil,
        -- Each block's widest read this session, the floor a later read is measured
        -- against (the bank's seeded from the stored width; OnLocationsBankOpened), and
        -- the bags worn at the carried block's (followWornBags).
        widest = {},
        wornBags = nil,
        -- Reset per bank visit: when the first bank read came, how many slots each block was last
        -- installed from, the one planned re-read (`armBankRecheck`), and for `stoppedAnswering` a
        -- slot of either bank that held something at the last change, and whether the frame shuts.
        bankFirstReadAt = nil,
        bankInstalled = {},
        bankRecheck = nil,
        bankHeld = nil,
        bankShutting = false,
    }
end
state = freshState(nil)

-- A state with no owner is this character's own, named late, so it is kept.
local function claimStateFor(key)
    if not key or key == state.owner then return end
    if state.owner == nil then
        state.owner = key
        return
    end
    state = freshState(key)
end

-- The desktop app can bring another sign-in into a running game: nothing read under one goes into
-- another's record, and each account counts its own versions of the place map.
local function claimStateForSignIn(generation)
    if state.signIn ~= generation then state.blocks, state.settings = nil, nil end
    state.signIn = generation
end

-- ── The consent gate ────────────────────────────────────────────────────────
--
-- Answers the region too, so a caller cannot act on a different one than was checked.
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
-- The highest valid version wins; an invalid block falls back to the last accepted map, then the
-- default. Only the hash's shape is checked here, because the desktop app refuses to deliver a map
-- its hash does not describe.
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

-- Asked per sweep, because a newer version can arrive during a session.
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

-- A record from another collection generation (an earlier consent) seeds nothing.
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
-- Rows are keyed by item and variant. Where the key format cannot hold a slot's variant, it counts
-- under the base item and the id goes in `amb`: the count is certain, the version is not. Do not
-- mark the block `partial` for this, or gear with bonus ids would make every Retail capture
-- partial.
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

-- Answers whether the item could be named; a row the key cap refused was named, and sets
-- `truncated`. `fallbackId` is what a slot answers before the client has cached its link, so it
-- counts under the base item with the variant unknown.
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
        -- Clamped, because a wrapped quantity would look plausible.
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

-- The auctions block is exempt from `ambTrunc`: no move is planned from it, and an active seller
-- often passes the cap.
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

-- Cleared whole: the desktop app refuses a non-observing block that has a clock, the website one
-- that has items, and either refusal loses the whole capture.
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
-- Each answers true when it set a verdict, and false when it gave up, which leaves the previous
-- block and its clock standing. A walk that ran past the bank closing would otherwise read 0 slots
-- and record an empty bank. A container walk may also answer "yield" and continue next turn;
-- nothing is installed until its last container is read.

-- The blocks only an open bank frame can read.
local BANK_GROUP = { bank = true, warband_bank = true }

local capture

-- Re-reads a held-back narrow read once per visit, because a player standing at an unchanged bank
-- fires no further bank event.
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
    -- False when a slot could not be read, or the item in it not named: `observed` over a missing
    -- row is worse than `partial`, because a reader acts on it.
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
            local held, unreadable = BBB.Containers.readSlot(api, bag, slot, scratch)
            if unreadable then
                named = false
            elseif held and (held.itemId or held.link) then
                -- A slot answers only its id while the client still fetches the item's data.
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
        -- An unreadable container answers 0 slots, the same as an empty one, so only zero across
        -- the whole set means the client did not answer.
        return false
    end
    -- Set by the visit's first bank read that answered, and never moved after.
    local bankGroup = BANK_GROUP[block.loc]
    if bankGroup and not state.bankFirstReadAt then state.bankFirstReadAt = frameSeconds() end
    -- The completeness floor: a read NARROWER than this block's widest is a frame that
    -- stopped answering for part of itself. Per block, since the bank-group blocks are
    -- read on their own trigger and the carried bags' floor goes with a change of bag.
    local floor = state.widest[block.loc]
    local complete = named
    if floor and slotsSeen < floor then
        -- A narrow read is marked `partial`, except a bank block's first read of the visit: a bank
        -- bag the client has not loaded yet answers 0 slots, and installing that would delete its
        -- rows. The earlier reading stands until the narrow answer has lasted
        -- `BANK_NARROW_MIN_SEPARATION` seconds. Inventory.lua's `scanBankIntoCache` has the same
        -- rule.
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
    if bankGroup then state.bankInstalled[block.loc] = slotsSeen end
    accumulator:install(block, complete, at, scope)
    return true
end

-- The bags worn in the slots of `containers`, as one text, or nil where the client does not say.
local function wornBags(containers)
    local ns = rawget(_G, "C_Container")
    local slotOf = type(ns) == "table" and ns.ContainerIDToInventoryID or nil
    local worn = {}
    for _, bag in ipairs(containers) do
        if bag > 0 then
            local slot = BBB.PlainValue(BBB.ClientCall(slotOf, bag))
            if type(slot) ~= "number" then return nil end
            local link = BBB.PlainValue(BBB.ClientCall(_G.GetInventoryItemLink, "player", slot))
            worn[#worn + 1] = tostring(BBB.Containers.ParseItemLink(link) or "")
        end
    end
    return table.concat(worn, ",")
end

-- The carried bags' floor holds only while the same bags are worn: a smaller bag put on, or one
-- taken off, is a narrower read that is whole.
local function followWornBags(containers)
    local worn = wornBags(containers)
    if worn ~= nil and worn ~= state.wornBags then
        state.widest.bags, state.wornBags = nil, worn
    end
    return containers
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
                -- Occupied but unnameable: a partial read, not an empty slot.
                complete = false
            end
        else
            -- As a bag slot, a worn one answers only its id while the client still fetches the item's data.
            local id = BBB.ClientCall(_G.GetInventoryItemID, "player", slot)
            if type(id) ~= "nil" and not accumulator:add(nil, 1, budget.ambiguousCap, BBB.PlainValue(id)) then
                complete = false
            end
        end
        budget.rows = budget.rows + 1
    end
    budget.remaining = accumulator.remaining
    accumulator:install(block, complete, at)
    return true
end

-- Whether a bank has stopped answering while its frame shuts, so that its last reading stands. It
-- may then answer for fewer slots than this visit read, or for every slot with nothing in it though
-- it held something at its last change. Inventory.lua's `scanBankIntoCache` has the same rule.
local function stoppedAnswering(location, containers)
    if not state.bankShutting then return false end
    local slots = 0
    for _, bag in ipairs(containers) do slots = slots + BBB.Containers.numSlots(bag) end
    if slots == 0 or slots < (state.bankInstalled[location] or 0) then return true end
    return state.bankHeld ~= nil
        and BBB.Containers.occupiedSlot(containers, state.bankHeld) == nil
end

-- Never `unsupported`: a missing `BANK_CONTAINER` means the client uses bank tabs, not that it has
-- no bank.
local function walkBank(self, block, at, budget, liveness, resume)
    -- Reached with the bank shut only where the block holds no reading or is switched off;
    -- otherwise `capture` carries the block forward (`carriedWhileShut`).
    if not state.bankOpen then
        markUnobserved(block, "not_observed")
        return true
    end
    local containers = BBB.Containers.bankContainersToScan()
    if stoppedAnswering(block.loc, containers) then return false end
    if #containers == 0 then
        markUnobserved(block, "not_observed")
        return true
    end
    return walkContainers(self, block, containers, at, nil, budget, liveness, resume)
end

-- The Warband bank's tabs, or nil where this client has no such bank.
local function warbandTabs()
    local bank = _G.C_Bank
    if type(bank) ~= "table" or type(bank.FetchPurchasedBankTabIDs) ~= "function" then
        return nil
    end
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
    if stoppedAnswering(block.loc, containers or {}) then return false end
    -- A banker may show the character's bank alone: that says nothing of what this one holds.
    if OBSERVING[block.cov] and #(containers or {}) == 0 then return false end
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

-- Whether the stored record belongs to a deleted character of the same name. The login sweep runs
-- before any collector replaces that record.
local function recreatedRecord(entry)
    local rule = BBB.CharacterRecordRecreated
    if type(rule) ~= "function" then return false end
    local _, _, class = BBB.ClientCallAll(_G.UnitClass, "player")
    return rule(entry, BBB.ClientCall(_G.UnitLevel, "player"), class) and true or false
end

-- ── An owned listing's end of life ──────────────────────────────────────────
--
-- The most each time-left band can still run. The owner list is read only at an auction house, so a
-- listing that ended since still looks active. Band 1 (Short) takes the 48-hour ceiling, because
-- OwnedAuctions.lua also stores 1 where the band was unreadable.
local OWNED_BAND_CEILING_SECONDS = { [2] = 2 * 3600, [3] = 12 * 3600 }
local LONGEST_LISTING_SECONDS = 48 * 3600

--- Whether a listing read at `readAt` in time-left `band` (1..4) has certainly ended by `now`
--- (server seconds). False where either clock cannot be read.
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

-- Re-reads what OwnedAuctions.lua stored, because asking for the owner list is a paced server
-- request. The block keeps that reading's clock and leaves out listings that have ended, whose
-- items may be in the mail block already. A ledger from another collection generation is not used.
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
        -- A sold row is money on its way to the mailbox, not an item at the house.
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

-- Re-reads what Mail.lua stored and keeps that reading's clock, so a login does not make an old
-- mailbox look new. No reading is `not_observed`, never an empty mailbox.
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
-- Limited in rows and milliseconds per turn, and continued by timer. It waits while the old auction
-- house's scan (Scanner.lua) runs, because both share the frame.
local function crawlInFlight(self)
    if type(self.GetScanProgress) ~= "function" then return false end
    local ok, progress = pcall(self.GetScanProgress, self)
    return ok and type(progress) == "table" and progress.running and true or false
end

local WALKS = {
    bags = function(self, ctx, block)
        return walkContainers(self, block, followWornBags(BBB.Containers.carriedBags()), ctx.at,
            nil, ctx.budget, nil, ctx)
    end,
    equipped = function(self, ctx, block)
        return walkEquipped(self, block, ctx.at, ctx.budget)
    end,
    bank = function(self, ctx, block)
        return walkBank(self, block, ctx.at, ctx.budget, function() return state.bankOpen end,
            ctx)
    end,
    -- No client has a reagent bank, but the block must be there: a record needs all nine.
    reagent_bank = function(self, ctx, block)
        markUnobserved(block, "unsupported")
        return true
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
    -- The guild bank is never read, but the block must be there.
    guild_bank = function(self, ctx, block)
        markUnobserved(block, "not_observed")
        return true
    end,
    -- Rows no container explained: always empty at present, but the block must be there.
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

-- The blocks each trigger re-reads. The others keep their verdict and clock.
local TRIGGER_BLOCKS = {
    bags = { "bags", "equipped" },
    bank = { "bank", "reagent_bank", "warband_bank" },
    mail = { "mail" },
    equipment = { "equipped" },
    auctions = { "auctions" },
    all = LOCATION_KINDS,
}

-- Whether a bank block keeps its reading because the bank is shut and cannot be read. Not for a
-- block with no reading, nor for one switched off, which must become `disabled`.
local function carriedWhileShut(location, block, settings)
    return BANK_GROUP[location] and not state.bankOpen and OBSERVING[block.cov]
        and settings.map[location] and true or false
end

local function publish(self, key, region, generation, blocks, settings)
    -- Asked again at the write, because a sweep spans timer turns: one that began before WoW
    -- Forever's ruleset was known must not store a Hardcore character under the normal key.
    if type(self.ConfirmRulesetKey) == "function" and not self:ConfirmRulesetKey(region) then
        return false
    end
    if self:RegionUnsettled() then return false end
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
    identity.regionCertain = self:RegionCertain()

    -- The desktop app sends records past the last ordinal it saw, so this must rise within a
    -- generation and across reloads. That is why it comes from the stored table, and never lies
    -- below the server's clock: the app keeps its mark when the saved file is lost.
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
        ordinal = math.max(highest + 1, at),
        collectionGeneration = generation,
        identity = identity,
        settings = { version = settings.version, map = settings.map },
        blocks = ordered,
    }

    -- Past the cap the oldest capture goes, never the current character's.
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

-- ── The key cap bounds the record, not the sweep ────────────────────────────
--
-- A sweep re-reads only its trigger's blocks, so its budget (set in `capture`) is the cap less the
-- rows of the blocks it carries forward. `fitToKeyCap` then measures the whole record, for rows
-- that budget cannot see: an abandoned walk's old rows, or a cap that was lowered. Within a rank it
-- cuts from the end of `LOCATION_KINDS`, so auctions give way before stock that can be moved.

-- Builds a new table, because the stored record still holds the old rows. Returns the number kept.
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
    -- Rank 1 was to be re-read and could not be, 2 is carried forward, 3 was re-read.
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

local function runSweepJob(self, sweep, location)
    local walk, block = WALKS[location], sweep.blocks[location]
    if not (walk and block) then return end
    if not sweep.settings.map[location] and location ~= "unknown" then
        markUnobserved(block, "disabled")
        sweep.fresh[location] = true
        return
    end
    local ok, published = pcall(walk, self, sweep, block)
    if ok and published == "yield" then return "yield" end
    -- Where the walk gave up, the previous block stands with its clock; `fitToKeyCap` cuts its rows
    -- first.
    if not ok or not published then return end
    -- Never cleared: when the bank closes, a nested sweep can finish this block inside a walk that
    -- then gives up, and the block still holds this sweep's reading.
    sweep.fresh[location] = true
end

-- A scan runs for minutes, and each ask builds its progress table.
local CRAWL_RECHECK_SECONDS = 0.25
local resumeSweep

local function runSweepTurn(self)
    local sweep = state.sweep
    if not sweep then return end

    if crawlInFlight(self) then
        if type(_G.C_Timer) == "table" and type(_G.C_Timer.After) == "function" then
            pcall(_G.C_Timer.After, CRAWL_RECHECK_SECONDS, resumeSweep)
            return
        end
        -- With no timer to resume from, sweep now rather than never.
    end

    local budget = sweep.budget
    budget.rows = 0
    local started = workClockMs()
    local limit = rowsPerTick()
    local milliseconds = workBudgetMs()

    local hasTimer = type(_G.C_Timer) == "table" and type(_G.C_Timer.After) == "function"
    -- Yields only where a timer can resume the sweep; a client without `C_Timer` finishes in this
    -- turn.
    sweep.shouldYield = function()
        if not hasTimer then return false end
        if budget.rows >= limit then return true end
        if milliseconds <= 0 or started == nil then return false end
        local now = workClockMs()
        return now ~= nil and (now - started) >= milliseconds
    end
    while sweep.next <= #sweep.jobs do
        -- A walk that yielded keeps its job, and the next turn resumes it.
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

-- `trigger` is a `TRIGGER_BLOCKS` name or a list of them.
capture = function(self, trigger)
    local region = grant(self)
    if not region then return false end
    if state.batch then
        -- A capture now would show a mail half filled.
        state.pendingAfterBatch = true
        return false
    end
    local key = self:GetCharacterKey(region)
    if not key then return false end
    claimStateFor(key)
    local generation = self:CollectionGeneration()
    if not generation then return false end
    claimStateForSignIn(generation)
    -- Asked on every capture, because the dead character's record keeps its level until a collector
    -- replaces it.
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

    -- Both sweeps write the same blocks, so a new one replaces the one in flight and takes over the
    -- jobs it had not reached.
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
    -- Bank blocks a shut bank cannot answer leave the job list here, so the budget below counts
    -- their rows as carried forward.
    local walked = {}
    for _, location in ipairs(jobs) do
        if carriedWhileShut(location, blocks[location], settings) then
            seen[location] = nil
        else
            walked[#walked + 1] = location
        end
    end
    jobs = walked
    -- The key cap's budget: rows of blocks this sweep will not re-read are already spent.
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
        reserved = reserved,
        fresh = {},
        budget = { rows = 0, remaining = math.max(0, keyCap() - held),
            ambiguousCap = ambiguousCap() },
    }
    runSweepTurn(self)
    return true
end

-- ── The bag and bank-slot throttle ──────────────────────────────────────────
--
-- `BAG_UPDATE_DELAYED` fires per change, as in a bank sort or a sale of many items. The first
-- trigger captures at once and the rest share one capture at the window's end. 0 means no throttle.
BBB.LOCATIONS_RESCAN_THROTTLE = BBB.LOCATIONS_RESCAN_THROTTLE or 0.5 -- seconds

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

-- What `stoppedAnswering` goes by, noted as the bank opens and at each change of it.
local function noteBankHeld()
    state.bankHeld = BBB.Containers.occupiedSlot(BBB.Containers.bankContainersToScan(),
        state.bankHeld) or BBB.Containers.occupiedSlot(warbandTabs() or {})
end

local function throttledCapture(self, triggers)
    -- No timer without consent: `capture` would refuse the later read anyway.
    if not grant(self) then return end
    if state.bankOpen then noteBankHeld() end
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
    -- `claimStateFor` replaces the state for the next character, whose bags this timer must not
    -- read.
    local armedState = state
    local armed = BBB.ClientAfter(throttle, function()
        if state ~= armedState or not state.rescanArmed then return end
        runDeferred(self)
    end)
    -- No timer, so read now rather than never.
    if armed == false then runDeferred(self) end
end

-- For the bank closing: next frame every bank job would give up.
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
--
-- Each checks consent again, because a revocation arrives as data and unregisters nothing.

function BBB:OnLocationsEnteringWorld(event)
    local region = grant(self)
    if not region then return end
    claimStateFor(self:GetCharacterKey(region))
    -- No bank or mail window survives a zone change or a login. `BBB_REALM_SETTLED` replays this
    -- handler without one, so it leaves both as they are.
    if event ~= "BBB_REALM_SETTLED" then
        state.bankOpen = false
        state.mailOpen = false
    end
    capture(self, "all")
end

-- Moves between bags and bank fire `BAG_UPDATE_DELAYED` too: re-reading the bags alone would lose a
-- deposit and count a withdrawal twice.
function BBB:OnLocationsBagUpdate()
    throttledCapture(self, state.bankOpen and BAGS_AND_BANK_TRIGGER or BAGS_TRIGGER)
end

-- The slots the character record's bank was read at, or nil for no floor. A stale width only delays
-- a narrow first read once.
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
    -- With no bank read this session the floor starts from the stored width, since the session's
    -- first read is the likeliest to be narrow.
    state.bankFirstReadAt = nil
    state.bankInstalled = {}
    state.bankRecheck = nil
    state.bankHeld = nil
    state.bankShutting = false
    noteBankHeld()
    if not state.widest.bank then state.widest.bank = storedBankWidth(self, key) end
    capture(self, "bank")
end

function BBB:OnLocationsBankSlots()
    throttledCapture(self, BANK_TRIGGER)
end

function BBB:OnLocationsBankClosed()
    if not grant(self) then return end
    claimStateFor(self:GetCharacterKey())
    -- Finish the bank's reads while it still counts as open: they cannot be retried.
    if state.bankOpen then
        state.bankShutting = true
        if state.rescanArmed then runDeferred(self) end
        finishSweepNow(self)
    end
    state.bankOpen, state.bankShutting = false, false
end

function BBB:OnLocationsMailShow()
    if not grant(self) then return end
    claimStateFor(self:GetCharacterKey())
    state.mailOpen = true
end

-- Called by Mail.lua once it has stored what the mailbox holds.
function BBB:OnLocationsMailbox()
    if not grant(self) then return end
    claimStateFor(self:GetCharacterKey())
    capture(self, "mail")
end

function BBB:OnLocationsMailClosed()
    if not grant(self) then return end
    claimStateFor(self:GetCharacterKey())
    state.mailOpen = false
end

-- Throttled, because an equipment-set swap fires one event per slot.
function BBB:OnLocationsEquipmentChanged()
    throttledCapture(self, EQUIPMENT_TRIGGER)
end

function BBB:OnLocationsOwnedAuctions()
    capture(self, "auctions")
end

function BBB:SetLocationCaptureBatch(active)
    state.batch = active and true or false
    if not state.batch and state.pendingAfterBatch then
        state.pendingAfterBatch = false
        capture(self, "all")
    end
end

-- ── Init ────────────────────────────────────────────────────────────────────
--
-- AceEvent keeps one callback per addon and event, so registering the bank events again would
-- silently replace Inventory.lua's handlers. Those move onto the shared fan-out at priority 0, with
-- this file's listeners behind them, so wire this file after Inventory and OwnedAuctions.
-- Registering an event the client lacks raises, hence a pcall for each.
local ADOPTED = {
    { event = "BAG_UPDATE_DELAYED", shipped = "OnBagUpdate", mine = "OnLocationsBagUpdate" },
    { event = "BANKFRAME_OPENED", shipped = "OnBankOpened", mine = "OnLocationsBankOpened" },
    { event = "BANKFRAME_CLOSED", shipped = "OnBankClosed", mine = "OnLocationsBankClosed" },
    { event = "PLAYERBANKSLOTS_CHANGED", shipped = "OnBankSlotsChanged",
      mine = "OnLocationsBankSlots" },
    { event = "MAIL_SHOW", shipped = nil, mine = "OnLocationsMailShow" },
    { event = "MAIL_CLOSED", shipped = nil, mine = "OnLocationsMailClosed" },
    { event = "PLAYER_EQUIPMENT_CHANGED", shipped = nil,
      mine = "OnLocationsEquipmentChanged" },
}

function BBB:InitLocations()
    state = freshState(nil)
    for _, row in ipairs(ADOPTED) do
        -- The fan-out reports a listener that does not exist.
        if row.shipped and type(self[row.shipped]) == "function" then
            pcall(self.AddEventListener, self, row.event, row.shipped, 0)
        end
        pcall(self.AddEventListener, self, row.event, row.mine, 20)
    end
    pcall(self.AddEventListener, self, "PLAYER_ENTERING_WORLD",
        "OnLocationsEnteringWorld", 20)
end

-- For Collectors.lua, when it replaces a recreated character's record. A record this session's
-- sweep wrote is already the new character's and stays.
function BBB:DropInheritedLocationRecord(key)
    if not key or (state.owner == key and state.blocks) then return end
    local stored = self:GlobalTable("locations")
    if stored then stored[key] = nil end
end

-- ── Read-only accessors ─────────────────────────────────────────────────────
function BBB:LocationsState()
    local settings = state.settings
    return {
        bankOpen = state.bankOpen,
        mailOpen = state.mailOpen,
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
