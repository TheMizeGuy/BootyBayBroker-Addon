-- Gold.lua: records the character's money in the shared roster row, where the player allows it, and
-- in the local gold history always. Money events come in bursts, so each half debounces to one
-- write.

local _, BBB = ...

BBB.GOLD_DEBOUNCE = BBB.GOLD_DEBOUNCE or 10 -- seconds

-- ── The balance this client can vouch for ───────────────────────────────────
--
-- GetMoney can answer 0 at login before the balance arrives, and again as the character leaves the
-- world. So a 0 counts only where the latest PLAYER_MONEY read it, and a reader running as the
-- world is left takes the last vouched reading instead.

-- `zero`: the latest PLAYER_MONEY read 0. `leaving`: from PLAYER_LEAVING_WORLD until the next
-- PLAYER_ENTERING_WORLD.
local held = { owner = nil, copper = nil, at = nil, zero = false, leaving = false }

local function claimHeldFor(key)
    if not key or key == held.owner then return end
    held = { owner = key, copper = nil, at = nil, zero = false, leaving = false }
end

-- Nil, never 0, for a failed read. The desktop app drops a record whose copper is not a whole
-- number from 0 to under 2^53. Warband bank gold is left out: it belongs to the account and would
-- count once per character.
local function readCopper()
    local copper = tonumber((BBB.PlainValue(BBB.ClientCall(_G.GetMoney))))
    if not copper or copper ~= copper or copper < 0 or copper >= math.huge
            or copper >= 2 ^ 53 or copper ~= math.floor(copper) then return nil end
    return copper
end

-- The vouched balance and when it was read, or nil. `teardown`: the caller runs as the world is
-- left.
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

-- PLAYER_LEAVING_WORLD arrives only through the local half's frame, which hears it whatever the
-- player shares.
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

-- Kept per character: a `pending` left over from another character would swallow this one's first
-- PLAYER_MONEY and lose its logout flush.
local function freshState(owner)
    return { owner = owner, pending = false }
end

local state = freshState(nil)

local function claimStateFor(key)
    if not key or key == state.owner then return end
    state = freshState(key)
end

function BBB:InitGold()
    -- Through AddEventListener, because AceEvent keeps one handler per event and Inventory needs
    -- these too.
    self:AddEventListener("PLAYER_ENTERING_WORLD", "OnGoldEvent")
    -- Nothing else listens for PLAYER_MONEY. A second listener must move this to AddEventListener,
    -- since a second RegisterEvent would replace it.
    self:RegisterEvent("PLAYER_MONEY", "OnGoldEvent")
    -- A timer still queued at PLAYER_LOGOUT never fires.
    self:AddEventListener("PLAYER_LOGOUT", "FlushGoldOnLogout")
end

function BBB:FlushGoldOnLogout()
    claimStateFor(self:GetCharacterKey())
    if state.pending then self:CaptureGold(true) end
end

-- GearRecord.lua's late look rides on this timer, so that a login arms none for it.
local function gearLook()
    if type(BBB.GearRecordLook) == "function" then pcall(BBB.GearRecordLook, BBB) end
end

function BBB:OnGoldEvent(event)
    claimStateFor(self:GetCharacterKey())
    -- Before the `pending` check, so every event of a burst refreshes the held reading.
    noteGoldEvent(event)
    if state.pending then return end
    state.pending = true
    -- The timer clears the table it was armed for: `state` may be another character's by then,
    -- whose logout flush needs its `pending`.
    local armed = state
    -- StoredBound, because C_Timer.After raises on a delay that is not a number, and `pending`
    -- would then stay set for the session.
    local delay = BBB.StoredBound(BBB.GOLD_DEBOUNCE, 10)
    local scheduled = BBB.ClientAfter(delay, function()
        armed.pending = false
        -- Fired as the world is left, this is the last chance to file the balance: the logout flush
        -- no longer sees it pending.
        self:CaptureGold(held.leaving)
        gearLook()
    end)
    -- No timer: capture now.
    if not scheduled then
        armed.pending = false
        self:CaptureGold()
    end
end

function BBB:CaptureGold(teardown)
    -- Before the entry is made, so an unreadable client does not re-date the record.
    local copper, at = vouchedGold(teardown)
    if copper == nil then return end
    -- true: gold is the one field allowed while the player keeps data local.
    local entry = self:EnsureCharacterEntry(true)
    if not entry then
        if BBB.FIRST_OPEN ~= true then return end
        -- Without a realm there is no roster record and the local half stands down for this one, so
        -- the balance is filed in the history here.
        if self.RecordGoldSample then self:RecordGoldSample(copper, at, nil, true) end
        return
    end
    entry.gold = copper
    -- When this balance was read; `capturedAt` is stamped by every kind of capture. It is uploaded
    -- as `gold.observedAt`, so the website must accept a change of its meaning first. Nil on a
    -- client with no clock.
    entry.goldAt = at
    -- The record's own stamp, so the graph and the roster cannot disagree about one reading.
    if self.RecordGoldSample then self:RecordGoldSample(copper, entry.goldAt, entry.mailGold, entry.mailGoldTruncated) end
end

-- ── The local gold history ──────────────────────────────────────────────────
--
-- Kept in the per-character file. The desktop app reads none of it, so it is recorded whatever the
-- player shares. Where both halves run they file the same reading.

local localState = { owner = nil, pending = false }

local function claimLocalFor(key)
    if not key or key == localState.owner then return end
    localState = { owner = key, pending = false }
end

--- Whether a capture's timer runs, which will also call BBB:GearRecordLook.
function BBB:GoldCaptureDue()
    return state.pending or localState.pending
end

function BBB:LocalGoldNow(teardown)
    return vouchedGold(teardown)
end

-- File one reading with the mailbox gold last read; `truncated` flags a sum that misses mails.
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

-- Whether the shared half is wired; it files the same reading, so this half stands down.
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
    -- Even when this half stands down: the Dashboard's live balance reads the same reading.
    noteGoldEvent(event)
    if event == "PLAYER_LEAVING_WORLD" then
        -- File a pending reading now, since its timer never fires across the teardown. Before the
        -- stand-down below: a reading armed here stays this half's to file, even if sharing was
        -- allowed since.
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

-- A frame of its own, because registering PLAYER_MONEY through AceEvent again would replace the
-- shared half's handler.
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
        end
    end
end
