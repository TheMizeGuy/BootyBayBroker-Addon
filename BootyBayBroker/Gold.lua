-- Gold.lua — captures the character's money on login and whenever it changes, into the
-- consented roster row, and files the local gold history (GoldSeries.lua) whatever the
-- player shares. Money events come in bursts, so each half debounces to one write.

local _, BBB = ...

BBB.GOLD_DEBOUNCE = BBB.GOLD_DEBOUNCE or 10 -- seconds

-- Character-scoped RAM state, claimed per character like Inventory's: a `pending` flag
-- surviving a character switch would no-op the next character's first PLAYER_MONEY and
-- break the rule that the logout flush rescues only a pending capture.
local function freshState(owner)
    return { owner = owner, pending = false, moneyEventSeen = false }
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
    if state.pending then self:CaptureGold() end
end

function BBB:OnGoldEvent(event)
    claimStateFor(self:GetCharacterKey())
    -- PLAYER_MONEY is the server saying the money CHANGED, the one signal that makes a
    -- later zero reading trustworthy; PLAYER_ENTERING_WORLD vouches for nothing. Recorded
    -- before the debounce dedupe so a burst whose first event armed the timer still counts.
    if event == "PLAYER_MONEY" then state.moneyEventSeen = true end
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
        self:CaptureGold()
    end)
    -- No timer: capture now, then unwind. A bare clear would lose the logout flush, which
    -- is gated on `pending`; what an unarmable client loses is only the collapsing.
    if not scheduled then
        armed.pending = false
        self:CaptureGold()
    end
end

function BBB:CaptureGold()
    -- A failed read is NOT a zero balance: keep the last known good value. Refused before
    -- the upsert, so an unreadable client does not re-date the record. The shape, not
    -- just presence: NaN, infinities, fractions, negatives and values of 2^53 or more are
    -- refused too, since the wire's Copper is a non-negative safe integer and the helper
    -- drops a record that breaks it. Carried copper only: warband bank gold is
    -- account-scoped and would inflate every alt by the same amount.
    local copper = tonumber(BBB.ClientCall(_G.GetMoney))
    if not copper or copper ~= copper or copper < 0 or copper >= math.huge
            or copper >= 2 ^ 53 or copper ~= math.floor(copper) then return end
    -- A zero READING is not a zero BALANCE until a PLAYER_MONEY this session has vouched
    -- for it: at login GetMoney can answer 0 before the server delivers the balance, and
    -- that 0 once overwrote a real balance. A character can only reach 0 through a money
    -- change. Claimed first: a vouch belongs to the character it fired for.
    claimStateFor(self:GetCharacterKey())
    if copper == 0 and not state.moneyEventSeen then return end
    -- Gold is the one field allowed under the local-only tier.
    local entry = self:EnsureCharacterEntry(true)
    if not entry then return end
    entry.gold = copper
    -- When this balance was read: capturedAt is re-stamped by every lane. Crosses as
    -- `gold.observedAt` (protocol.rs GoldCapture), so changing its meaning is a wire
    -- change, service first. nil, not 0 or a stale stamp, on a clockless client.
    entry.goldAt = self:ServerNow()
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

local localState = { owner = nil, pending = false, vouched = false }

local function claimLocalFor(key)
    if not key or key == localState.owner then return end
    localState = { owner = key, pending = false, vouched = false }
end

-- The balance this client can vouch for now, or nil (unreadable, out of shape, or an
-- unvouched zero).
function BBB:LocalGoldNow()
    local copper = tonumber(BBB.ClientCall(_G.GetMoney))
    if not copper or copper ~= copper or copper < 0 or copper >= math.huge
            or copper >= 2 ^ 53 or copper ~= math.floor(copper) then return nil end
    claimLocalFor(self:GetCharacterKey())
    if copper == 0 and not localState.vouched then return nil end
    return copper
end

-- File one reading into this character's history, with the mailbox gold this client last
-- read; a sum that misses mails is passed as truncated, so the cell flags it.
function BBB:SampleLocalGold()
    local copper = self:LocalGoldNow()
    if copper == nil then return nil end
    local mail, truncated = nil, nil
    if type(self.DashboardMailGold) == "function" then
        local ok, sum, partial = pcall(self.DashboardMailGold, self)
        if ok then mail, truncated = sum, partial end
    end
    local filed = nil
    if self.RecordGoldSample then filed = self:RecordGoldSample(copper, self:ServerNow(), mail, truncated) end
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
    -- The vouch is recorded either way: the Dashboard's live balance reads it.
    if event == "PLAYER_MONEY" then localState.vouched = true end
    if event == "PLAYER_LEAVING_WORLD" then
        -- File a pending reading now: its timer never fires across the teardown. Ahead of
        -- the consented stand-down, because a reading armed while this half ran is still
        -- this half's to file even if consent opened since.
        if localState.pending then
            localState.pending = false
            BBB:SampleLocalGold()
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
