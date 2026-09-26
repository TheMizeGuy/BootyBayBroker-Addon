-- Gold.lua — captures the character's money on login and whenever it changes.
--
-- PLAYER_ENTERING_WORLD and PLAYER_MONEY are both noisy (money can change many
-- times in a burst — vendor a bag, loot a run), so a single debounced capture
-- (default 10s) coalesces the burst into one write.

local ADDON_NAME, BBB = ...

BBB.GOLD_DEBOUNCE = BBB.GOLD_DEBOUNCE or 10 -- seconds

-- Character-scoped RAM-only state, in one table for the same reason Inventory's is:
-- `pending` is a module local, so it survives a character switch inside ONE addon
-- load and only WoW's Lua VM teardown between logins normally clears it. A leaked
-- flag makes character B's first PLAYER_MONEY a no-op and fires B's logout flush off
-- A's debounce — benign in value terms (CaptureGold reads live GetMoney and the live
-- character key) but it silently breaks the "the flush rescues only a PENDING
-- capture" property, so the state is claimed per character exactly as Inventory's is.
local function freshState(owner)
    return { owner = owner, pending = false, moneyEventSeen = false }
end

local state = freshState(nil)

local function claimStateFor(key)
    if not key or key == state.owner then return end
    state = freshState(key)
end

function BBB:InitGold()
    -- PLAYER_ENTERING_WORLD goes through Collectors' fan-out because Inventory also
    -- listens for it (to drop a stale bankOpen) and AceEvent binds ONE handler per
    -- (addon, event) — a second direct RegisterEvent would silently replace this one
    -- and the login gold snapshot would stop happening.
    self:AddEventListener("PLAYER_ENTERING_WORLD", "OnGoldEvent")
    -- PLAYER_MONEY is the one event this module has to itself, so the bare
    -- RegisterEvent is deliberate rather than an oversight of the rule above: AceEvent
    -- binds one callback per (addon, event) and nothing else in the addon wants this
    -- one. Routing it through the fan-out anyway would buy nothing and cost a dispatch
    -- indirection on the noisiest event the collectors listen for. A SECOND consumer
    -- appearing is what flips that — move it to AddEventListener then, do not add a
    -- second RegisterEvent, which would silently replace this one.
    self:RegisterEvent("PLAYER_MONEY", "OnGoldEvent")
    -- Flush a still-pending debounced capture on logout: WoW tears the Lua VM
    -- down behind PLAYER_LOGOUT so a queued C_Timer never fires, and
    -- SavedVariables would serialize the PRE-change gold. The flush is scoped to
    -- exactly what it rescues (see FlushGoldOnLogout) and reuses the SAME
    -- CaptureGold the timer calls, so it honours every consent gate via
    -- EnsureCharacterEntry. PLAYER_LOGOUT is shared with Inventory and AceEvent
    -- binds one handler per event, so register through Collectors' AddEventListener
    -- fan-out (as Scanner/OwnedAuctions do for AUCTION_HOUSE_SHOW).
    self:AddEventListener("PLAYER_LOGOUT", "FlushGoldOnLogout")
end

-- Logout flush: rescue ONLY a pending debounced capture. When nothing is pending
-- the stored gold is already current (every money change arms the debounce via
-- OnGoldEvent), so a fresh capture would be redundant; gate on `pending` so the
-- flush is scoped to what it rescues rather than being a new capture.
function BBB:FlushGoldOnLogout()
    claimStateFor(self:GetCharacterKey())
    if state.pending then self:CaptureGold() end
end

