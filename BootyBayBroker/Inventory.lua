-- Inventory.lua — captures bag (and last-known bank) contents.
--
-- BAG_UPDATE_DELAYED is debounced (default 30s) so a looting/vendoring burst
-- collapses to one scan. Bank containers are readable ONLY while the bank frame
-- is open, so BANKFRAME_OPENED persists a merged, bank-inclusive capture right away
-- (never gated on the debounce — a visit shorter than the window would otherwise
-- lose the bank data). The module-local cache behind it is refreshed on every bag
-- update while the frame stays open, catching deposits/withdrawals, but THROTTLED
-- (BANK_RESCAN_THROTTLE) because that event fires once per item move: the leading
-- edge keeps a lone deposit immediate and BANKFRAME_CLOSED flushes whatever the
-- window deferred. Every later bags-only capture folds the cache back in, so
-- includesBank and the bank counts survive routine bag churn.
-- Per item we record {itemId, count, unboundCount, bankCount}:
--   count       — total across bags + last-known bank
--   unboundCount— stacks the client reports as not soulbound (auctionable value)
--   bankCount   — stacks located in bank containers
-- Beside the rows the block carries includesBank, `at` (the instant the BAGS were
-- read), `bankAt` (the instant live bank containers last answered, which survives
-- session boundaries and can be far older) and `bankSlots` (how wide that bank read
-- was, which is what lets the next visit tell a whole-bank read from a partial one).
-- Only the LAST of those four is local. `includesBank` is a required wire field, `at`
-- crosses as `inventory.observedAt` (helper 1.6.0) and `bankAt` as
-- `inventory.bankObservedAt` (helper 1.7.0) — desktop protocol.rs `InventoryCapture`.
-- This header called all four "local-only fields the wire does not carry" long after
-- that stopped being true, and it is the sentence a future editor reads before
-- deciding a change here is free: it is not. Changing what one of these
-- MEANS is a wire change and takes the service-first ordering (never helper-first —
-- the accepting schema is `.strict()`, so an undeclared field is a 400 that abandons
-- the whole chunk). Each field's own write at the end of CaptureInventory states its
-- current side of that split and is the copy to trust.
-- The 3000-unique-id cap and a tonumber() check of every numeric field harden
-- against oversized SavedVariables and a non-numeric answer. No container read
-- carries a SecretValue annotation on a live client, and tonumber() would not
-- scrub one if it did (the documented scrub is `scrubsecretvalues`).

local ADDON_NAME, BBB = ...

BBB.INVENTORY_DEBOUNCE = BBB.INVENTORY_DEBOUNCE or 30 -- seconds
BBB.INVENTORY_MAX_ITEMS = BBB.INVENTORY_MAX_ITEMS or 3000

-- Smallest gap between two full bank sweeps while the frame is open. BAG_UPDATE_DELAYED
-- coalesces ONE action, not a burst of them, so a bank sort or a Deposit-All-Reagents
-- fires roughly once per item MOVE — and a fully-purchased retail bank is 6 tabs x 98
-- slots, so an unthrottled rescan per firing is tens of thousands of container reads
-- and as many short-lived tables inside a few seconds, in the frames the bank UI is
-- itself rebuilding. Short enough that a human deposit still caches within the visit,
-- long enough that a machine-speed sort collapses into a handful of sweeps.
BBB.BANK_RESCAN_THROTTLE = BBB.BANK_RESCAN_THROTTLE or 0.5 -- seconds

-- How long a NARROWER bank read must hold before it is accepted over the wider
-- reading the rows already carry (see scanBankIntoCache's refusal, and the state
-- comments on bankSlotsSeenMax / bankFirstReadAt).
--
-- The two readings a narrow read can be are indistinguishable at the client: the UI's
-- container cache repopulates per container after its own BAG_UPDATE, so a player who
-- zones in and walks straight to the bank opens it with the main bank answering and
-- the bank bags reporting 0 slots — which is byte-for-byte what a bank bag SLOT with
-- no bag in it reports. The first is transient and lasts about as long as the loading
-- screen; the second is permanent and must be adopted, or a player who sold a bank bag
-- would have every read of their real bank refused for ever.
--
-- So they are told apart by TIME, the same way BMAH_EMPTY_MIN_SEPARATION tells a
-- pre-answer empty BMAH read from a genuinely empty market, and with the same shape:
-- an anchor that is never advanced within the window (bankFirstReadAt, the visit's
-- first read) and a separation far longer than the transient can span yet far shorter
-- than a bank visit. Ten seconds is both — the container cache repopulates within a
-- second or two of the zone-in that emptied it, and a player at a bank is there for
-- longer than that — so a real narrowing costs at most one visit's claim and a
-- transient one costs nothing at all.
--
-- Measured on the MONOTONIC clock the rescan throttle uses (nowSeconds), not on the
-- server clock the stamps use: this is an elapsed-time question inside one visit, and
-- that clock cannot be moved backwards by a time sync. A client publishing neither
-- clock reads a constant, so the separation never elapses and a narrowing is refused
-- for the whole visit — the direction that keeps rows rather than deleting them, and
-- the next visit re-measures from a floor of its own.
BBB.BANK_NARROW_MIN_SEPARATION = BBB.BANK_NARROW_MIN_SEPARATION or 10 -- seconds

-- Monotonic seconds for the rescan throttle, mirroring Scanner.lua's nowSeconds:
-- GetTime (frame clock) is preferred, then the coarse wall clock, then 0 so a client
-- (or a test) with neither still runs — a constant clock simply routes every rescan
-- through the timer instead of taking the leading edge, which is slower but never
-- lossy.
--
-- CALLABILITY, not presence (#308), and the answer scrubbed like every other client
-- claim: a truthy non-function passes an `if` and raises at the call, and a
-- non-numeric or NaN answer raises at the first comparison instead. Core.lua records
-- the identical `_G.X and _G.X()` shape as a shipped defect. Every caller here runs
-- inside a handler that swallows the raise, so the cost is the whole lane rather than
-- one reading — and an unusable probe must degrade to the documented constant, not to
-- a value that poisons the arithmetic downstream of it.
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

-- ALL character-scoped RAM-only state, in ONE table so claimStateFor can reset it
-- as a SET rather than a field at a time. These are module locals, so they survive
-- a character switch inside ONE addon load; their correctness otherwise rests
-- entirely on WoW tearing the addon Lua VM down between logins, which nothing here
-- asserts. When that assumption fails the merge below writes character A's bank
-- stacks into character B's rows with includesBank = true — corruption neither the
-- desktop nor the server can detect — and A's leaked `pending` sends B's idle
-- logout down the unconditional-capture branch, overwriting B's richer
-- bank-inclusive snapshot with a bags-only one.
--
-- The reset used to name the fields individually and missed `bankOpen`, which is
-- the flag that AUTHORIZES reading a bank container: a bank frame still open across
-- a character switch made B's first capture scan containers that report nothing,
-- install an EMPTY cache over B's stored bank rows, and label the result
-- includesBank = true. Replacing the whole table is what makes adding a field
-- unable to forget its reset.
--   pending        — a debounced capture is armed
--   bankOpen       — the bank frame is open, so bank containers are readable
--   bankCache      — last-known bank contents:
--                    { order = {itemId...}, items = {[itemId] = {count, unbound}},
--                      partial = true|nil, at = <stamp>|nil, slots = <count>|nil }.
--                    RAM-only, so it dies at logout/reload (SavedVariables keep the
--                    last MERGED snapshot); rebuilt from scratch on every bank open
--                    and on every bag update while the frame is open. Deliberately
--                    NOT cleared on BANKFRAME_CLOSED: bank contents cannot change
--                    while the bank is closed, so the snapshot stays valid for
--                    merging until the next visit.
--                    `partial` marks a cache KNOWN to be missing bank stock, and TWO
--                    readers set it. seedBankCacheFromStored sets it when it rebuilt
--                    from a snapshot that carried bank rows without claiming to cover
--                    the bank — i.e. the cache is missing whatever INVENTORY_MAX_ITEMS
--                    dropped. scanBankIntoCache sets it when the read it is installing
--                    saw FEWER slots answer than this visit has already seen answer
--                    (bankSlotsSeenMax below), which is a bank that answered in part.
--                    A live read at the visit's full width leaves it unset, which is
--                    what un-sticks a character. CaptureInventory reads it: see
--                    includesBank there.
--                    `at` is when the LIVE containers were read, carried across the
--                    session boundary by seedBankCacheFromStored so a bank nobody has
--                    revisited for a year cannot borrow the bag pass's freshness.
--                    `slots` is HOW WIDE the read behind these rows was, and it is what
--                    lets the completeness floor outlive its own window: it is persisted
--                    beside the rows as inventory.bankSlots, carried back by
--                    seedBankCacheFromStored, and seeded into bankSlotsSeenMax at the
--                    next open. Absent on a cache rebuilt from a snapshot written before
--                    the field existed, which reads as "no floor" rather than as zero.
--   bankRescanAt   — nowSeconds() of the last BAG_UPDATE-driven bank sweep, the one
--                    the throttle bounds. Stamped on the attempt, successful or not:
--                    a sweep that ends in a trust bail cost the same container reads.
--                    Cleared per visit by OnBankOpened, so the opening sweep never
--                    defers the visit's first real bag update.
--   bankRescanArmed— a rescan was suppressed by the throttle and a timer is queued
--                    for it. OnBankClosed flushes it before dropping bankOpen, so a
--                    deposit made inside the window still reaches the cache. Cleared
--                    ONLY by a sweep that installed a cache (or by the close, which
--                    ends the visit): a sweep that read nothing has not answered the
--                    rescan and must not consume the arm both recoveries run on.
--   bankSlotsSeen  — slot count of the last bank read this visit INSTALLED. Used only
--                    on the close path, as the "did the frame stop answering" test:
--                    see scanBankIntoCache.
--   bankSlotsSeenMax— the widest bank this character is KNOWN to have, and therefore
--                    the floor every read of this visit is measured against. Its twin
--                    above answers "has the frame stopped answering SINCE the last good
--                    read" (a close-path refusal); this one answers "did this read see
--                    the whole width" (a MARK, on every path, plus the refusal below).
--                    Two questions, so two counters: the last read can legitimately be
--                    narrower than the widest — a bag pulled out of a bank bag slot
--                    mid-visit — and that case must understate rather than refuse.
--                    NOT per visit, unlike bankSlotsSeen, and that difference is the
--                    whole of the F1 fix: a floor cleared at frame-open leaves the
--                    visit's FIRST read — the one most likely to be narrow, taken
--                    before the client's container cache has repopulated — unguarded by
--                    construction. OnBankOpened seeds it from the width the current rows
--                    were read at (the RAM cache's `slots`, or `inventory.bankSlots` off
--                    disk when this session has no cache yet).
--   bankFirstReadAt— nowSeconds() of the FIRST read of this visit that got past the
--                    trust bails, installed or refused. The anchor for
--                    BANK_NARROW_MIN_SEPARATION and never advanced within the visit, the
--                    shape BMAH_EMPTY_MIN_SEPARATION's `firstAt` uses. Per VISIT, so
--                    OnBankOpened clears it.
--   overflowWarned — the cap message discloses a SILENT truncation of THIS
--                    character's capture, so it is owed to each character once, not
--                    once per addon load (which left a player's overflowing bank alt
--                    unreported behind whichever character overflowed first).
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
        overflowWarned = false,
    }
