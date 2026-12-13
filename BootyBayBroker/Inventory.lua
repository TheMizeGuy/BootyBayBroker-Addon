-- Inventory.lua — captures bag and last-known bank contents into the character record.
--
-- BAG_UPDATE_DELAYED is debounced so a looting burst collapses to one capture. Bank
-- containers are readable only while the bank frame is open, so BANKFRAME_OPENED captures
-- at once, and a RAM bank cache, refreshed (throttled) on every bag update while the frame
-- is open, is folded into every later bags-only capture.
-- Per item: {itemId, count, unboundCount, bankCount}. Beside the rows: includesBank, `at`
-- (bag read), `bankAt` (last live bank read) and `bankSlots` (that read's width). The
-- first three cross the wire (protocol.rs InventoryCapture), whose accepting schema is
-- strict: changing what one MEANS is a wire change, service first.

local _, BBB = ...

BBB.INVENTORY_DEBOUNCE = BBB.INVENTORY_DEBOUNCE or 30 -- seconds
BBB.INVENTORY_MAX_ITEMS = BBB.INVENTORY_MAX_ITEMS or 3000

-- Smallest gap between two full bank sweeps while the frame is open: BAG_UPDATE_DELAYED
-- fires once per item MOVE during a bank sort, and a full bank is hundreds of slots.
BBB.BANK_RESCAN_THROTTLE = BBB.BANK_RESCAN_THROTTLE or 0.5 -- seconds

-- How long a NARROWER bank read must hold before it replaces the wider reading the rows
-- carry: a bank bag whose container cache has not repopulated after a loading screen
-- (transient) looks exactly like an empty bank-bag slot (permanent), so time tells them
-- apart. A clockless client never adopts the narrowing, which keeps rows.
BBB.BANK_NARROW_MIN_SEPARATION = BBB.BANK_NARROW_MIN_SEPARATION or 10 -- seconds

-- Monotonic seconds: GetTime, then time, then 0, each called only if it is a function and
-- trusted only if it answers a number.
local function nowSeconds()
    for _, name in ipairs({ "GetTime", "time" }) do
        local probe = _G[name]
        if type(probe) == "function" then
            local ok, now = pcall(probe)
            if ok then
                local n = tonumber(now)
                if n and n == n then return n end
            end
        end
    end
    return 0
end

-- ALL character-scoped RAM state, in ONE table so claimStateFor resets it as a set: a
-- field surviving a character switch would write one character's bank into another's.
--   pending          — a debounced capture is armed
--   bankOpen         — the bank frame is open, so bank containers are readable
--   bankCache        — last-known bank: { order, items = {[id] = {count, unbound}},
--                      partial, at, slots }, kept across BANKFRAME_CLOSED. `partial`
--                      marks a cache known to miss bank stock; `at` and `slots` are the
--                      live read's time and width.
--   bankRescanAt     — when the last throttled rescan ran; per visit
--   bankRescanArmed  — a rescan is OWED; cleared only by a sweep that installed a cache
--   bankSlotsSeen    — width of the last read this visit installed (the close-path test)
--   bankSlotsSeenMax — the widest bank this character is known to have: the floor
--   bankFirstReadAt  — this visit's first read past the bails: the separation's anchor
--   bankRecheck      — the visit's one re-read of a held-back read (armBankRecheck)
--   overflowWarned   — the cap message is owed once per character
local function freshState(owner)
    return {
        owner = owner,
        pending = false,
        bankOpen = false,
        bankCache = nil,
        bankRescanAt = nil,
        bankRescanArmed = false,
        bankSlotsSeen = nil,
        bankSlotsSeenMax = nil,
        bankFirstReadAt = nil,
        bankRecheck = nil,
        overflowWarned = false,
    }
end

local state = freshState(nil)

-- Discard RAM state captured under another character; the stored snapshot re-seeds it. A
-- state no character owned yet is this character's own visit, named late: it is kept.
local function claimStateFor(key)
    if not key or key == state.owner then return end
    if state.owner == nil then
        state.owner = key
        return
    end
    state = freshState(key)
end

-- Containers.lua's map, predicates and slot read are resolved at call time, never at
-- load.

-- One slot through Containers.slotItem, raw: a raise reaches this file's handlers. An
-- absent isBound is unknown, and unknown fails toward BOUND: read as unbound it would
-- credit soulbound stock as auctionable.
local function slotFacts(bag, slot)
    local itemId, count, isBound, noValue, link = BBB.Containers.slotItem(bag, slot)
    if isBound == nil then isBound = true end
    return itemId, count, isBound, noValue, link
end

-- A held-back narrow read is read again once its separation has passed, at most once per
-- visit: a player standing at an unchanged bank fires no other bank event, so the record
-- would otherwise keep the held reading until one came.
local function armBankRecheck(self, delay)
    if state.bankRecheck then return end
    local visit = {}
    state.bankRecheck = visit
    BBB.ClientAfter(delay, function()
        -- claimStateFor and OnBankOpened replace the token; an installed read answered it.
        if state.bankRecheck ~= visit or not state.bankOpen or state.bankSlotsSeen then
            return
        end
        self:CaptureInventory()
    end)
end

-- Rebuild the bank cache from the live containers, installed only once the read is
-- trustworthy: an unreadable container answers 0 slots, and an empty cache over a good
-- one would claim an empty bank as fact. `atClose` (the OnBankClosed flush) also refuses
-- a read narrower than this visit's last installed one, so the flush is safe whether or
-- not the containers still answer there.
local function scanBankIntoCache(self, atClose)
    local items, order = {}, {}
    local localRows, countSlot
    if type(self.DashboardBankCounter) == "function" and type(self.CharacterCollectionAllowed) == "function"
        and self:CharacterCollectionAllowed() then
        localRows, countSlot = self:DashboardBankCounter()
    end
    local slotsSeen, kept, scrubbed = 0, 0, 0
    for _, bag in ipairs(BBB.Containers.bankContainersToScan()) do
        local slots = BBB.Containers.numSlots(bag)
        slotsSeen = slotsSeen + slots
        for slot = 1, slots do
            local rawId, rawCount, bound, noValue, link = slotFacts(bag, slot)
            local itemId = tonumber(rawId)
            local count = tonumber(rawCount)
            if itemId and count and itemId > 0 and count > 0 then
                kept = kept + 1
                if countSlot then countSlot(itemId, count, bound, noValue, link) end
                local b = items[itemId]
                if not b then
                    b = { count = 0, unbound = 0 }
                    items[itemId] = b
                    order[#order + 1] = itemId
                end
                b.count = b.count + count
                if not bound then b.unbound = b.unbound + count end
            elseif rawId ~= nil or rawCount ~= nil then
                -- The slot held something unreadable; an empty slot returns nothing.
                scrubbed = scrubbed + 1
            end
        end
    end
    -- Some container answered: not empty, though not necessarily complete.
    if slotsSeen == 0 then return end
    -- Everything returned failed the numeric check: a shape change, not an empty bank.
    if kept == 0 and scrubbed > 0 then return end
    if atClose and state.bankSlotsSeen and slotsSeen < state.bankSlotsSeen then return end
    -- Stamped once per visit, installed or not, so narrow reads cannot defer their own deadline.
    if not state.bankFirstReadAt then state.bankFirstReadAt = nowSeconds() end
    -- Measured against the widest width this character is known to have, so the visit's
    -- first read, the one most likely to be narrow, is measured too.
    local widest = state.bankSlotsSeenMax
    local partial = (widest ~= nil and slotsSeen < widest) or nil
    -- MARK, never refuse, except a narrow FIRST read: a narrowing after this visit
    -- installed a read is newer evidence and installs, marked partial; a narrow first read
    -- says nothing about the containers that did not answer, and installing it would
    -- delete their rows, so it waits out BANK_NARROW_MIN_SEPARATION. Refused before any
    -- counter moves.
    if partial and not state.bankSlotsSeen then
        -- A window: never shortened by an unreadable value; an explicit 0 adopts at once.
        local separation = math.max(0, BBB.StoredBound(BBB.BANK_NARROW_MIN_SEPARATION, 10))
        local waited = nowSeconds() - state.bankFirstReadAt
        if waited < separation then
            armBankRecheck(self, separation - waited)
            return
        end
    end
    state.bankSlotsSeen = slotsSeen
    if not widest or slotsSeen > widest then state.bankSlotsSeenMax = slotsSeen end
    -- `at` is the LIVE read's time (the bag `at` can be far newer), omitted on a
    -- clockless client; `slots` rides with the rows so the floor can be rebuilt from them.
    state.bankCache = { items = items, order = order, partial = partial,
        slots = slotsSeen, at = self:ServerNow() }
    -- A close flush can be the last read before the Dashboard's logout snapshot.
    -- Keep copy identity here, but repaint only when the collector files its counts.
    if not partial and localRows and type(self.DashboardStoreBank) == "function" then
        if self:DashboardStoreBank(localRows, state.bankCache.at) then state.bankCopiesChanged = true end
    end
    -- An installed sweep answers an owed rescan. Cleared only here, below the bails, so a
    -- sweep that read nothing leaves the arm for the deferred timer and the close flush.
    state.bankRescanArmed = false
end

-- Rescan the open bank, LEADING-EDGE throttled: the first bag update of a burst sweeps at
-- once and the rest arm one timer. OnBankClosed flushes an armed rescan before it drops
-- bankOpen.
local function rescanBankThrottled(self)
    -- A window: StoredBound with the shipped 0.5, never 0, which would remove the throttle.
    local throttle = math.max(0, BBB.StoredBound(BBB.BANK_RESCAN_THROTTLE, 0.5))
    local last = state.bankRescanAt
    if not last or (nowSeconds() - last) >= throttle then
        state.bankRescanAt = nowSeconds()
        scanBankIntoCache(self)
        return
    end
    if state.bankRescanArmed then return end
    state.bankRescanArmed = true
    -- claimStateFor replaces `state` for another character and keeps it for one named
    -- late, so the callback checks the table it was armed on.
    local armedState = state
    -- Unlike the capture debounce, the arm is NOT cleared when the timer does not take:
    -- it means "a sweep is owed", and OnBankClosed's flush, the one read that cannot be
    -- retried, depends on it. The leading edge reads the clock, not the arm.
    BBB.ClientAfter(throttle, function()
        -- Not ours any more, or already answered by a sweep that installed a cache.
        if state ~= armedState or not state.bankRescanArmed then return end
        if not state.bankOpen then
            state.bankRescanArmed = false
            return
        end
        state.bankRescanAt = nowSeconds()
        scanBankIntoCache(self)
    end)
end

-- Shape rules for the cells seedBankCacheFromStored reads back off disk: the wire's own
-- (protocol InventoryItemTuple, an int4 id and three non-negative int4 cells). A NaN id
-- would raise "table index is NaN" inside a handler that swallows it, every session, and
-- a NaN unbound cell makes PUC 5.1's `math.min(bankCount, nan)` answer bankCount,
-- reporting the whole bank as auctionable. Strings that coerce are accepted.
local INT4_MAX = 2 ^ 31 - 1

local function storedItemId(value)
    local id = tonumber(value)
    if not id or id <= 0 or id > INT4_MAX or id ~= math.floor(id) then return nil end
    return id
end

local function storedCount(value)
    local n = tonumber(value)
    if not n or n < 0 or n > INT4_MAX or n ~= math.floor(n) then return nil end
    return n
end

-- The bank read time off disk, held to a positive safe integer rather than INT4 (a clock
-- is not a count, and INT4_MAX is 2038); non-finite stamps are refused.
local function storedStamp(value)
    local n = tonumber(value)
    if not n or n <= 0 or n >= 2 ^ 53 or n ~= math.floor(n) then return nil end
    return n
end

-- Rebuild the last-known bank from a STORED capture: bankCache is RAM-only, and a bank
-- cannot change while the character is offline. `bankCount` is exact; the bank's unbound
-- share is not stored, so it is derived as the largest share provably in the bank, which
-- never OVER-reports auctionable stock.
local function seedBankCacheFromStored(inventory)
    if type(inventory) ~= "table" then return end
    -- A non-table `items` would raise in ipairs every session; refusing leaves
    -- includesBank false and the next capture overwrites the record.
    if type(inventory.items) ~= "table" then return end
    -- The BANK read time, carried with the bank half; absent reads as unstamped.
    local bankAt = storedStamp(inventory.bankAt)
    local bankSlots = storedCount(inventory.bankSlots)
    local items, order = {}, {}
    for _, row in ipairs(inventory.items) do
        local itemId = type(row) == "table" and storedItemId(row[1])
        local bankCount = itemId and storedCount(row[4])
            -- A repeated id would double the bank count and break the wire's
            -- bankCount <= count rule, dropping the row.
        if itemId and bankCount and bankCount > 0 and not items[itemId] then
            -- A PRESENT total the rules refuse makes the bag share unknowable, so no
            -- unbound share is inferred; an absent one falls back to the bank share.
            local total = storedCount(row[2])
            local invalidTotal = row[2] ~= nil and not total
            total = total or bankCount
            local unbound = storedCount(row[3]) or 0
            local bagCount = math.max(0, total - bankCount)
            items[itemId] = {
                count = bankCount,
                unbound = invalidTotal and 0
                    or math.max(0, math.min(bankCount, unbound - bagCount)),
            }
            order[#order + 1] = itemId
        end
    end
    -- A snapshot that claims the bank seeds even an empty one: "seen and empty".
    if inventory.includesBank then
        state.bankCache = { items = items, order = order, at = bankAt, slots = bankSlots }
        return
    end
    -- Bank rows without the claim are the INVENTORY_MAX_ITEMS case: the only copy of
    -- that reading, seeded as `partial` so the claim stays withheld.
    if #order > 0 then
        state.bankCache = { items = items, order = order, partial = true, at = bankAt,
            slots = bankSlots }
    end
end

-- The stored bank WIDTH for this character, and only the width: EnsureCharacterEntry has
-- not yet decided whether the record is this character's, and seeding rows from it could
-- re-publish a dead character's bank.
local function storedBankSlots(self)
    if type(self.GlobalTable) ~= "function" then return nil end
    local key = self:GetCharacterKey()
    if not key then return nil end
    local chars = self:GlobalTable("characters")
    if type(chars) ~= "table" then return nil end
    local entry = chars[key]
    if type(entry) ~= "table" or type(entry.inventory) ~= "table" then return nil end
    return storedCount(entry.inventory.bankSlots)
end

function BBB:InitInventory()
    -- A fresh Init missed events, so the bank is believed shut; the cache is kept.
    state.bankOpen = false
    -- Lifecycle events first, frame-tied ones last and each pcall'd: RegisterEvent raises
    -- on a retired event, and one retirement must not cost the logout flush.

    -- Through Collectors' fan-out: Gold registers PLAYER_LOGOUT too.
    self:AddEventListener("PLAYER_LOGOUT", "FlushInventoryOnLogout")
    -- Any world entry proves the bank is shut. Shared with Gold, so through the fan-out.
    self:AddEventListener("PLAYER_ENTERING_WORLD", "OnInventoryEnteringWorld")
    self:RegisterEvent("BAG_UPDATE_DELAYED", "OnBagUpdate")
    pcall(self.RegisterEvent, self, "BANKFRAME_OPENED", "OnBankOpened")
    pcall(self.RegisterEvent, self, "BANKFRAME_CLOSED", "OnBankClosed")
    -- BankFrame refreshes the main bank container (-1) from this event, not BAG_UPDATE.
    pcall(self.RegisterEvent, self, "PLAYERBANKSLOTS_CHANGED", "OnBankSlotsChanged")
end

-- Logout flush: rescue ONLY a pending capture. An unconditional one on an idle logout
-- would overwrite a bank-inclusive snapshot with a bags-only one.
function BBB:FlushInventoryOnLogout()
    claimStateFor(self:GetCharacterKey())
    if state.pending then self:CaptureInventory() end
end

function BBB:OnInventoryEnteringWorld(event)
    claimStateFor(self:GetCharacterKey())
    -- The realm edge's replay (Core.lua) is no world entry: an open bank stays open.
    if event ~= "BBB_REALM_SETTLED" then state.bankOpen = false end
    -- Arm the session's first capture: a session that loots nothing fires no bag event,
    -- and the logout flush needs `pending`.
    self:ScheduleInventoryCapture()
end

function BBB:OnBagUpdate()
    claimStateFor(self:GetCharacterKey())
    -- The cache must be current when the frame closes; the containers stop answering there.
    if state.bankOpen then rescanBankThrottled(self) end
    self:ScheduleInventoryCapture()
end

-- The main bank container's own change signal. It arms a capture too: nothing else writes
-- a change confined to that container before the session ends, and the bank rows cannot
-- be re-read without a visit.
function BBB:OnBankSlotsChanged()
    claimStateFor(self:GetCharacterKey())
    if state.bankOpen then rescanBankThrottled(self) end
    self:ScheduleInventoryCapture()
end

function BBB:OnBankOpened()
    claimStateFor(self:GetCharacterKey())
    state.bankOpen = true
    -- Per-visit state: the throttle window, the close-path floor, the separation anchor
    -- and its re-read (a timer the last visit armed stands down).
    state.bankRescanAt = nil
    state.bankSlotsSeen = nil
    state.bankFirstReadAt = nil
    state.bankRecheck = nil
    -- The completeness floor is per character, not per visit: it starts from the width
    -- the rows were read at (the RAM cache, else inventory.bankSlots off disk).
    state.bankSlotsSeenMax = (state.bankCache and state.bankCache.slots)
        or storedBankSlots(self)
    -- No sweep here: CaptureInventory sweeps the open bank itself.
    self:CaptureInventory()
end

function BBB:OnBankClosed()
    claimStateFor(self:GetCharacterKey())
    -- Flush a deferred rescan while the containers may still answer. BANKFRAME_CLOSED
    -- fires twice; flushing before bankOpen drops bounds it to the first.
    if state.bankRescanArmed and state.bankOpen then scanBankIntoCache(self, true) end
    state.bankRescanArmed = false
    state.bankOpen = false
end

function BBB:ScheduleInventoryCapture()
    if state.pending then return end
    state.pending = true
    -- Cleared on the table this timer was ARMED for: claimStateFor replaces `state`.
    local armed = state
    -- StoredBound: C_Timer.After raises on a non-numeric delay with `pending` latched.
    local delay = BBB.StoredBound(BBB.INVENTORY_DEBOUNCE, 30)
    local scheduled = BBB.ClientAfter(delay, function()
        armed.pending = false
        self:CaptureInventory()
    end)
    -- No timer: capture now and unwind, never unwind alone, or the logout rescue that
    -- `pending` gates is lost.
    if not scheduled then
        armed.pending = false
        self:CaptureInventory()
    end
end

-- Whether two stored inventory records hold the same rows and the same bank coverage.
-- The read's own clocks are left out: a capture that found nothing new is not a change.
local function sameInventoryRows(previous, current)
    if type(previous) ~= "table" or type(current) ~= "table" then return false end
    if previous.includesBank ~= current.includesBank
        or previous.bankSlots ~= current.bankSlots then
        return false
    end
    local before, after = previous.items, current.items
    if type(before) ~= "table" or type(after) ~= "table" or #before ~= #after then
        return false
    end
    for index = 1, #after do
        local was, now = before[index], after[index]
        if type(was) ~= "table" or type(now) ~= "table" then return false end
        for field = 1, 4 do
            if was[field] ~= now[field] then return false end
        end
    end
    return true
end

function BBB:CaptureInventory()
    claimStateFor(self:GetCharacterKey())

    -- The bank cache is refreshed before the bails and the consent gate; it is RAM-only.
    if state.bankOpen then scanBankIntoCache(self) end

    -- The bag pass runs BEFORE the upsert, which re-stamps capturedAt: bailing after it
    -- would re-date a stale snapshot past the helper's upload watermark.
    local agg = {}   -- itemId -> {itemId, count, unboundCount, bankCount}
    local order = {} -- insertion order of item ids (stable output)
    local unique = 0
    local capped = false
    -- Read once through StoredBound: comparing a count against a string raises.
    local maxItems = BBB.StoredBound(BBB.INVENTORY_MAX_ITEMS, 3000)

    local function rowFor(itemId)
        local row = agg[itemId]
        if row then return row end
        if unique >= maxItems then
            capped = true
            return nil
        end
        row = { itemId, 0, 0, 0 }
        agg[itemId] = row
        order[#order + 1] = itemId
        unique = unique + 1
        return row
    end

    local slotsSeen, kept, scrubbed = 0, 0, 0
    -- The carried bags only: the keyring, the reagent bank and the Warband tabs (and
    -- Warband gold) belong to no single character and would inflate every alt alike.
    for _, bag in ipairs(BBB.Containers.carriedBags()) do
        local slots = BBB.Containers.numSlots(bag)
        slotsSeen = slotsSeen + slots
        for slot = 1, slots do
            local rawId, rawCount, bound = slotFacts(bag, slot)
            local itemId = tonumber(rawId)
            local count = tonumber(rawCount)
            if itemId and count and itemId > 0 and count > 0 then
                kept = kept + 1
                local row = rowFor(itemId)
                if row then
                    row[2] = row[2] + count
                    if not bound then row[3] = row[3] + count end
                end
            elseif rawId ~= nil or rawCount ~= nil then
                scrubbed = scrubbed + 1
            end
        end
    end

    -- Read nothing is not "there is nothing": zero slots (a readable client always has a
    -- backpack) or every slot failing the numeric check keeps the stored capture
    -- untouched, so both bails come before the upsert.
    if slotsSeen == 0 then return end
    if kept == 0 and scrubbed > 0 then return end

    local entry = self:EnsureCharacterEntry()
    if not entry then return end

    -- Live containers win; else the session's first capture seeds from the stored tuple.
    if not state.bankCache then seedBankCacheFromStored(entry.inventory) end
    -- Bags fold first, so a cap drops bank stock, the half that cannot be re-read.
    local bankTruncated = false
    if state.bankCache then
        for _, itemId in ipairs(state.bankCache.order) do
            local b = state.bankCache.items[itemId]
            local row = rowFor(itemId)
            if row then
                row[2] = row[2] + b.count
                row[3] = row[3] + b.unbound
                row[4] = row[4] + b.count
            else
                bankTruncated = true
            end
        end
    end

    local items = {}
    for _, itemId in ipairs(order) do
        items[#items + 1] = agg[itemId]
        -- The public name for the desktop's name index (Names.lua).
        if type(self.RecordItemName) == "function" then self:RecordItemName(itemId) end
    end

    local previous = entry.inventory
    entry.inventory = {
        -- Do these rows COVER the bank? Withheld for no cache, a partial cache, or a fold
        -- that ran out of cap; bankCount cells stay exact either way. `partial` carries
        -- the refusal across the next session's rebuild from these rows, and only a
        -- full-width live read clears it.
        includesBank = state.bankCache ~= nil and not state.bankCache.partial
            and not bankTruncated,
        -- The live bank read's time; crosses as `inventory.bankObservedAt`.
        bankAt = state.bankCache and state.bankCache.at or nil,
        -- Local: read by OnBankOpened's floor and Locations.lua's storedBankWidth, which
        -- holds only while this counts exactly Containers.bankContainersToScan.
        bankSlots = state.bankCache and state.bankCache.slots or nil,
        items = items,
        -- The bag read's own clock (capturedAt is re-stamped by every lane); crosses as
        -- `inventory.observedAt`.
        at = self:ServerNow(),
    }

    -- Under the characters grant the open Dashboard reads this record and stands its own
    -- bag reads down while the bank is open, so the store is what tells it; a capture that
    -- stored the same rows tells it nothing, so an idle page never repaints on the clock.
    local copiesChanged = state.bankCopiesChanged
    state.bankCopiesChanged = nil
    if copiesChanged and type(self.NotifyLedgerHoldings) == "function" then
        pcall(self.NotifyLedgerHoldings, self)
    end
    if (copiesChanged or not sameInventoryRows(previous, entry.inventory))
        and type(self.NotifyDashboardItems) == "function" then
        pcall(self.NotifyDashboardItems, self)
    end

    if capped and not state.overflowWarned then
        state.overflowWarned = true
        -- Bags fold first, so what the cap drops is the tail of this character's stock.
        self:Print(BBB.FormatLabel("CMD_INVENTORY_CAPPED",
            "Inventory capped at %d unique items: the rest was not recorded.", maxItems))
    end
end
