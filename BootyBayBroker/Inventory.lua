-- Captures a character's bags and bank into its record. The bank can be read only while its frame
-- is open, so its last reading is folded into every later capture.

local _, BBB = ...

BBB.INVENTORY_DEBOUNCE = BBB.INVENTORY_DEBOUNCE or 30 -- seconds
BBB.INVENTORY_MAX_ITEMS = BBB.INVENTORY_MAX_ITEMS or 3000

-- `BAG_UPDATE_DELAYED` fires once per item moved, so sorting a bank would sweep hundreds of slots
-- each time.
BBB.BANK_RESCAN_THROTTLE = BBB.BANK_RESCAN_THROTTLE or 0.5 -- seconds

-- How long a narrower bank read must last before it replaces a wider one. After a loading screen a
-- bank bag that has not loaded yet looks just like an empty bank-bag slot; only time tells them
-- apart.
BBB.BANK_NARROW_MIN_SEPARATION = BBB.BANK_NARROW_MIN_SEPARATION or 10 -- seconds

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

-- One character's state, replaced as a whole so that one bank cannot reach another's record.
-- `bankCache.partial` marks a cache known to miss bank stock. `bankRescanArmed` means a sweep is
-- owed. `bankSlotsSeen` is this visit's last accepted width and `bankSlotsSeenMax` the widest known
-- for the character. `bankHeld` is a slot that held something at the open bank's last change.
-- `bankFirstReadAt` starts the wait a narrower read must last, and `bankRecheck` is that wait's one
-- re-read. `signIn`: the generation of the last website sign-in there was.
local function freshState(owner)
    return {
        owner = owner,
        signIn = nil,
        pending = false,
        bankOpen = false,
        bankCache = nil,
        bankRescanAt = nil,
        bankRescanArmed = false,
        bankSlotsSeen = nil,
        bankSlotsSeenMax = nil,
        bankHeld = nil,
        bankFirstReadAt = nil,
        bankRecheck = nil,
        overflowWarned = false,
    }
end

local state = freshState(nil)

-- State with no owner yet is this character's own, named late by the client: keep it.
local function claimStateFor(key)
    if not key or key == state.owner then return end
    if state.owner == nil then
        state.owner = key
        return
    end
    state = freshState(key)
end

-- The desktop app can bring another sign-in into a running game, and what was read of the bank under
-- one goes into no other's record. A read from before any sign-in is the player's own and stays.
local function claimStateForSignIn(self)
    local generation = self:CollectionGeneration()
    if generation == nil or generation == state.signIn then return end
    if state.signIn ~= nil then state.bankCache = nil end
    state.signIn = generation
end

-- `BBB.Containers` is looked up at each call, never at load.

-- An unknown binding counts as bound: the other way, soulbound stock would be reported as
-- auctionable.
local function slotFacts(bag, slot)
    local itemId, count, isBound, noValue, link = BBB.Containers.slotItem(bag, slot)
    if isBound == nil then isBound = true end
    return itemId, count, isBound, noValue, link
end

-- A player standing at an unchanged bank fires no more events, so a read that was held back is
-- taken again once, when its wait is over.
local function armBankRecheck(self, delay)
    if state.bankRecheck then return end
    local visit = {}
    state.bankRecheck = visit
    BBB.ClientAfter(delay, function()
        if state.bankRecheck ~= visit or not state.bankOpen or state.bankSlotsSeen then
            return
        end
        self:CaptureInventory()
    end)
end