end

local state = freshState(nil)

-- Discard RAM-only state captured under a different character. Nothing is lost:
-- the stored snapshot re-seeds the bank cache through seedBankCacheFromStored.
local function claimStateFor(key)
    if not key or key == state.owner then return end
    state = freshState(key)
end

-- ── Container API shim: prefer C_Container.*, fall back to the pre-10.0 globals.
-- Returns raw itemID / stackCount / isBound (unscrubbed) so the aggregator below
-- can apply the tonumber() check uniformly.
local Container = {}
do
    -- FILE SCOPE: a raise here takes the whole module at load rather than one
    -- container, which is what a namespace poisoned by an addon loading BEFORE ours
    -- produces. Same rule as the call-time reads below, where it matters less.
    local C = _G.C_Container
    if type(C) == "table" and C.GetContainerNumSlots and C.GetContainerItemInfo then
        function Container.numSlots(bag)
            return tonumber(C.GetContainerNumSlots(bag)) or 0
        end
        function Container.itemInfo(bag, slot)
            local info = C.GetContainerItemInfo(bag, slot)
            if not info then return nil end
            -- ABSENT MEANS UNKNOWN, AND UNKNOWN FAILS TOWARD BOUND — the same rule
            -- the legacy branch below states in full, and it is not the weaker
            -- branch's alone. `nil` reads downstream as "not soulbound", so a struct
            -- that ever stopped publishing the field (a shape change) would credit
            -- every soulbound stack as auctionable
            -- and inflate the uploaded figure by the character's whole bound stock,
            -- indistinguishably from a genuinely unbound bank.
            local isBound = info.isBound
            if isBound == nil then isBound = true end
            return info.itemID, info.stackCount, isBound
        end
    else
        local gNum, gInfo = _G.GetContainerNumSlots, _G.GetContainerItemInfo
        function Container.numSlots(bag)
            return (gNum and tonumber(gNum(bag))) or 0
        end
        function Container.itemInfo(bag, slot)
            if not gInfo then return nil end
            -- icon,count,locked,quality,readable,lootable,link,isFiltered,noValue,itemID,isBound
            local _, count, _, _, _, _, link, _, _, itemID, isBound = gInfo(bag, slot)
            if not itemID and type(link) == "string" then
                itemID = tonumber(link:match("item:(%d+)"))
            end
            -- A client old enough to lack C_Container may predate the 11th return
            -- entirely, and `nil` there reads downstream as "not soulbound" — which
            -- would credit every soulbound stack as auctionable, the one direction
            -- the aggregator's comment promises never to go. Absent means unknown,
            -- and unknown fails toward BOUND so the count can only under-report.
            if isBound == nil then isBound = true end
            return itemID, count, isBound
        end
    end
end

-- The container-index scrub, the slot-count ceiling, the reagent-bag predicate and
-- the bank container map used to live here as four local functions. They now live
-- in Containers.lua, which loads immediately before this file in every TOC. The move
-- is what stops the hazardous bank layout being re-derived by the logistics
-- consumers; the hazard itself, and every ceiling that bounds it, is documented at
-- its new home.
--
-- Resolved at CALL time, never captured into a file-scope local. A capture would
-- read nil if the TOC order ever regressed, and the failure would be SILENT on
-- every flavor: the bank capture stops while includesBank keeps claiming coverage,
-- and neither the desktop nor the server can detect it. The order
-- is pinned in verify-toc-manifests.test.mjs and asserted in test_containers.lua as
-- well, so nothing rests on one guard.

-- Retail's published reagent-bag id, and the fallback when the client's own enum
-- cannot be trusted. Same lesser-duplication trade Bags.lua takes: dropping the
-- container instead would silently omit most of a crafter's carried value. Stays
-- here because only the carried-bag walk below reads it.
local REAGENT_BAG_INDEX = 5