function BBB:OnGoldEvent(event)
    claimStateFor(self:GetCharacterKey())
    -- PLAYER_MONEY is the server saying this character's money CHANGED, which is
    -- the one signal that makes a later zero reading trustworthy (see CaptureGold).
    -- PLAYER_ENTERING_WORLD vouches for nothing: it fires while the client can
    -- still be answering 0 to GetMoney. Recorded before the debounce dedupe below
    -- so a burst whose first event armed the timer still confirms.
    if event == "PLAYER_MONEY" then state.moneyEventSeen = true end
    if state.pending then return end
    state.pending = true
    -- Clear the flag on the table this timer was ARMED for, not on whatever `state`
    -- points at when it fires. claimStateFor replaces the whole table on a character
    -- switch, so reading the live upvalue let character A's queued timer clear
    -- character B's `pending` — after which B's logout flush found nothing to rescue
    -- and B's real, still-undebounced gold change was lost at VM teardown. The
    -- capture itself deliberately still runs against the LIVE character: CaptureGold
    -- reads GetMoney and the live key, so it writes a correct row either way.
    local armed = state
    -- Through BBB.StoredBound as a WINDOW — the shipped 10 on an unreadable value,
    -- never 0 — exactly as Inventory.lua's twin debounce reads its own: this
    -- default is set at file load and AppData.lua — desktop-written, executed as
    -- ordinary addon Lua — loads after it, so a later assignment survives it.
    -- C_Timer.After coerces a numeric string but raises on anything else, and
    -- `pending` is already true by the time it would, so the raise leaves the flag
    -- latched inside a handler that swallows it: no timer, no capture, and the early
    -- return above means no later PLAYER_MONEY can re-arm the debounce for the rest
    -- of the session. What is left is the logout flush, which reads that same latched
    -- flag and captures once — so the balance a whole session of trading moved reaches
    -- disk only if the player logs out cleanly, and is lost outright to a crash.
    local delay = BBB.StoredBound(BBB.GOLD_DEBOUNCE, 10)
    local scheduled = BBB.ClientAfter(delay, function()
        armed.pending = false
        self:CaptureGold()
    end)
    -- CAPTURE, not merely unwind. Everything the comment above says about a raise is
    -- true of an arm that simply did not happen, but the repair is not "clear the
    -- flag": `FlushGoldOnLogout` is GATED on `pending`, and CaptureGold has exactly
    -- two callers — that flush and the timer closure above. A bare clear would
    -- therefore delete the one rescue the latched flag was buying and bank NOTHING
    -- for the session, which is worse than the raise it replaces.
    --
    -- So the failure path does the capture itself and then unwinds. The debounce
    -- exists to collapse a burst into one capture; with no timer there is nothing to
    -- collapse into, so what an unarmable client costs is the COLLAPSING — one
    -- GetMoney read and one table write per money change — and never the data. The
    -- flag is cleared after, so a later PLAYER_MONEY still re-arms if the client's
    -- timer namespace comes back.
    if not scheduled then
        armed.pending = false
        self:CaptureGold()
    end
end

