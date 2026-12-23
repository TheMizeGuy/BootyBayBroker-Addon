-- Gold.lua — captures the character's money on login and whenever it changes, into the
-- consented roster row, and files the local gold history (GoldSeries.lua) whatever the
-- player shares. Money events come in bursts, so each half debounces to one write.

local _, BBB = ...

BBB.GOLD_DEBOUNCE = BBB.GOLD_DEBOUNCE or 10 -- seconds

-- ── The balance this client can vouch for ───────────────────────────────────
--
-- Shared by both halves below. A zero READING is not a zero BALANCE: at login GetMoney
-- can answer 0 before the server delivers the balance (that 0 once overwrote a real
-- one), and as the world is torn down it can answer 0 again with no money event. A
-- character only reaches 0 through a money change, so a zero is a balance only where
-- the latest PLAYER_MONEY itself read it. A reader running as the world is left that
-- cannot vouch for its own read takes the last vouched one, with that read's stamp.

-- Per character, claimed like the halves' own state: the last vouched reading, `zero`
-- for the latest PLAYER_MONEY having read 0, and `leaving` from PLAYER_LEAVING_WORLD
-- until the next PLAYER_ENTERING_WORLD.
local held = { owner = nil, copper = nil, at = nil, zero = false, leaving = false }

local function claimHeldFor(key)
    if not key or key == held.owner then return end
    held = { owner = key, copper = nil, at = nil, zero = false, leaving = false }
end

-- GetMoney in the wire's Copper shape, or nil. A failed read is NOT a zero balance, and
-- NaN, infinities, fractions, negatives and values of 2^53 or more are refused too: the
-- wire's Copper is a non-negative safe integer and the helper drops a record that breaks
-- it. Carried copper only: warband bank gold is account-scoped and would inflate every
-- alt by the same amount.
local function readCopper()
    local copper = tonumber(BBB.ClientCall(_G.GetMoney))
    if not copper or copper ~= copper or copper < 0 or copper >= math.huge
            or copper >= 2 ^ 53 or copper ~= math.floor(copper) then return nil end
    return copper
end

-- The vouched balance and when it was read, or nil. `teardown` is a reader running as
-- the world is left (the roll-up, the leaving sample, the logout flush).
local function vouchedGold(teardown)
    claimHeldFor(BBB:GetCharacterKey())
    local copper = readCopper()
    if copper ~= nil and (copper ~= 0 or held.zero) then
        held.copper, held.at = copper, BBB:ServerNow()
        return copper, held.at
    end
    if teardown then return held.copper, held.at end
    return nil
end

-- Every gold event either half hears. PLAYER_LEAVING_WORLD arrives on the local half's
-- frame, which hears it whatever the player shares.
local function noteGoldEvent(event)
    claimHeldFor(BBB:GetCharacterKey())
    if event == "PLAYER_MONEY" then
        local copper = readCopper()
        held.zero = copper == 0
        if copper ~= nil then held.copper, held.at = copper, BBB:ServerNow() end
    elseif event == "PLAYER_ENTERING_WORLD" then
        held.leaving = false
        vouchedGold(false)
    elseif event == "PLAYER_LEAVING_WORLD" then
        held.leaving = true
    end
end

-- ── The consented roster row ────────────────────────────────────────────────

-- Character-scoped RAM state, claimed per character like Inventory's: a `pending` flag
-- surviving a character switch would no-op the next character's first PLAYER_MONEY and
-- break the rule that the logout flush rescues only a pending capture.
local function freshState(owner)
    return { owner = owner, pending = false }
end

local state = freshState(nil)

local function claimStateFor(key)
    if not key or key == state.owner then return end
    state = freshState(key)
end

function BBB:InitGold()
    -- Through Collectors' fan-out: Inventory listens for PLAYER_ENTERING_WORLD too, and
    -- AceEvent binds one handler per (addon, event).
    self:AddEventListener("PLAYER_ENTERING_WORLD", "OnGoldEvent")
    -- PLAYER_MONEY has no other consumer in the addon, so it is registered directly. A
    -- second consumer moves it to AddEventListener, never a second RegisterEvent.
    self:RegisterEvent("PLAYER_MONEY", "OnGoldEvent")
    -- Flush a pending capture on logout: WoW tears the VM down behind PLAYER_LOGOUT, so a
    -- queued timer never fires. Through the fan-out, since Inventory shares the event.
    self:AddEventListener("PLAYER_LOGOUT", "FlushGoldOnLogout")
end

-- Logout flush: rescue ONLY a pending capture; otherwise the stored gold is current.
function BBB:FlushGoldOnLogout()
    claimStateFor(self:GetCharacterKey())
    if state.pending then self:CaptureGold(true) end
end

-- The gear record's late look (GearRecord.lua) rides on a capture's timer, so that a login arms none for it.
local function gearLook()
    if type(BBB.GearRecordLook) == "function" then pcall(BBB.GearRecordLook, BBB) end
end

function BBB:OnGoldEvent(event)
    claimStateFor(self:GetCharacterKey())
    -- Before the debounce dedupe, so every event of a burst refreshes the held reading.
    noteGoldEvent(event)
    if state.pending then return end
    state.pending = true
    -- Cleared on the table this timer was ARMED for: claimStateFor replaces `state`, and
    -- clearing another character's `pending` would lose their logout rescue.
    local armed = state
    -- A window through StoredBound: AppData.lua loads after this file, and C_Timer.After
    -- raises on a non-numeric delay with `pending` already latched, which would leave the
    -- debounce dead for the session.
    local delay = BBB.StoredBound(BBB.GOLD_DEBOUNCE, 10)
    local scheduled = BBB.ClientAfter(delay, function()
        armed.pending = false
        -- Firing as the world is left, this capture is a teardown reader: the logout
        -- flush no longer sees it pending, so it is the one that can file the balance.
        self:CaptureGold(held.leaving)
        gearLook()
    end)
    -- No timer: capture now, then unwind. A bare clear would lose the logout flush, which
    -- is gated on `pending`; what an unarmable client loses is only the collapsing.
    if not scheduled then
        armed.pending = false
        self:CaptureGold()
    end