-- Carried containers: backpack (0), equipped bag slots, and the reagent bag when
-- the client has one. Derived arithmetically so a reagent bag shifts nothing.
-- Deliberately EXCLUDED here and in Containers.bankContainersToScan, stated so a
-- later edit cannot widen the set by accident:
--   * the KEYRING (Enum.BagIndex.Keyring, -2 on the Classic clients) — soulbound
--     keys, no auction value, and never worth a container read;
--   * the REAGENT BANK (-3) — folded into the character bank tabs on retail 11.2+
--     and absent on every Classic flavor, so no supported client has one;
--   * the WARBAND / account bank tabs (Enum.BagIndex.AccountBankTab_*) — that stock
--     belongs to the ACCOUNT, so counting it would inflate every alt's inventory by
--     the same shared stacks;
--   * the warband bank's GOLD (retail `C_Bank.FetchDepositedMoney`), for the same
--     reason one bullet up and stated here because it is the exclusion nobody would
--     look for in an ITEM list. Gold.lua reads `GetMoney()`, which is the character's
--     carried copper alone, so account-scoped gold sits in neither lane — a retail
--     player who parks their liquid gold in the warband bank shows a near-zero net
--     worth across their whole roster, and retail characters DO upload. Counting it
--     is not a matter of adding a read: it needs an ACCOUNT-scoped row written once
--     per account rather than per character, which is a wire shape this format does
--     not have, and folding it into a character's `gold` would be exactly the
--     double-count the bullet above refuses. Recorded as a decision rather than left
--     to look like an oversight; the data half waits on #325/#173.
local function bagsToScan()
    local bags = { 0 }
    local numBagSlots = BBB.Containers.bagSlotCount(_G.NUM_BAG_SLOTS) or 4
    for i = 1, numBagSlots do bags[#bags + 1] = i end
    if BBB.Containers.hasReagentBag() then
        -- THE TYPE at both depths, not the truthiness. `containerIndex` validates the
        -- VALUE the enum publishes; it cannot validate the namespace it is read from,
        -- and `_G.Enum and Enum.BagIndex` reaches the index for every truthy value a
        -- co-resident addon may have left in `Enum` — where it raises, inside the
        -- capture timer that swallows it. Containers.lua's header states the rule for
        -- the whole container map; this is the same read on the BAG half of it.
        local enum = _G.Enum
        local bagIndex = type(enum) == "table" and enum.BagIndex or nil
        local published = type(bagIndex) == "table"
            and BBB.Containers.containerIndex(bagIndex.ReagentBag) or nil
        bags[#bags + 1] = published or REAGENT_BAG_INDEX
    end
    return bags
end

-- Rebuild the bank cache from the live bank containers. Every caller gates on
-- bankOpen, so the only call made outside a confirmed-open frame is the close-time
-- flush, which runs on the FIRST of the two BANKFRAME_CLOSED dispatches and is
-- guarded accordingly (`atClose`, below). What the containers report after that is
-- belief rather than evidence in this repo — the addon has always assumed nothing,
-- and the gates here hold either way. Same numeric check as the capture path.
--
-- Builds into LOCALS and installs them only once the read is shown to be
-- trustworthy: the container API answers 0 slots for a container it cannot read
-- (bank frame closed, or the UI's container cache not yet repopulated after a
-- loading screen), which is indistinguishable from an empty container. Installing
-- an empty cache over a good one is not a smaller snapshot, it is a WRONG one —
-- includesBank stays true, so the row claims "this character's bank is empty" as
-- fact, and nothing in the addon, the desktop or the server can detect it.
--
-- `atClose` marks the ONE call made from OnBankClosed, and buys the third trust gate:
-- a read that answers with FEWER slots than this visit's last INSTALLED read is a
-- frame that has already stopped answering for part of the bank. It is deliberately
-- close-only — pulling a bag out of a bank bag slot legitimately drops the slot count
-- mid-visit — and it is what makes the close-time flush landable without a live
-- client: whether the containers really still answer on the first BANKFRAME_CLOSED is
-- documented but unverified, so the flush is built so that BOTH answers are
-- acceptable. If they answer, the deposit the throttle deferred is caught; if they do
-- not, the read reports 0 slots (gate one) or a regressed count (this gate) and the
-- cache simply keeps what it had.
--
-- Takes `self` rather than reaching for the file's BBB upvalue, like every other
-- write path in this addon: the two are the same table only because Core registers
-- BBB itself as the AceAddon object, and a scoped copy of the addon table (which the
-- suite uses heavily) would otherwise have this function stamp its cache from the
-- REAL client's clock while every other read went through the copy.
local function scanBankIntoCache(self, atClose)
    local items, order = {}, {}
    local slotsSeen, kept, scrubbed = 0, 0, 0
    for _, bag in ipairs(BBB.Containers.bankContainersToScan()) do
        local slots = Container.numSlots(bag)
        slotsSeen = slotsSeen + slots
        for slot = 1, slots do
            local rawId, rawCount, bound = Container.itemInfo(bag, slot)
            local itemId = tonumber(rawId)
            local count = tonumber(rawCount)
            if itemId and count and itemId > 0 and count > 0 then
                kept = kept + 1
                local b = items[itemId]
                if not b then
                    b = { count = 0, unbound = 0 }
                    items[itemId] = b
                    order[#order + 1] = itemId
                end
                b.count = b.count + count
                if not bound then b.unbound = b.unbound + count end
            elseif rawId ~= nil or rawCount ~= nil then
                -- The slot HELD something we could not read (a field that stopped
                -- being a number). An empty slot returns nothing at all and is not
                -- counted here.
                scrubbed = scrubbed + 1
            end
        end
    end
    -- At least one bank container answered with capacity. That is all this proves —
    -- NOT that the whole bank answered: slotsSeen is summed across every container, so
    -- the 24/28-slot main bank alone clears it while the bank bags say nothing. It is
    -- the "read nothing" gate, and the slots-regression gate below is the one that
    -- speaks to completeness (on the close path, where a partial read is expected).
    if slotsSeen == 0 then return end
    -- Everything the client did return failed the numeric check — a return-shape
    -- change, not an empty bank.
    if kept == 0 and scrubbed > 0 then return end
    if atClose and state.bankSlotsSeen and slotsSeen < state.bankSlotsSeen then return end
    -- The visit's anchor for BANK_NARROW_MIN_SEPARATION, stamped on the first read that
    -- got this far — installed or not, because a refused read is still an observation
    -- of what the containers were willing to say, and the separation asks how long they
    -- have had to change their answer. Never advanced within the visit (the BMAH
    -- `firstAt` rule), so a burst of narrow reads cannot keep pushing its own deadline
    -- out of reach.
    if not state.bankFirstReadAt then state.bankFirstReadAt = nowSeconds() end
    -- Did this read see the whole bank? Getting past the three bails above proves the
    -- containers ANSWERED — not that all of them did, and the gate above says so
    -- outright: slotsSeen is summed, so the 24/28-slot main bank alone clears it while
    -- the bank bags say nothing. That is a real state and not a contrived one: the UI's
    -- container cache repopulates per container after its own BAG_UPDATE, so a player
    -- who zones in and walks straight to the bank can open it with the main bank
    -- answering and the bank bags not — and the cache installed from that read used to
    -- carry no mark at all, so includesBank claimed a bank observation over a bank
    -- missing every bank-bag item, with nothing downstream able to detect it.
    --
    -- Compared against the widest reading this character is KNOWN to have, which
    -- OnBankOpened seeds from the rows themselves (the cache's `slots`, or
    -- `inventory.bankSlots` off disk) rather than clearing per visit. A floor that
    -- starts empty at frame-open cannot mark the read most likely to be narrow — the
    -- visit's first, taken the instant the frame opens — so the guard was blind exactly
    -- where it was needed.
    local widest = state.bankSlotsSeenMax
    local partial = (widest ~= nil and slotsSeen < widest) or nil
    -- MARK, never refuse — EXCEPT over prior evidence this visit has not yet
    -- re-measured. The two cases differ in what installing costs:
    --
    --   * A narrowing AFTER this visit has already installed a read (bankSlotsSeen is
    --     set) is the case the mark was written for: the player moved something, the
    --     new read is the newer observation of a bank they are standing at, and
    --     refusing it would throw away a real reading. Install it, understate the
    --     claim, and let includesBank stay withheld.
    --   * A narrow read that is the visit's FIRST is not newer evidence about the
    --     containers that did NOT answer — it says nothing about them at all. Installing
    --     it deletes their rows (the cache is what the fold and the next session's seed
    --     both read) while the surviving rows still look like a whole bank, which is the
    --     P1 this refusal closes. The prior reading is the only copy of that stock, so
    --     it is kept and this read contributes nothing.
    --
    -- The prior reading is not required to be in RAM, and testing for it would put the
    -- guard back where it was blind: on the session that walks straight to the bank
    -- there is no cache at all, and the stored rows have not been reached yet
    -- (CaptureInventory seeds them only after the bag pass and the consent gate). What
    -- makes the refusal safe is that the FLOOR itself came from those rows — a floor
    -- exists only where a wider reading is on disk or in memory, so refusing installs
    -- nothing over nothing, and seedBankCacheFromStored then rebuilds the wider reading
    -- from the record it validates.
    --
    -- Refused BEFORE bankSlotsSeen and bankSlotsSeenMax move and before the arm is
    -- consumed at the end: a read that installed nothing has answered no rescan and has
    -- measured no width, exactly as the three trust bails above leave everything alone.
    --
    -- The separation is what stops that refusal becoming a permanent stall for a bank
    -- that genuinely narrowed — see BANK_NARROW_MIN_SEPARATION for why time is the only
    -- discriminator the client offers.
    if partial and not state.bankSlotsSeen then
        -- A WINDOW, through StoredBound and clamped at 0 like BANK_RESCAN_THROTTLE:
        -- an unreadable value must not shorten the separation to nothing, while an
        -- explicit 0 still means "adopt a narrowing immediately", which is what an
        -- escape hatch (and a test that wants the old behaviour) asks for.
        local separation = math.max(0, BBB.StoredBound(BBB.BANK_NARROW_MIN_SEPARATION, 10))
        if (nowSeconds() - state.bankFirstReadAt) < separation then return end
    end
    state.bankSlotsSeen = slotsSeen
    if not widest or slotsSeen > widest then state.bankSlotsSeenMax = slotsSeen end
    -- WHEN the live containers answered. The stored block's own `at` is the BAG read
    -- time, and the bank half of a merged row can be years older than it: a character
    -- who visits the bank once and never again re-seeds that same stock from its own
    -- prior output for ever, under a stamp seconds old. Written here — the one place a
    -- LIVE container read happens — so the stamp can only ever mean "read from the
    -- bank itself", and carried forward from disk by seedBankCacheFromStored.
    --
    -- Omitted rather than zeroed on a clockless client, the rule the character
    -- envelope and both `at` siblings follow: a 0 would be a lie the reader cannot
    -- detect, while a missing field reads as "unstamped".
    -- `slots` rides with the rows so the floor above can be rebuilt from them: the read
    -- that produced this cache is the only thing that knows how wide it was, and both
    -- the session boundary and the frame-open reset lose that unless it is written down.
    state.bankCache = { items = items, order = order, partial = partial,
        slots = slotsSeen, at = self:ServerNow() }
    -- Any sweep satisfies a rescan the throttle deferred, whichever caller asked for
    -- it — so the armed flag is cleared here rather than at each call site. BELOW the
    -- three bails, not above them: the arm is what both recovery paths run on (the
    -- deferred timer bails unless it is set, and OnBankClosed flushes only when it
    -- is), so clearing it at entry let a sweep that installed NOTHING cancel both.
    -- Any other caller sweeping while the containers transiently answer 0 slots —
    -- CaptureInventory's `if state.bankOpen` arm is the one in the addon — then left
    -- the deferred deposit in neither the bags nor the cached bank while
    -- includesBank stayed true: a wrong bank snapshot nothing downstream can detect.
    -- A sweep that installs a cache has genuinely answered the rescan; one that
    -- bailed has not, and must leave the arm for whoever can.
    state.bankRescanArmed = false
end

-- Rescan the open bank, LEADING-EDGE throttled. The first bag update of a burst still
-- sweeps immediately, so a lone deposit is cached at once and the worst-case staleness
-- is bounded BY the window rather than starting at it; the rest of the burst arms one
-- timer between them. OnBankClosed flushes an armed rescan before it drops bankOpen.
--
-- `bankRescanAt` tracks THIS mechanism only, and OnBankOpened clears it, so the visit's
-- own opening sweep does not start a window that would then defer the player's first
-- real action. That distinction is load-bearing rather than tidy: the deferral window
-- is the one interval in which a deposit is in neither the bags nor the cached bank,
-- and the close-time flush can only close it if the containers still answer there —
-- documented, but unverified in game. Confining the throttle to consecutive BAG_UPDATE
-- rescans means the exposure needs a genuine sub-window BURST that also ends in an
-- immediate close, which is machine speed, not hand speed.
local function rescanBankThrottled(self)
    -- THE SHIPPED 0.5, not 0: `or 0` here while the top of the file ships 0.5. One of
    -- FOUR reads whose inline fallback disagreed with its own declaration; the other
    -- three are all in Scanner.lua — SCAN_RESPONSE_TIMEOUT (0 vs 30),
    -- SCAN_PACE_MAX_PAGE_STRETCH (1 vs 4) and SCAN_ROWS_PER_TICK (1 vs 500) — and all
    -- four are corrected. That set is established by JOINING every `BBB.X = BBB.X or
    -- d` declaration against every `StoredBound(BBB.X, f)` call, never by inspection:
    -- two deliberate disagreements survive the join and Constants.lua names both.
    --
    -- A throttle interval is a WINDOW, so zero does not make it
    -- tighter — it removes the throttle, and every BAG_UPDATE of a bank sort then
    -- takes the leading edge, which is the tens-of-thousands-of-container-reads burst
    -- the declaration's own comment exists to bound. An explicit 0 still means "no
    -- throttle", which is what the max(0, …) admits and what a test asking for the
    -- leading edge every time wants.
    local throttle = math.max(0, BBB.StoredBound(BBB.BANK_RESCAN_THROTTLE, 0.5))
    local last = state.bankRescanAt
    if not last or (nowSeconds() - last) >= throttle then
        state.bankRescanAt = nowSeconds()
        scanBankIntoCache(self)
        return
    end
    if state.bankRescanArmed then return end
    state.bankRescanArmed = true
    -- Capture the owner this timer was armed for. claimStateFor replaces the whole
    -- state table on a character switch, so without this the callback would sweep
    -- whatever bank is in front of the addon when it fires and install it as the
    -- current character's — the same live-upvalue mistake the capture debounce below
    -- carried, with a worse payload.
    local owner = state.owner
    -- THE ARM IS NOT CLEARED WHEN THE TIMER DOES NOT TAKE, and that is the opposite
    -- of the two debounces' rule for a reason this lane does not share with them.
    -- `bankRescanArmed` is not a "do not arm twice" flag: it is "a sweep is owed",
    -- and OnBankClosed reads it to decide whether to flush before the containers stop
    -- answering. The leading-edge branch above consults the throttle CLOCK and never
    -- this flag, so a set flag costs no later sweep — it only costs the deferrals
    -- inside the current window, which there is no timer to serve anyway. Clearing it
    -- would drop the close-time flush, which is the one read that cannot be retried.
    BBB.ClientAfter(throttle, function()
        -- Not ours any more, or already answered by an intervening sweep that
        -- actually installed a cache (scanBankIntoCache clears the arm only then).
        if state.owner ~= owner or not state.bankRescanArmed then return end
        -- The visit ended inside the window; OnBankClosed already had its chance to
        -- flush, and the containers no longer answer.
        if not state.bankOpen then
            state.bankRescanArmed = false
            return
        end
        state.bankRescanAt = nowSeconds()
        -- The arm is consumed by the sweep, and only if the sweep installs
        -- something. Clearing it here first would make this timer the one caller
        -- that can still cancel the close-time flush by reading nothing — the exact
        -- defect the clear was moved out of scanBankIntoCache's entry to close. A
        -- sweep that bails leaves the flag set, so the next bag update past the
        -- throttle window takes the leading edge and OnBankClosed still flushes.
        scanBankIntoCache(self)
    end)
end

-- Shape rules for the four cells seedBankCacheFromStored reads back off disk. On
-- NUMBERS they are the WIRE's own — protocol InventoryItemTuple is one int4Id plus
-- three int4NonNegative cells, and the desktop reads the row with an exact-length
-- `tuple_i64`, so a cell outside that domain drops the whole row without a word.
--
-- Not on STRINGS, and the gap is deliberate rather than overlooked: `tonumber` coerces
-- `"2589"` where the desktop's `as_i64` rejects a `Value::Str` outright. That coercion
-- predates these rules — the bare `tonumber` calls they replace did it too — and it
-- runs in the REPAIR direction, since what gets rebuilt is the coerced NUMBER, so a
-- string cell that would have cost the whole row now ships as a valid one. Narrowing to
-- the reader's exact string posture would delete data the reader would have accepted
-- had the addon written it properly, which is the wrong trade for a heal path.
--
-- They are applied on THIS side because two of the three ways a bad cell fails are
-- worse than the dropped row the reader would settle for:
--
--   * a NaN ITEM ID raises. `tonumber` hands a `0/0` written by a hand edit or a
--     partial recovery straight back, a NaN is TRUTHY so it passes an `if itemId`
--     guard, and `items[NaN] = …` is "table index is NaN" — while READING
--     `items[NaN]` answers nil, so the presence probe beside the write cannot catch
--     it. That raise lands in a C_Timer callback, an AceEvent safecall or Collectors'
--     per-listener pcall, every one of which swallows it, so the inventory lane stays
--     dead for the session and the corrupt row is never rewritten. It is the same
--     session-long stall the `items`-is-a-string guard below exists for, one cell
--     deeper.
--   * a NON-FINITE COUNT corrupts the row the addon then re-publishes as its OWN
--     observation — and WHICH way it corrupts it depends on the interpreter, so the
--     mechanism has to be stated per implementation rather than as a fact. WoW runs
--     modified PUC-Rio Lua 5.1; this repo's suite runs LuaJIT, and the two disagree
--     about `math.max`/`math.min` with a NaN operand. Measured on both (`luajit -e`
--     and a PUC `lua -e`), for the derivation below:
--
--       row cell                LuaJIT (the harness)      PUC-Rio (the CLIENT)
--       {2589, nan, 0, 10}      {2589, 10, nan, 10}       {2589, 10, 0, 10}
--       {4306, 20, nan, 5}      {4306,  5, nan,  5}       {4306,  5, 5,  5}   <-- see below
--       {4338, inf, 0, inf}     {4338, inf, nan, inf}     {4338, inf, 0, inf}
--
--     An INFINITY survives on BOTH — it is a legal table key and rides straight into
--     cells 2 and 4 — so that half of the harm is implementation-neutral and is what
--     makes the harness RED a real RED. A NaN does NOT: PUC's `math_max` keeps its
--     running maximum when the comparison is false, so `math.max(0, nan)` is 0 there
--     and the NaN is absorbed. (LuaJIT's is also ARGUMENT-ORDER dependent —
--     `math.max(0, nan)` is nan but `math.max(nan, 0)` is 0 — so nothing here should
--     be read as a general property of `math.max`.)
--
--     The CLIENT-only harm is the middle row, and it is the worse one: `math.min(
--     bankCount, nan)` returns `bankCount` on PUC, so a NaN in the stored UNBOUND cell
--     made the rebuilt cache report the character's ENTIRE bank stock as unbound —
--     i.e. as auctionable. That passes every wire check and uploads as fact, and it
--     breaks the never-OVER-report property seedBankCacheFromStored's own docblock
--     states fifty lines below. The harness can never show it, because it yields nan
--     there instead. Rejecting the cell fixes both readings at once.
--
--     Where a non-finite cell LANDS on the next reload is deliberately NOT claimed:
--     WoW's serializer is not testable from this repo. The only measurable part is
--     what the tokens Lua's own `%.17g` produces do when a chunk is loaded — `inf`
--     and `nan` are bare IDENTIFIERS, so they read back as nil and hollow the tuple
--     (which `tuple_i64` then drops whole), while `-inf` is arithmetic on a nil global
--     and raises while the file is EXECUTING, losing every table in it.
--
-- The id rule is Names.lua's RecordItemName rule, semantically: that one spells its
-- ceiling `itemId >= 2 ^ 31` where this spells `id > INT4_MAX`, which the integrality
-- clause makes equivalent for every value either accepts. Both clauses are
-- load-bearing and independently so: NaN fails INTEGRALITY (math.floor(NaN) is NaN and
-- NaN ~= NaN — true on both interpreters), while an infinity passes it
-- (math.floor(inf) is inf) and is rejected by the CEILING instead.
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

-- The bank read time coming BACK off disk, held to the wire's positive-safe-integer
-- shape rather than to the INT4 rule its two neighbours use: a clock is not a count,
-- and INT4_MAX is the year 2038, so borrowing that ceiling would start silently
-- dropping every stamp on a date this addon may well still be installed on. Same
-- shape Bridge.lua holds the delivered window's expiry to, and for the same reason —
-- `tonumber` hands `0/0` and `1/0` straight back, and a non-finite stamp carried
-- forward would render as a bank read at the end of time.
local function storedStamp(value)
    local n = tonumber(value)
    if not n or n <= 0 or n >= 2 ^ 53 or n ~= math.floor(n) then return nil end
    return n
end

-- Rebuild the last-known bank snapshot from a STORED capture. bankCache is
-- RAM-only, so it is nil again after every login/reload — but bank contents cannot
-- change while the character is offline, so the persisted snapshot is still valid
-- and must not be thrown away by the session's first bags-only capture (the same
-- hazard FlushInventoryOnLogout guards at teardown, at the other end of the
-- session). `bankCount` (index 4) is exactly the bank share of `count`, so counts
-- are recovered exactly. Only the bank's UNBOUND share is not stored separately, so
-- it is derived as the largest share provably in the bank — total unbound minus
-- everything that could have been unbound in the bags. That can never OVER-report
-- auctionable stock, and it is exact whenever the bag share is fully unbound, which
-- is the normal case for stackable trade goods.
--
-- The reconstructed unbound share degrades one way only: a character whose BAG
-- share is soulbound records the bank's unbound share as 0, and the next session
-- seeds from that 0 and stores 0 again, so the auctionable-value view under-reports
-- that character until the next physical bank visit rewrites the cache from live
-- containers. Recovering it needs the bank's unbound count stored as a fifth tuple
-- cell, which the wire cannot carry (both the Rust reader and the Zod tuple are
-- fixed at four), so the stickiness is a property of the format, not an oversight.
local function seedBankCacheFromStored(inventory)
    if type(inventory) ~= "table" then return end
    -- `items` is UNTRUSTED input read as an array. SavedVariables is a Lua file the
    -- client rewrites wholesale at logout, so a crash mid-write, a hand edit or a
    -- partial recovery leaves any cell holding any value — the string-where-an-array-
    -- belongs shape support/corrupt_records.lua enumerates. `or {}` does not cover it:
    -- a string is TRUTHY, so it reaches ipairs and raises. That raise lands in
    -- Collectors' per-listener pcall, which prints the fault line once and moves on, so
    -- the whole inventory lane stays dead for the session while the corrupt cell is
    -- never rewritten — and every entry point (OnBankOpened, the capture debounce,
    -- FlushInventoryOnLogout) hits the same line. Refusing costs nothing that is not
    -- already lost: the capture that follows overwrites the unreadable record with a
    -- fresh one, and a cache that was never seeded leaves includesBank false, which is
    -- the fail-closed answer for a snapshot whose rows cannot be read at all. Guarding
    -- the CELL rather than the claim on purpose — the includesBank arm below reaches
    -- the same ipairs, so a guard keyed on the claim leaves half the raise standing
    -- (measured: both arms raise on the same cell). Same shape as the sibling reader in
    -- Collectors.lua, BBB:InventoryCountText.
    if type(inventory.items) ~= "table" then return end
    -- The BANK read time the snapshot recorded, not the bag one beside it: this
    -- rebuild is the bank half being carried forward unchanged, so it carries the
    -- stamp of the visit that actually read it. Absent on a snapshot written before
    -- the field existed, which reads as "unstamped" rather than as "now".
    local bankAt = storedStamp(inventory.bankAt)
    -- The WIDTH the rows were read at, through the same count rule its neighbours use
    -- (a slot count is a count, not a clock). Carried forward for the reason `bankAt`
    -- is: the completeness floor is a claim about the reading these rows came from, and
    -- a rebuild that drops it hands the next visit a floor of nothing — which is the
    -- state the visit's first read used to be measured in. Absent on a snapshot written
    -- before the field existed, which reads as "unmeasured" rather than as zero.
    local bankSlots = storedCount(inventory.bankSlots)
    local items, order = {}, {}
    for _, row in ipairs(inventory.items) do
        -- Through the shape rules above, never bare `tonumber`: see there for the
        -- three ways an out-of-contract cell fails and why two of them are worse than
        -- the dropped row the desktop would settle for.
        local itemId = type(row) == "table" and storedItemId(row[1])
        local bankCount = itemId and storedCount(row[4])
        -- `not items[itemId]`: a corrupt or hand-edited file can repeat an item id.
        -- Keying `items` by id but appending to `order` per ROW would then list the
        -- id twice, the fold below would add its bank count twice, and the emitted
        -- row could violate the wire's bankCount <= count refinement — which makes
        -- the desktop drop the row, so the item disappears from the upload entirely.
        if itemId and bankCount and bankCount > 0 and not items[itemId] then
            -- An ABSENT total falls back to the bank share, exactly as it always
            -- has: a short row never carried the cell, and "bags held nothing this
            -- cell can account for" was that shape's reading before and after the
            -- domain rules (the fallback VALUE is inert — `total` feeds only
            -- `bagCount`, which is 0 for `total = bankCount` and for `total = 0`
            -- alike under the `bankCount > 0` guard above).
            --
            -- A PRESENT total the domain rules refuse is different evidence: the
            -- row is corrupt, the bag share is unknowable, and crediting the bank
            -- with every unbound copy would over-report auctionable stock — the one
            -- direction this reconstruction's own header forbids, on the next
            -- capture's wire. So the INFERENCE is refused while the bank count
            -- itself (its own validated cell) is kept. The pre-domain arithmetic
            -- reached the same 0 for a huge or infinite total by accident — the
            -- unvalidated value made `bagCount` enormous and the clamp answered 0 —
            -- and the domain rules must not turn that into an attribution.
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
    -- Assigned even when the stored bank was empty: "seen and empty" is what the
    -- snapshot recorded, and dropping to nil would relabel it as "never seen". That
    -- reading belongs to a snapshot that CLAIMS the bank, so it is the claim that admits
    -- an empty result here.
    if inventory.includesBank then
        state.bankCache = { items = items, order = order, at = bankAt, slots = bankSlots }
        return
    end
    -- A snapshot that does NOT claim the bank but carries bank stock anyway is the
    -- INVENTORY_MAX_ITEMS case: the fold ran out of cap before it ran out of bank, so
    -- includesBank was withheld while the ids that did fit kept their exact bankCount
    -- cells. Those rows are a real bank reading and the only copy of it until a physical
    -- visit, so refusing to seed from them threw away stock the pre-cap behaviour kept
    -- and made every later capture of that character bags-only — a bigger loss than the
    -- false claim withholding the flag was fixing. `partial` is what stops that becoming
    -- the OTHER defect: the rebuilt cache is known-incomplete, so the fold below it can
    -- run to completion without the snapshot being allowed to claim the bank again.
    -- A genuinely bags-only snapshot has no bank row at all, so it leaves the cache nil
    -- and stays honestly "never seen".
    if #order > 0 then
        state.bankCache = { items = items, order = order, partial = true, at = bankAt,
            slots = bankSlots }
    end
end

-- The stored bank WIDTH for the current character, read without touching the record.
--
-- Deliberately the only thing OnBankOpened takes off disk, and deliberately NOT the
-- rows: EnsureCharacterEntry is what decides whether a stored record still belongs to
-- the character standing here (a generation change, or the level regression that
-- catches a delete-and-recreate under the same name), and it has not run yet at
-- frame-open. Seeding a CACHE from a record that upsert is about to replace would
-- re-publish a dead character's bank stock — the exact inheritance
-- Collectors.lua's recreated-character check in `BBB:EnsureCharacterEntry` exists to
-- prevent. A width is inert by comparison: the worst a
-- stale one can do is refuse the new character's first narrow read for one separation,
-- which understates and never invents a row.
--
-- No upsert and no capturedAt: GlobalTable is a read of db.global that cannot raise
-- (it heals a corrupt scalar rather than indexing it), and every guard below fails
-- toward "no floor", which is exactly the state this function is replacing.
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
    -- `bankOpen` is a belief about the world that only BANKFRAME_CLOSED retracts, and
    -- a fresh Init means we were not listening for some window of time — an AceAddon
    -- :Disable() -> :Enable() cycle unregisters and re-registers these very events,
    -- so a bank frame open at disable and closed before enable retracts nothing. The
    -- stale flag then authorises reading containers the client will not answer for,
    -- which is the erasure claimStateFor exists to prevent. We cannot verify it, so we
    -- do not assume it: an init that has observed no BANKFRAME_OPENED believes the
    -- bank is shut. The CACHE is deliberately kept — it is last-known data, valid the
    -- same way it is valid across a login, not a claim about what is on screen now.
    state.bankOpen = false
    -- ORDER IS A BLAST-RADIUS DECISION, and this function had the worst one available.
    -- RegisterEvent RAISES on an event the client does not publish, AceAddon's safecall
    -- protects the CALLER rather than the remaining steps, and Core runs this through
    -- step() — which pcalls and prints one chat line. So a single retired event name
    -- here used to cost every registration BELOW it: the bank listeners sat first, and
    -- a raise on one of them took the session's first-capture arm and the logout flush
    -- with it, neither of which has anything to do with the bank, on one swallowed line
    -- while the desktop kept reporting a healthy sync.
    --
    -- LIFECYCLE FIRST, FRAME-TIED LAST. PLAYER_LOGOUT, PLAYER_ENTERING_WORLD and
    -- BAG_UPDATE_DELAYED are core client events that no expansion retires; the bank
    -- events are tied to a Blizzard FRAME, which is exactly the class Blizzard does
    -- retire (retail moved the Black Market and the bank to
    -- PlayerInteractionFrameManager — BlackMarket.lua records that migration at the
    -- foot of `BBB:OnBlackMarketItemUpdate`
    -- for the event this file's sibling registers). Same rule and same pcall shape as
    -- Core.lua's NEUTRAL_FACTION_SELECT_RESULT, which states it: a raise there could
    -- not cost the registration before it.
    --
    -- Each frame-tied registration is pcall'd SEPARATELY so one retirement cannot take
    -- its neighbour either. Losing a bank listener costs the bank lane and nothing else.

    -- Flush a still-pending debounced capture on logout (same VM-teardown race as
    -- Gold: the queued C_Timer never fires once WoW tears the Lua VM down). Scoped
    -- to exactly what it rescues — see FlushInventoryOnLogout — and reuses the SAME
    -- CaptureInventory the timer calls (self-gates on full-collection consent). The
    -- shared PLAYER_LOGOUT goes through Collectors' AddEventListener fan-out since
    -- AceEvent binds only one handler per event (Gold registers it too). FIRST, as
    -- the registration whose loss costs the most: it is the only thing standing
    -- between a session of bag changes and VM teardown.
    self:AddEventListener("PLAYER_LOGOUT", "FlushInventoryOnLogout")
    -- Second signal for `bankOpen`, which otherwise only BANKFRAME_CLOSED clears.
    -- A zone change, a portal, an instance entry and a login all land here and none
    -- of them can leave a bank frame open, so this is the client's own "you are
    -- somewhere else now" — the cheap way to drop a stale flag that would otherwise
    -- make the next capture read containers it cannot read. Shared with Gold (which
    -- takes its login snapshot from the same event), so it goes through Collectors'
    -- fan-out: AceEvent binds one handler per (addon, event), and a second direct
    -- RegisterEvent would silently REPLACE Gold's.
    self:AddEventListener("PLAYER_ENTERING_WORLD", "OnInventoryEnteringWorld")
    self:RegisterEvent("BAG_UPDATE_DELAYED", "OnBagUpdate")
    pcall(self.RegisterEvent, self, "BANKFRAME_OPENED", "OnBankOpened")
    pcall(self.RegisterEvent, self, "BANKFRAME_CLOSED", "OnBankClosed")
    -- The MAIN bank container (-1) is refreshed by Blizzard's own BankFrame from this
    -- event, not from BAG_UPDATE — so a change confined to it (dragging an item out of
    -- a bank slot onto the cursor and destroying it) armed no rescan at all, and the
    -- cache kept the destroyed stack until the next bank open. Narrow, because every
    -- other route into or out of the bank passes through a bag and bank bags are
    -- ContainerFrame containers that do fire BAG_UPDATE — which is why this is a late
    -- addition rather than an original listener, and why its loss is tolerable enough
    -- to sit under the same pcall as the two above.
    pcall(self.RegisterEvent, self, "PLAYERBANKSLOTS_CHANGED", "OnBankSlotsChanged")
end

-- Logout flush: rescue ONLY a pending debounced capture. This gate is load-bearing
-- for bank data: bankCache is RAM-only (nil until BANKFRAME_OPENED this session),
-- so an UNCONDITIONAL capture on an idle logout would overwrite a prior
-- bank-inclusive snapshot (includesBank=true) with a bag-only one, dropping the
-- last-known bank counts. When nothing is pending the stored inventory is already
-- current (every bag change arms the debounce; OnBankOpened captures immediately),
-- so gate on `pending` and leave the richer snapshot untouched.
function BBB:FlushInventoryOnLogout()
    claimStateFor(self:GetCharacterKey())
    if state.pending then self:CaptureInventory() end
end

function BBB:OnInventoryEnteringWorld()
    claimStateFor(self:GetCharacterKey())
    state.bankOpen = false
    -- Arm the session's FIRST capture here rather than waiting for a bag event. A
    -- short session that loots nothing fires no BAG_UPDATE_DELAYED at all, so a
    -- character who logged in, checked the auction house and logged out recorded no
    -- inventory for that session — and the logout flush is gated on `pending`, so it
    -- rescued nothing either. Scheduling costs nothing when the read is too early:
    -- the debounce is 30 seconds, and CaptureInventory's own trust gates (zero slots
    -- across every carried container, or a wholesale scrub failure) already make a
    -- read taken before the UI's container cache repopulates a no-op that leaves the
    -- stored capture untouched.
    self:ScheduleInventoryCapture()
end

function BBB:OnBagUpdate()
    claimStateFor(self:GetCharacterKey())
    -- A bag update while the bank is open is a deposit/withdrawal/move, and the cache
    -- has to be current at the INSTANT the frame closes because the containers stop
    -- answering there. It is THROTTLED rather than unconditional (see
    -- rescanBankThrottled): this event coalesces one ACTION, so a bank sort or a
    -- Deposit-All-Reagents fires once per item move, and a full sweep per firing is
    -- the performance cost BANK_RESCAN_THROTTLE exists to bound. The leading edge
    -- keeps a lone deposit immediate, and OnBankClosed flushes anything the window
    -- deferred, so no deferral window can end with a deposit in neither the bags nor
    -- the cached bank.
    if state.bankOpen then rescanBankThrottled(self) end
    self:ScheduleInventoryCapture()
end

-- The main bank container's own change signal. Blizzard's BankFrame refreshes
-- container -1 from this event rather than from BAG_UPDATE, so a change confined to
-- it fires nothing this file was listening for (see the registration for the shape).
--
-- Through the SAME throttle as the bag-driven rescan rather than sweeping directly:
-- this event fires once per affected slot exactly as BAG_UPDATE_DELAYED does, and
-- the arm/flush machinery behind the throttle already handles the deferred case, so
-- riding it costs nothing and adds no second recovery path to reason about.
--
-- AND a capture, beside the rescan. This used to arm none, on the reasoning that
-- nothing in the BAGS had changed and the cache would be folded in by whatever capture
-- came next — and the list of "next captures" it named was wrong on the case that
-- matters. The bank visit's own close arms nothing (OnBankClosed flushes a deferred
-- RESCAN, never a capture); the debounce needs a real bag change; and the logout flush
-- is gated on `pending`, which only a bag change sets. So a change confined to the main
-- bank container refreshed the RAM cache and then died with the session: the stored
-- record kept the destroyed stack, the next session seeded from it, and only the next
-- bank OPEN could correct it. The BANK rows did change, and they are the half that
-- cannot be re-read without a physical visit.
--
-- The cost is one bag pass per bank-slot-change BURST, not per firing: the 30 s
-- debounce collapses a bank sort exactly as it collapses a looting burst
-- (ScheduleInventoryCapture's own `pending` guard), and the capture it eventually runs
-- re-scans the open bank anyway. That is the same cost OnBagUpdate already pays for
-- the same class of event.
function BBB:OnBankSlotsChanged()
    claimStateFor(self:GetCharacterKey())
    if state.bankOpen then rescanBankThrottled(self) end
    self:ScheduleInventoryCapture()
end

function BBB:OnBankOpened()
    claimStateFor(self:GetCharacterKey())
    state.bankOpen = true
    -- A new visit gets a fresh throttle window, a fresh "has the frame stopped
    -- answering" floor and a fresh separation anchor. Those three ARE per-VISIT by
    -- definition: the first asks "has the frame stopped answering since this visit's
    -- last good read", and a count carried from a previous visit (a bag bought or sold
    -- in between) would answer a different question; the last is the anchor for a
    -- window that only exists inside a visit.
    state.bankRescanAt = nil
    state.bankSlotsSeen = nil
    state.bankFirstReadAt = nil
    -- The COMPLETENESS floor is not, and clearing it here was the F1 defect. It asks
    -- "did this read see the whole width", which is a question about the bank rather
    -- than about the visit — so it starts from the width the rows this character
    -- already carries were read at. The RAM cache first (a reading from this session,
    -- which the stored copy at worst equals) and `inventory.bankSlots` off disk
    -- otherwise, which is the case that matters: a player who zones in and walks
    -- straight to the bank has no cache at all, and their visit's first read is the one
    -- the client is least likely to answer in full.
    --
    -- nil where neither exists — a character whose bank has never been read, whose
    -- record predates the field, or one EnsureCharacterEntry is about to reset — and
    -- nil is the old behaviour exactly: no floor, so nothing is marked and nothing is
    -- refused.
    state.bankSlotsSeenMax = (state.bankCache and state.bankCache.slots)
        or storedBankSlots(self)
    -- No sweep here: CaptureInventory refreshes the cache itself, immediately after
    -- its own claim. Doing both swept the whole bank TWICE per open with nothing
    -- between them that could change a container — 1176 reads and two complete cache
    -- builds on a fully-purchased retail bank where 588 and one suffice, spent in the
    -- frames the bank UI is building itself.
    self:CaptureInventory()
end

function BBB:OnBankClosed()
    -- Claim FIRST, like every other handler: this one WRITES state now, so a close
    -- belonging to the character we are no longer standing as must not flush a sweep
    -- into the live character's cache.
    claimStateFor(self:GetCharacterKey())
    -- Flush a rescan the throttle deferred, while the containers may still answer.
    -- BANKFRAME_CLOSED fires TWICE — Blizzard's own BankFrame_OnHide calls
    -- CloseBankFrame, whose server reply dispatches it again — and only the first
    -- dispatch is documented to still read. Ordering the flush BEFORE bankOpen drops
    -- bounds it to once by construction: the second dispatch finds the flag already
    -- false. Safe under either answer to the documented-but-unverified readability
    -- question, via scanBankIntoCache's close-path slots-regression gate.
    if state.bankRescanArmed and state.bankOpen then scanBankIntoCache(self, true) end
    state.bankRescanArmed = false
    state.bankOpen = false
end

function BBB:ScheduleInventoryCapture()
    if state.pending then return end
    state.pending = true
    -- Clear the flag on the table this timer was ARMED for, not on whatever `state`
    -- points at when it fires: claimStateFor replaces the whole table on a character
    -- switch, so the live upvalue let character A's queued timer clear character B's
    -- `pending` — and B's logout flush, which is gated on exactly that flag, then left
    -- B's real bag changes unwritten at VM teardown. (Gold's debounce, same shape.)
    local armed = state
    -- Through BBB.StoredBound as a WINDOW, like BANK_RESCAN_THROTTLE one function
    -- above and the cap in CaptureInventory below: this default is set at file load
    -- and AppData.lua — desktop-written, executed as ordinary addon Lua — loads after
    -- it, so a later assignment survives it.
    -- C_Timer.After coerces a numeric string but raises on
    -- anything else, and `pending` is already true by the time it would, so the raise
    -- leaves the flag latched inside a handler that swallows it: no timer, no capture,
    -- and no way to re-arm the debounce for the rest of the session.
    local delay = BBB.StoredBound(BBB.INVENTORY_DEBOUNCE, 30)
    local scheduled = BBB.ClientAfter(delay, function()
        armed.pending = false
        self:CaptureInventory()
    end)
    -- Gold's debounce, same shape and the same repair: CAPTURE and then unwind, never
    -- unwind alone. `FlushInventoryOnLogout` is gated on this same `pending`, so a
    -- bare clear would delete the logout rescue on a client whose timer namespace
    -- never comes back — and unlike Gold this lane has two other entry points
    -- (OnBankOpened, CaptureInventory's own bank refresh), so the loss would be
    -- partial and therefore harder to notice rather than smaller.
    --
    -- The cost here is higher than Gold's — a bag pass walks every container, where
    -- CaptureGold is one GetMoney read — and it is bearable for a reason specific to
    -- this event: BAG_UPDATE_DELAYED is the CLIENT's own coalesced signal, fired once
    -- after a burst settles rather than per slot, so the burst this debounce collapses
    -- a second time is already collapsed once. (The unbounded burst the throttle
    -- comments above worry about is the BANK rescan, which is a different site and
    -- keeps its own clock.) An unarmable client therefore pays one walk per settled
    -- bag change, and keeps its data.
    if not scheduled then
        armed.pending = false
        self:CaptureInventory()
    end
end

function BBB:CaptureInventory()
    claimStateFor(self:GetCharacterKey())

    -- Refresh the bank cache HERE rather than beside the merge below. The merge sits
    -- after the readability bails AND after the consent gate, so an unreadable bag
    -- pass or an ungranted consent left the bank unscanned for the whole visit —
    -- even though the bank read depends on neither, and OnBankOpened's own sweep (the
    -- one that used to cover for this) is gone as the double-scan it was. Nothing is
    -- collected by moving it up: bankCache is RAM-only module state, and every write
    -- to the record still happens below the gate.
    if state.bankOpen then scanBankIntoCache(self) end

    -- The bag pass runs BEFORE the character upsert, because the upsert is not free:
    -- EnsureCharacterEntry re-stamps capturedAt on every call. Bailing out after it
    -- therefore preserved the stored inventory while re-dating it, which is worse
    -- than either outcome on its own — the desktop reads a FRESH timestamp on a
    -- STALE snapshot and advances its (second-granularity) upload watermark past it,
    -- so a correct capture in the same second is skipped entirely and the stale rows
    -- are what ship. Read first, decide the read is trustworthy, and only then touch
    -- the record. Nothing is collected by the scan itself: it builds locals, and the
    -- consent gate still runs before any write. (CaptureGold takes the same shape.)
    local agg = {}   -- itemId -> {itemId, count, unboundCount, bankCount}
    local order = {} -- insertion order of item ids (stable output)
    local unique = 0
    local capped = false
    -- Read ONCE, through BBB.StoredBound, and used by both the guard below and the
    -- overflow message at the end — the same form BlackMarket.lua reads
    -- BMAH_MAX_LISTINGS with and for the same reason: the `or 3000` default runs at
    -- this file's load, and a later AppData.lua assignment survives it.
    -- `unique >= "3000"` raises on ANY
    -- string, numeric or not, once per bag slot holding an item, inside handlers
    -- (OnBagUpdate's timer, OnBankOpened's safecall) that swallow the raise — the
    -- inventory lane would then produce nothing for the rest of the session while
    -- `/bbb characters` kept rendering the last stored snapshot.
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
    for _, bag in ipairs(bagsToScan()) do
        local slots = Container.numSlots(bag)
        slotsSeen = slotsSeen + slots
        for slot = 1, slots do
            local rawId, rawCount, bound = Container.itemInfo(bag, slot)
            -- A non-numeric field yields nil and the row is skipped rather than
            -- poisoning the export.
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

    -- Readability preconditions — "read nothing" is NOT "there is nothing", and a
    -- capture that persists the difference destroys the stored snapshot silently.
    -- A readable client always reports a 16-slot backpack, so zero slots across
    -- every carried container means the UI's container cache has not been
    -- repopulated (Blizzard documents 0 slots for a bag that has not had its
    -- BAG_UPDATE yet, which the 30 s debounce can land inside after a loading
    -- screen). Likewise, a client that answered for every slot but failed the
    -- numeric check on all of them has changed shape, not emptied the bags.
    -- Either way the previous capture is the better record: keep it — and keep it
    -- UNTOUCHED, which is why both of these return before the upsert below rather
    -- than after it.
    if slotsSeen == 0 then return end
    if kept == 0 and scrubbed > 0 then return end

    local entry = self:EnsureCharacterEntry()
    if not entry then return end

    -- Fold the last-known bank snapshot in. Live containers always win (the sweep at
    -- the top of this function is what makes them win); otherwise, on the first
    -- capture of a session, rebuild the cache from the stored tuple (see
    -- seedBankCacheFromStored — count and bankCount are exact there, only the bank's
    -- unbound share is derived). This one stays here because it needs `entry`.
    if not state.bankCache then seedBankCacheFromStored(entry.inventory) end
    -- Whether the fold below ran out of cap before it ran out of bank. Insertion order
    -- is bags first, then bank, so the tail a cap drops is bank stock — and bank stock
    -- is the half that cannot be re-read without a physical visit.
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
        -- Opportunistically record the item's public id→name for the desktop
        -- price-lookup name index: bag items are cached, so GetItemInfo resolves
        -- synchronously. Consent-neutral (item names are public game data) and
        -- guarded so a raw-repo build without Names.lua still captures inventory.
        -- CALLABILITY, not presence (#308): a truthy non-function passes an `if` and
        -- raises at the call, from inside the `items` build — above the write below —
        -- so it costs the whole snapshot inside a pcall that swallows it.
        if type(self.RecordItemName) == "function" then self:RecordItemName(itemId) end
    end

    entry.inventory = {
        -- Derived from the cache's PRESENCE, from whether that cache is itself a whole
        -- bank reading, and from whether the fold completed — not from presence alone.
        -- Exactly one question: do these `items` COVER the bank? A false answer does NOT
        -- mean no row carries bank stock, and no reader may infer the flag from the rows
        -- or the rows from the flag: a bank id that shares a row with bag stock, or that
        -- lands under the cap, folds in with its bankCount cell exact while the tail
        -- behind it is missing and the claim is withheld. Understating is the fail-closed
        -- direction and the only one of the three available answers this format can make
        -- honestly — "bags plus part of the bank" would need a wire field the tuple has
        -- no room for. A snapshot whose bank tail was cut off by
        -- INVENTORY_MAX_ITEMS is not a bank-inclusive observation, and claiming it was
        -- made the loss STICKY rather than one capture short: the next session has no
        -- live bank read, so seedBankCacheFromStored rebuilds the cache from these
        -- stored rows — and the dropped ids have no row to seed from, so they are absent
        -- from the cache too and every capture from then on re-wrote the same truncated
        -- set under a claim of completeness, with nothing downstream able to tell.
        -- Refusing the claim is what breaks that loop, and the refusal has to survive
        -- the rebuild or it breaks nothing. `partial` is what carries it across the
        -- session boundary: seedBankCacheFromStored still seeds whatever bank rows the
        -- cap let through — dropping them threw away the only copy of that reading and
        -- made every later capture bags-only, a bigger loss than the false claim — but
        -- it marks the cache it built that way, because the ids the cap dropped have no
        -- row to seed from and so are missing from it. The fold over such a cache then
        -- COMPLETES, leaving bankTruncated false, which is exactly how the claim would
        -- come back on the next login over a bank set nothing had re-read; the
        -- `not state.bankCache.partial` term below is the one thing refusing it. So a
        -- truncated snapshot carries its surviving bank stock forward while staying
        -- honestly not-bank-inclusive, and only a physical bank visit clears the mark —
        -- a live container read at the visit's full width is the one complete bank
        -- observation this addon can make. A live read that saw LESS than the visit's
        -- widest sets `partial` itself (scanBankIntoCache), so the flag now carries two
        -- readings of one fact — "these rows do not cover the bank" — and the term
        -- below refuses the claim for both without needing to tell them apart.
        --
        -- That trade is deliberate — a truncated bank set republished for ever as
        -- authoritative is worse than one the reader can see is not the whole bank, and
        -- CMD_INVENTORY_CAPPED below still names the truncation to the player. The
        -- individual rows are unaffected either way: their bankCount cells stay exact
        -- for whatever bank stock did fit.
        includesBank = state.bankCache ~= nil and not state.bankCache.partial
            and not bankTruncated,
        -- WHEN the bank half of these rows was read from live containers, which is a
        -- different instant from the `at` below and can be arbitrarily older than it.
        -- includesBank says the rows COVER the bank; it says nothing about WHEN, and
        -- without this nothing did: bankCache survives a session boundary through
        -- seedBankCacheFromStored, so a character who visited the bank once and never
        -- again re-published that same stock for ever under a bag-read stamp seconds
        -- old. The counts are usually right — a character's own bank cannot change
        -- unobserved — but the claim of CURRENCY was fabricated, and the documented
        -- one-way degradation of the reconstructed unbound share compounds with an age
        -- no reader could see.
        --
        -- CROSSES THE WIRE, and has since helper 1.7.0: sent as
        -- `inventory.bankObservedAt` (desktop protocol.rs InventoryCapture), which is
        -- what lets a reader say "bags as of today, bank as of three weeks ago"
        -- instead of implying both. It was local through 1.6.0, alongside `at` — which
        -- is what the superseded "LOCAL and additive, exactly like `at`" here used to
        -- say, and `at` has not been local since 1.6.0 either. Changing this field's
        -- meaning is therefore a WIRE change and takes the service-first ordering
        -- (never helper-first: the accepting schema is `.strict()`, so an undeclared
        -- field is a 400 that abandons the whole chunk).
        --
        -- Absent when no bank has ever been read for this character, and absent on a
        -- snapshot seeded from one written before the field existed — both of which
        -- read as "unstamped" rather than as a date.
        bankAt = state.bankCache and state.bankCache.at or nil,
        -- HOW WIDE the bank read behind these rows was, in container slots.
        --
        -- STILL LOCAL, and now the only local field in this table — the two stamps
        -- either side of it both cross today (`bankAt` since helper 1.7.0, `at` since
        -- 1.6.0), so "local like its neighbours", which is what this comment used to
        -- say, is no longer a reason for anything. The reason it is local is its
        -- reader: this value exists for OnBankOpened's floor, an in-game decision
        -- about the NEXT bank visit, and the service has no question it answers. The
        -- helper reads the keys it wants by name, so an unread key is inert rather
        -- than an error — which is why leaving it here costs nothing, not a claim that
        -- everything beside it is inert too.
        --
        -- Written for OnBankOpened's floor: `bankSlotsSeenMax` is what decides whether
        -- the next visit's FIRST read saw the whole bank, and every other copy of that
        -- fact dies at logout (bankCache is RAM-only) or at frame-open (the per-visit
        -- counters). Without it the guard is structurally blind to the narrowest read a
        -- player can produce. Absent when no bank has ever been read for this
        -- character, which reads as "unmeasured" rather than as a bank of zero slots.
        --
        -- A SECOND reader seeds its own floor from it: Locations.lua `storedBankWidth`,
        -- for the location bank block. That is sound only while this is the slot total
        -- over exactly Containers.bankContainersToScan, the set both files walk. A
        -- change that widens this count (folding in the reagent bank or a warband tab,
        -- say) must move that reader with it, or the location floor sits above every
        -- real read: each visit's first read is refused for a separation and every read
        -- after it is marked partial.
        bankSlots = state.bankCache and state.bankCache.slots or nil,
        items = items,
        -- WHEN these rows were read, the way the auctions block beside them carries
        -- its own `at` (OwnedAuctions.lua) and for the same reason. The record's
        -- capturedAt is re-stamped by EnsureCharacterEntry on EVERY call, and Gold
        -- reaches it on a debounce after every PLAYER_MONEY — so a snapshot this
        -- function deliberately declined to refresh (the two readability bails above,
        -- which return before the upsert precisely so the stored rows are not
        -- re-dated) is re-dated anyway from the other lane, and the payload's single
        -- clock is then honest about gold while silently lying about the bags.
        --
        -- CROSSES THE WIRE, and has since helper 1.6.0: sent as
        -- `inventory.observedAt` (desktop protocol.rs InventoryCapture), stored
        -- per-lane and rendered on the site. The superseded "local and additive … no
        -- schema bump" text here predates that, so read the ordering rule off this
        -- line instead: moving what this value means is a wire change, service first,
        -- never helper-first.
        --
        -- Omitted rather than zeroed when the client publishes no clock, the rule the
        -- character envelope and the auctions block both follow: a 0 would be a lie
        -- the reader cannot detect, while a missing field reads as "unstamped".
        at = self:ServerNow(),
    }

    if capped and not state.overflowWarned then
        state.overflowWarned = true
        -- NAME THE CONSEQUENCE, not just the loss. The old sentence told the player a
        -- number and that something was gone, and nothing else: not what was dropped,
        -- not that the cap is a SavedVariables-size guard rather than a fault, and not
        -- that their account is fine. The order is insertion order — bags first, then
        -- bank — so what a cap drops is the tail of this character's stock, which is
        -- the one fact that makes the number actionable.
        self:Print(BBB.FormatLabel("CMD_INVENTORY_CAPPED",
            "inventory capped at %d unique items — the rest of this character's stock"
            .. " was not recorded.", maxItems))
    end
end