function BBB:CaptureGold()
    -- GetMoney returns copper. tonumber() only refuses a non-numeric answer: it is
    -- NOT a secret scrub (a secret passes it unchanged; the documented scrub is
    -- `scrubsecretvalues`), and GetMoney carries no SecretValue annotation on any
    -- live client's generated documentation, so none is needed.
    -- A failed read is NOT a zero balance, and `or 0` used to make it one: 0 is a
    -- legitimate amount for a broke character, the wire accepts it (CopperAmount is
    -- non-negative), so the invented value uploaded cleanly and overwrote the real
    -- balance with no error anywhere. Keep the last known good value instead — the
    -- same lesson `scannedAt or 0` taught this project once, except that 0 was
    -- ILLEGAL on the wire and therefore loud. Read before the upsert so an
    -- unreadable client does not even stamp a fresh capturedAt on a record it
    -- cannot update.
    --
    -- The shape, not merely the presence. `tonumber` hands `0/0` and `1/0` straight
    -- back and both are TRUTHY, so a bare `if not copper` waved through the one class
    -- of answer that is neither a balance nor a failure — and the zero-trust gate below
    -- cannot catch them either, since `copper == 0` is false for a NaN. What was stored
    -- was then a value no reader accepts: the wire's Copper is a non-negative safe
    -- integer, so the desktop drops the whole character record, and `/bbb characters`
    -- renders it through FormatMoney's own magnitude refusal. Both outcomes destroy the
    -- last known good balance, which is the exact thing the 2026-08-03 incident guard
    -- below exists to preserve — fail-OPEN through the one door this function's nil
    -- guard does not cover.
    --
    -- This is Constants' `usableClock` shape (`> 0 and < math.huge` rejects NaN because
    -- every comparison against one is false, and the huge test rejects an infinity that
    -- would otherwise pass), widened at the bottom by exactly one value: 0 is a real
    -- balance here where it is never a real clock, so it is admitted and left to the
    -- PLAYER_MONEY discriminator below to vouch for. Negatives are refused outright —
    -- a debt is not a thing this game has.
    --
    -- Through Constants' ClientCall rather than `_G.GetMoney and GetMoney()`, and this
    -- is the LEAST contained client read in the addon rather than the most. The probe
    -- tested truthiness, so a table another addon left over the global raised "attempt
    -- to call" — and the debounce above calls this from a bare C_Timer closure, where
    -- there is no pcall at all and the raise reaches WoW's global error handler (the
    -- containment Scanner.lua's scheduleGuarded exists to buy back). Only the logout
    -- flush is wrapped, by Collectors' per-listener pcall, and it pays a fault line for
    -- it. Absent, non-callable and raising now answer alike, which is the direction the
    -- refusal one line below already takes for a balance it cannot read.
    -- Two clauses MORE, for the same destroy-the-last-known-good reason: a FINITE
    -- absurdity (`tonumber` takes 1e300 happily and it passes every comparison above)
    -- and a FRACTION are just as un-storable as a NaN — the wire's Copper is an
    -- integral safe integer, so storing either stamps it over the good balance and
    -- the desktop drops the whole character record. Mail.lua's readCopper carries
    -- the identical pair for its sums.
    -- CARRIED COPPER ONLY, and deliberately. `GetMoney()` answers what this character
    -- is holding; retail's warband/account bank gold (`C_Bank.FetchDepositedMoney`)
    -- is account-scoped and is excluded for the same reason Inventory.lua excludes the
    -- warband bank's ITEMS — counting shared stock per character would inflate every
    -- alt by the same amount. The consequence is real and worth naming rather than
    -- discovering: a retail player who parks their liquid gold there shows a near-zero
    -- net worth across the whole roster, and retail characters do upload. Fixing it
    -- needs an ACCOUNT-scoped row written once per account, which this format has no
    -- shape for; it must never be folded into a character's `gold`. See
    -- Inventory.lua's exclusion list, which carries the same decision for items.
    local copper = tonumber(BBB.ClientCall(_G.GetMoney))
    if not copper or copper ~= copper or copper < 0 or copper >= math.huge
            or copper >= 2 ^ 53 or copper ~= math.floor(copper) then return end
    -- A zero READING is not a zero BALANCE until a PLAYER_MONEY event has vouched
    -- for it this session (2026-08-03 incident: a seconds-long login→logout wrote
    -- GetMoney()'s pre-load 0 — a NUMBER, so the nil-guard above never saw it —
    -- over a 3,022,703c balance, and the roster showed 0g). A character can only
    -- REACH 0c through a money change, and every change fires PLAYER_MONEY, so an
    -- unvouched 0 is either the client answering before the server has delivered
    -- money, or a real 0 this addon never witnessed being reached (spent down
    -- while it was uninstalled). Both resolve the same way: keep the last known
    -- good value until any copper moves and re-confirms.
    -- Claim the live character's state first: a confirmation belongs to the
    -- character it fired for, never to whoever CaptureGold runs against next.
    claimStateFor(self:GetCharacterKey())
    if copper == 0 and not state.moneyEventSeen then return end
    -- Gold is the one field allowed under local-only capture (feature F2), so pass
    -- allowLocalOnly=true: it writes even when full character collection is off.
    local entry = self:EnsureCharacterEntry(true)
    if not entry then return end
    entry.gold = copper
    -- WHEN this balance was read, the way the inventory and owned-auction blocks each
    -- carry their own observation time. Gold is the lane that needs it least TODAY and
    -- that is precisely the argument for it: the record's capturedAt happens to track
    -- this lane closely only because gold is also the lane that refreshes it most
    -- often — every PLAYER_MONEY, on a 10 s debounce — which is a coincidence of the
    -- current design rather than a property of it. The day any other lane re-stamps
    -- capturedAt more often, gold inherits the same lie its two neighbours stamp
    -- against, with nothing to detect it.
    --
    -- THIS CROSSES THE WIRE, and has since helper 1.7.0: it is sent as
    -- `gold.observedAt` (desktop protocol.rs GoldCapture), stored per-lane by the
    -- service and rendered on the site's tracking surfaces. It was local through
    -- 1.6.0, which is what the superseded "the wire carries `gold` alone" here used to
    -- say. So changing what this value MEANS — zeroing it, reusing it, dropping it on
    -- a downgrade path — is a WIRE change and takes this repo's ordering rule: the
    -- service declares first, the helper sends second. Never helper-first; the
    -- accepting schema is `.strict()`, so a field the service has not declared is a
    -- 400 that abandons the whole chunk rather than a harmless extra.
    --
    -- Omitted rather than zeroed on a clockless client, the rule every stamp in this
    -- addon follows. Cleared rather than left stale for the same reason capturedAt is:
    -- a timestamp from the previous capture would label a balance read now.
    entry.goldAt = self:ServerNow()
    -- The gold GRAPH's own bucket, and the whole of GoldSeries.lua's reach into this
    -- function: one line, after the record is written, feature-detected like every
    -- other call in this addon. Feature-detected for a reason that is not ceremony —
    -- this runs inside a bare C_Timer closure with no pcall around it (see the
    -- debounce above), so a build whose TOC omits the series would take WoW's global
    -- error handler on every capture rather than simply not drawing a graph.
    --
    -- It passes the record's OWN stamp rather than reading the clock a second time:
    -- a cell bucketed from a different reading than the row it came from is how a
    -- graph and a roster end up disagreeing about the same balance. A clockless
    -- client stamps nothing, so the series files nothing — it can never be more
    -- trusting about a balance than this function was.
    if self.RecordGoldSample then self:RecordGoldSample(copper, entry.goldAt, entry.mailGold, entry.mailGoldTruncated) end