-- Replaces the bank cache only with a read that can be trusted: a container that cannot be read
-- answers 0 slots, which must not pass for an empty bank. As its frame shuts (`atClose`) the bank
-- may answer in part, or for every slot with nothing in it: nothing narrower than this visit's last
-- read is taken then, nor an empty one of a bank that held something at its last change.
local function scanBankIntoCache(self, atClose)
    claimStateForSignIn(self)
    local items, order = {}, {}
    local localRows, countSlot
    if type(self.DashboardBankCounter) == "function" and type(self.CharacterCollectionAllowed) == "function"
        and self:CharacterCollectionAllowed() then
        localRows, countSlot = self:DashboardBankCounter()
    end
    local slotsSeen, kept, scrubbed, held = 0, 0, 0, nil
    for _, bag in ipairs(BBB.Containers.bankContainersToScan()) do
        local slots = BBB.Containers.sizeOf(bag)
        -- A tab that has not loaded answers 0; one that answers nothing says nothing of the bank.
        if slots == nil then return end
        slotsSeen = slotsSeen + slots
        for slot = 1, slots do
            local rawId, rawCount, bound, noValue, link = slotFacts(bag, slot)
            local itemId = tonumber(rawId)
            local count = tonumber(rawCount)
            if itemId and count and itemId > 0 and count > 0 then
                kept = kept + 1
                held = held or { bag = bag, slot = slot }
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
                -- An empty slot returns nothing, so this one held something unreadable.
                scrubbed = scrubbed + 1
            end
        end
    end
    -- No container answered.
    if slotsSeen == 0 then return end
    -- Nothing in the bank could be read: the client's answer changed shape, the bank is not empty.
    if kept == 0 and scrubbed > 0 then return end
    if atClose and (slotsSeen < (state.bankSlotsSeen or 0) or (kept == 0 and state.bankHeld)) then
        return
    end
    -- Set once a visit even when the read is refused, so narrow reads cannot put off their own
    -- deadline.
    if not state.bankFirstReadAt then state.bankFirstReadAt = nowSeconds() end
    local widest = state.bankSlotsSeenMax
    local partial = (widest ~= nil and slotsSeen < widest) or nil
    -- A visit's narrow first read waits, since installing it would delete the rows of containers
    -- that did not answer yet. After a read was accepted, a narrower one is newer evidence and is
    -- taken, marked partial.
    if partial and not state.bankSlotsSeen then
        local separation = math.max(0, BBB.StoredBound(BBB.BANK_NARROW_MIN_SEPARATION, 10))
        local waited = nowSeconds() - state.bankFirstReadAt
        if waited < separation then
            armBankRecheck(self, separation - waited)
            return
        end
    end
    state.bankSlotsSeen, state.bankHeld = slotsSeen, held
    if not widest or slotsSeen > widest then state.bankSlotsSeenMax = slotsSeen end
    state.bankCache = { items = items, order = order, partial = partial,
        slots = slotsSeen, at = self:ServerNow() }
    -- This may be the last read before logout. The Dashboard is told later, with the capture.
    if not partial and localRows and type(self.DashboardStoreBank) == "function" then
        if self:DashboardStoreBank(localRows, state.bankCache.at) then state.bankCopiesChanged = true end
    end
    -- Cleared only here, so a sweep that read nothing still leaves one owed.
    state.bankRescanArmed = false
end

-- The first bag update of a burst sweeps at once; the rest share one timer.
local function rescanBankThrottled(self)
    local throttle = math.max(0, BBB.StoredBound(BBB.BANK_RESCAN_THROTTLE, 0.5))
    local last = state.bankRescanAt
    if not last or (nowSeconds() - last) >= throttle then
        state.bankRescanAt = nowSeconds()
        scanBankIntoCache(self)
        return
    end
    state.bankHeld = BBB.Containers.occupiedSlot(BBB.Containers.bankContainersToScan(),
        state.bankHeld)
    if state.bankRescanArmed then return end
    state.bankRescanArmed = true
    -- `state` is replaced when the character changes, so the timer checks the table it was set on.
    local armedState = state
    -- Stays armed even if the timer cannot be set: the last read as the bank closes depends on it
    -- and cannot be repeated.
    BBB.ClientAfter(throttle, function()
        if state ~= armedState or not state.bankRescanArmed then return end
        if not state.bankOpen then
            state.bankRescanArmed = false
            return
        end
        state.bankRescanAt = nowSeconds()
        scanBankIntoCache(self)
    end)
end

-- Saved cells must fit the upload's rules. A NaN id would raise as a table index, and in Lua 5.1
-- `math.min(bankCount, nan)` answers `bankCount`, which would report the whole bank as auctionable.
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