end

-- `teardown`: the logout flush, or a debounce firing as the world is left, which files the
-- balance read before the world was left.
function BBB:CaptureGold(teardown)
    -- Refused before the upsert, so an unreadable client does not re-date the record.
    local copper, at = vouchedGold(teardown)
    if copper == nil then return end
    -- Gold is the one field allowed under the local-only tier.
    local entry = self:EnsureCharacterEntry(true)
    if not entry then
        -- No record while no realm keys an upload, and the local half stands down for this
        -- one: the hour is filed under the known realm (GoldSeries.lua), no mail read.
        if self.RecordUnkeyedGoldVisit then self:RecordUnkeyedGoldVisit(nil, true) end
        return
    end
    entry.gold = copper
    -- When this balance was read: capturedAt is re-stamped by every lane. Crosses as
    -- `gold.observedAt` (protocol.rs GoldCapture), so changing its meaning is a wire
    -- change, service first. nil, not 0 or a stale stamp, on a clockless client.
    entry.goldAt = at
    -- The gold history's bucket, on one feature-detected line: this runs in a bare timer
    -- closure, where a raise would reach WoW's error handler. It passes the record's own
    -- stamp, so the graph and the roster cannot disagree about one reading.
    if self.RecordGoldSample then self:RecordGoldSample(copper, entry.goldAt, entry.mailGold, entry.mailGoldTruncated) end
end

-- ── The local gold history ──────────────────────────────────────────────────
--
-- The history lives in the per-character file the helper never reads, so it is recorded
-- whatever the player shares, like the ledger's capture. This half has its own hidden
-- frame and debounce and writes ONLY the series; where both halves run they file the
-- same bucket with the same closing balance. Same zero-trust gates as CaptureGold.

local localState = { owner = nil, pending = false }

local function claimLocalFor(key)
    if not key or key == localState.owner then return end
    localState = { owner = key, pending = false }
end

--- Whether a capture's timer runs, either half's: as it fires it calls BBB:GearRecordLook too.
function BBB:GoldCaptureDue()
    return state.pending or localState.pending
end

-- The balance this client can vouch for now and when it was read, or nil (unreadable,
-- out of shape, or an unvouched zero). `teardown` as CaptureGold's.
function BBB:LocalGoldNow(teardown)
    return vouchedGold(teardown)
end

-- File one reading into this character's history, with the mailbox gold this client last
-- read; a sum that misses mails is passed as truncated, so the cell flags it.
function BBB:SampleLocalGold(teardown)
    local copper, at = self:LocalGoldNow(teardown)
    if copper == nil then return nil end
    local mail, truncated = nil, nil
    if type(self.DashboardMailGold) == "function" then
        local ok, sum, partial = pcall(self.DashboardMailGold, self)
        if ok then mail, truncated = sum, partial end
    end
    local filed = nil
    if self.RecordGoldSample then filed = self:RecordGoldSample(copper, at, mail, truncated) end
    return filed
end

-- Whether the consented half is wired this session; it files the same reading, so this
-- half stands down.
local function consentedCaptureWired()
    local function allowed(name)
        local fn = BBB[name]
        if type(fn) ~= "function" then return false end
        local ok, answer = pcall(fn, BBB)
        return ok and answer == true
    end
    return allowed("CharacterCollectionAllowed") or allowed("LocalGoldCaptureAllowed")
end

local function onLocalGoldEvent(event)
    claimLocalFor(BBB:GetCharacterKey())
    -- Recorded either way: the Dashboard's live balance reads the same vouch.
    noteGoldEvent(event)
    if event == "PLAYER_LEAVING_WORLD" then
        -- File a pending reading now: its timer never fires across the teardown. Ahead of
        -- the consented stand-down, because a reading armed while this half ran is still
        -- this half's to file even if consent opened since.
        if localState.pending then
            localState.pending = false
            BBB:SampleLocalGold(true)
        end
        return
    end
    if consentedCaptureWired() then return end
    if localState.pending then return end
    localState.pending = true
    local armed = localState
    local delay = BBB.StoredBound(BBB.GOLD_DEBOUNCE, 10)
    local scheduled = BBB.ClientAfter(delay, function()
        armed.pending = false
        if armed == localState then BBB:SampleLocalGold() end
        gearLook()
    end)
    if not scheduled then
        armed.pending = false
        BBB:SampleLocalGold()
    end
end

-- The hidden frame: PLAYER_MONEY's AceEvent handler belongs to the consented half, which a
-- second registration would replace. Each registration is pcall'd.
do
    local create = _G.CreateFrame
    if type(create) == "function" then
        local ok, frame = pcall(create, "Frame")
        if ok and type(frame) == "table" and type(frame.RegisterEvent) == "function" then
            for _, event in ipairs({ "PLAYER_ENTERING_WORLD", "PLAYER_MONEY", "PLAYER_LEAVING_WORLD" }) do
                pcall(frame.RegisterEvent, frame, event)
            end
            if type(frame.SetScript) == "function" then
                pcall(frame.SetScript, frame, "OnEvent", function(_, event)
                    pcall(onLocalGoldEvent, event)
                end)
            end
            BBB._localGoldFrame = frame
        end
    end
end