end

-- ── The local gold history (owner 2026-09-25) ───────────────────────────────
--
-- "Gold recorded locally even with sharing off." Everything above writes the
-- consented roster row the helper reads, and runs only under the characters grant or
-- the local gold tier (Core.lua's WireVersionGatedCollectors). The HISTORY the
-- Dashboard draws is different: it lives in the per-character file the helper never
-- reads (GoldSeries.lua), so it is recorded whatever the player shares — the ledger's
-- own precedent (Ledger.lua: capture is local, only the drain is consented).
--
-- So this half has its own hidden frame and its own debounce, and writes ONLY the
-- series. The roster row stays exactly as consented as it was. Where both halves run,
-- they write the same bucket with the same closing balance, which the series keeps as
-- one reading.
--
-- THE SAME ZERO-TRUST GATES as CaptureGold, for the same incident: a zero read before
-- any PLAYER_MONEY this session is the client answering before it has the balance,
-- not a broke character, so it is not filed until money moves and vouches for it.

local localState = { owner = nil, pending = false, vouched = false }

local function claimLocalFor(key)
    if not key or key == localState.owner then return end
    localState = { owner = key, pending = false, vouched = false }
end

-- The balance this client can vouch for right now, or nil: an unreadable, absurd or
-- fractional answer, and a zero nothing has vouched for, are all refused.
function BBB:LocalGoldNow()
    local copper = tonumber(BBB.ClientCall(_G.GetMoney))
    if not copper or copper ~= copper or copper < 0 or copper >= math.huge
            or copper >= 2 ^ 53 or copper ~= math.floor(copper) then return nil end
    claimLocalFor(self:GetCharacterKey())
    if copper == 0 and not localState.vouched then return nil end
    return copper
end

-- File one reading into this character's own history. The mailbox gold is the one
-- this client last read (Dashboard.lua's mailbox reading, else the consented
-- roster's), and a sum that does not cover the whole mailbox is passed as such, so the
-- series files the balance alone under its unknown-mail flag.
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

-- Whether the consented half above is wired for this session, which files the same
-- reading into the same history through CaptureGold: then this half stands down, so a
-- money change costs one read and one debounce, not two.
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
        -- The last chance before the file is written: a pending reading is filed now,
        -- because the timer that would have filed it never fires across the teardown.
        -- AHEAD of the consented stand-down below, and on purpose: a reading armed
        -- while this half ran is still this half's to file even when consent opened
        -- after the arm (the region resolving, a policy arriving). The consented
        -- flush rescues only ITS own pending capture, so standing down first left
        -- this one latched and lost. Where both file, the series keeps one reading.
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

-- The hidden frame, built at load: AceEvent binds one handler per (addon, event) and
-- PLAYER_MONEY's belongs to the consented half above, which a second registration
-- would silently replace. Each registration is pcall'd, so a client that does not know
-- an event loses that one reading rather than the file.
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