-- Not held to `INT4_MAX`, which as a time is the year 2038.
local function storedStamp(value)
    local n = tonumber(value)
    if not n or n <= 0 or n >= 2 ^ 53 or n ~= math.floor(n) then return nil end
    return n
end

-- Rebuilds the bank cache from the saved capture, since a bank cannot change while its character is
-- offline. The bank's unbound share was not saved, so it is the most that must be in the bank:
-- never too much auctionable stock.
local function seedBankCacheFromStored(inventory)
    if type(inventory) ~= "table" then return end
    if type(inventory.items) ~= "table" then return end
    local bankAt = storedStamp(inventory.bankAt)
    local bankSlots = storedCount(inventory.bankSlots)
    local items, order = {}, {}
    for _, row in ipairs(inventory.items) do
        local itemId = type(row) == "table" and storedItemId(row[1])
        local bankCount = itemId and storedCount(row[4])
            -- A repeated id would count the bank twice, and the website drops a row whose bank
            -- count exceeds its total.
        if itemId and bankCount and bankCount > 0 and not items[itemId] then
            -- A saved total that is invalid leaves the bags' share unknown, so no unbound stock is
            -- assumed. A missing total is taken to be the bank's count.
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
    -- An empty bank that was read is still a reading.
    if inventory.includesBank then
        state.bankCache = { items = items, order = order, at = bankAt, slots = bankSlots }
        return
    end
    -- A capture cut off at `INVENTORY_MAX_ITEMS` does not claim the bank, yet its bank rows are the
    -- only copy left: keep them as partial.
    if #order > 0 then
        state.bankCache = { items = items, order = order, partial = true, at = bankAt,
            slots = bankSlots }
    end
end

-- Only the width: this record may be a deleted character's of the same name, and its rows must not
-- be uploaded again.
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
    state.bankOpen = false
    -- `RegisterEvent` raises on an event the client retired, so each is contained and the logout
    -- one comes first.

    -- `Gold.lua` listens to this too, and AceEvent keeps one handler per event.
    self:AddEventListener("PLAYER_LOGOUT", "FlushInventoryOnLogout")
    -- Any world entry proves the bank is shut.
    self:AddEventListener("PLAYER_ENTERING_WORLD", "OnInventoryEnteringWorld")
    self:RegisterEvent("BAG_UPDATE_DELAYED", "OnBagUpdate")
    pcall(self.RegisterEvent, self, "BANKFRAME_OPENED", "OnBankOpened")
    pcall(self.RegisterEvent, self, "BANKFRAME_CLOSED", "OnBankClosed")
    -- The main bank container (-1) signals its changes with this event, not `BAG_UPDATE`.
    pcall(self.RegisterEvent, self, "PLAYERBANKSLOTS_CHANGED", "OnBankSlotsChanged")
end

-- Only a pending capture: one on every logout could replace a snapshot that includes the bank with
-- bags alone.
function BBB:FlushInventoryOnLogout()
    -- A bank frame still up shuts with no event of its own.
    self:OnBankClosed()
    if state.pending then self:CaptureInventory() end
end

function BBB:OnInventoryEnteringWorld(event)
    claimStateFor(self:GetCharacterKey())
    -- The late-realm replay is no world entry: an open bank stays open.
    if event ~= "BBB_REALM_SETTLED" then state.bankOpen = false end
    -- A session that loots nothing fires no bag event, so its first capture is scheduled here.
    self:ScheduleInventoryCapture()
end

function BBB:OnBagUpdate()
    claimStateFor(self:GetCharacterKey())
    -- Swept while it can be: the containers stop answering as the frame closes.
    if state.bankOpen then rescanBankThrottled(self) end
    self:ScheduleInventoryCapture()
end

-- A change inside the main bank container alone fires no bag update, so this schedules a capture as
-- well.
function BBB:OnBankSlotsChanged()
    claimStateFor(self:GetCharacterKey())
    if state.bankOpen then rescanBankThrottled(self) end
    self:ScheduleInventoryCapture()
end

function BBB:OnBankOpened()
    claimStateFor(self:GetCharacterKey())
    state.bankOpen = true
    state.bankRescanAt = nil
    state.bankSlotsSeen = nil
    state.bankHeld = nil
    state.bankFirstReadAt = nil
    state.bankRecheck = nil
    -- The widest known width belongs to the character, not to the visit.
    state.bankSlotsSeenMax = (state.bankCache and state.bankCache.slots)
        or storedBankSlots(self)
    self:CaptureInventory()
end

function BBB:OnBankClosed()
    claimStateFor(self:GetCharacterKey())
    -- The last chance to read the bank. `BANKFRAME_CLOSED` fires twice, so flush before `bankOpen`
    -- drops.
    if state.bankRescanArmed and state.bankOpen then scanBankIntoCache(self, true) end
    state.bankRescanArmed = false
    state.bankOpen = false
end

function BBB:ScheduleInventoryCapture()
    if state.pending then return end
    state.pending = true
    -- `state` may be replaced before the timer fires.
    local armed = state
    -- `C_Timer.After` raises on a delay that is no number, which would leave `pending` set for
    -- good.
    local delay = BBB.StoredBound(BBB.INVENTORY_DEBOUNCE, 30)
    local scheduled = BBB.ClientAfter(delay, function()
        armed.pending = false
        self:CaptureInventory()
    end)
    -- Without a timer, capture now: only a pending capture is saved at logout.
    if not scheduled then
        armed.pending = false
        self:CaptureInventory()
    end
end

-- Leaves out the read times: a capture that found nothing new is no change.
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
    claimStateForSignIn(self)

    -- Memory only, so it needs no consent check.
    if state.bankOpen then scanBankIntoCache(self) end

    -- The bags are read before the record is touched: that stamps a new capture time, which would
    -- make an old snapshot look new to the desktop app.
    local agg = {}   -- itemId -> {itemId, count, unboundCount, bankCount}
    local order = {} -- insertion order of item ids (stable output)
    local unique = 0
    local capped = false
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
    -- Not the keyring, the reagent bank or the Warband tabs: they belong to no single character and
    -- would count on every alt.
    for _, bag in ipairs(BBB.Containers.carriedBags()) do
        local slots = BBB.Containers.sizeOf(bag)
        -- A bag that does not answer may hold anything: the rest is not all there is.
        if slots == nil then return end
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

    -- Reading nothing does not mean there is nothing, since a character always has a backpack: keep
    -- the saved capture.
    if slotsSeen == 0 then return end
    if kept == 0 and scrubbed > 0 then return end

    local entry = self:EnsureCharacterEntry()
    if not entry then return end

    if not state.bankCache then seedBankCacheFromStored(entry.inventory) end
    -- Bags first, so that the cap drops bank stock.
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
        if type(self.RecordItemName) == "function" then self:RecordItemName(itemId) end
    end

    local previous = entry.inventory
    entry.inventory = {
        -- Whether the rows cover the whole bank; the `bankCount` cells are exact either way. This,
        -- `at` and `bankAt` are uploaded to a strict schema, so before changing what one means,
        -- change the website.
        includesBank = state.bankCache ~= nil and not state.bankCache.partial
            and not bankTruncated,
        -- Uploaded as `inventory.bankObservedAt`.
        bankAt = state.bankCache and state.bankCache.at or nil,
        -- Not uploaded. `Locations.lua` reads it too and needs it to count exactly
        -- `Containers.bankContainersToScan`.
        bankSlots = state.bankCache and state.bankCache.slots or nil,
        items = items,
        -- Uploaded as `inventory.observedAt`. The record's `capturedAt` cannot stand in for it:
        -- other captures move that.
        at = self:ServerNow(),
    }

    -- Told only of a real change, so an idle Dashboard does not repaint with every capture.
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
        self:Print(BBB.FormatLabel("CMD_INVENTORY_CAPPED",
            "Inventory capped at %d unique items: the rest was not recorded.", maxItems))
    end
end
