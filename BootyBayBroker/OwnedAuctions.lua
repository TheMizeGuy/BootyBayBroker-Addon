-- OwnedAuctions.lua — captures the character's own auction listings.
--
-- Two runtime-selected paths:
--   modern:  C_AuctionHouse.QueryOwnedAuctions -> OWNED_AUCTIONS_UPDATED ->
--            C_AuctionHouse.GetOwnedAuctions()
--   legacy:  GetOwnerAuctionItems() -> AUCTION_OWNED_LIST_UPDATE ->
--            GetNumAuctionItems("owner") / GetAuctionItemInfo("owner", i)
-- ONE predicate (useLegacyOwnedApi) chooses between them, and both the query and
-- the completion-event registration are keyed off it, so the two can never
-- disagree. This dispatch covers the OWNED-auction list only. The browse/scan API
-- is a separate question with a different answer: Scanner.lua speaks the legacy
-- QueryAuctionItems path on every Classic flavor it runs on, TBC Anniversary
-- included, and does not run on retail at all.
-- Each capture replaces entry.auctions wholesale. Every entry is the 6-tuple
-- {itemId, quantity, buyoutCopper, bidCopper, timeLeftBand 1..4, status 0|1};
-- a modern row's time left (its seconds, else its 0..3 AuctionHouseTimeLeftBand) is
-- normalized to 1..4 HERE, in OwnedAuctionTimeLeftBand, so the wire carries a single
-- band scale. Alongside the rows the block carries NAMED, optional observation
-- metadata (at / listingsTotal / truncated / unattributable). They are not an
-- on-disk schema change and do not bump BBB.SV_SCHEMA, which is the only half of
-- the superseded claim here that survived:
-- the rest of it said the desktop "reads `api` and `entries` by name and nothing
-- else", and three of these four have crossed since helper 1.6.0 — `at` as
-- `auctions.observedAt`, `listingsTotal` and `truncated` under their own names
-- (desktop protocol.rs `AuctionCapture`). Only `unattributable` is still read by
-- nothing off this machine. An editor who trusted the old sentence would change one
-- of these believing it has no wire impact; the ordering it actually takes is
-- service-first, because the accepting schema is `.strict()` and an undeclared field
-- is a 400 that abandons the whole chunk rather than a harmless extra.
-- Each stored capture also feeds the public item-name index (see recordEntryNames),
-- which is consent-neutral and separate from this collector's own gate.

local ADDON_NAME, BBB = ...

BBB.OWNED_AUCTIONS_MAX = BBB.OWNED_AUCTIONS_MAX or 500

-- Seconds a completed owner-list capture suppresses further re-reads. See
-- coalesce() below for why this one leads rather than trails.
BBB.OWNED_AUCTIONS_DEBOUNCE = BBB.OWNED_AUCTIONS_DEBOUNCE or 2

-- How many "results still assembling" reads one auction-house visit may refuse
-- before the reader reads anyway. BOTH arms use it, because both have the same
-- shape of hazard: a signal that says "not yet" forever would otherwise take the
-- whole lane down silently, which is a worse failure than one early capture.
--   modern: ownedResultsReady() answering false (a readiness PREDICATE the client
--           may never satisfy)
--   legacy: hasAllInfo answering false on some row (an ITEM the client may never
--           resolve) — see readLegacy, which had no bound at all
-- It is NOT the paging budget. Asking the client for the next page is a different
-- question with a different answer (see OnOwnedAuctionsModernUpdate), and one
-- counter answering both capped an assembling ledger at the first page plus this
-- many.
BBB.OWNED_AUCTIONS_PENDING_SKIP_MAX = BBB.OWNED_AUCTIONS_PENDING_SKIP_MAX or 3

local function clampBand(v)
    v = tonumber(v) or 1
    -- A nil / out-of-range band becomes 1 = "Short (<30 min)". The wire has no
    -- "unknown" encoding (AuctionEntryTuple[5] is 1..4), so the alternatives are a
    -- fabricated band or dropping an auction the player really has — and dropping a
    -- real listing is the worse error for a data feed. The row is kept; the fallback
    -- is the fabrication, and it is deliberate.
    --
    -- 1 is therefore also the value this file uses for "this row HAS no band": both
    -- readers pin a SOLD row to it (see readLegacy and readModern), so the two agree
    -- and the desktop's 1..4 filter keeps the row.
    if v < 1 then return 1 elseif v > 4 then return 4 else return v end
end

-- AuctionEntryTuple[6] is 0 | 1 (Active | Sold). Enum.AuctionStatus is {0,1} on
-- retail and Classic's saleStatus is documented 0/1, so this is latent — but the
-- desktop drops any row outside that range, silently, and the clamp two cells over
-- exists for exactly the same reason.
local function clampStatus(v)
    return (tonumber(v) == 1) and 1 or 0
end

-- A row COUNT the client answered with, held to the shape its uses require before any
-- of them run: a finite, non-negative integer. nil for anything else, which readLegacy
-- reads as "the client did not answer" (see the refusal there for why that is the same
-- observation rather than a stricter one).
--
-- The four clauses are each load-bearing and each rejects a different shape, in the
-- idiom Inventory.lua's storedCount and BlackMarket's row reader already use:
-- `not n` catches a string or any other answer tonumber cannot coerce; `n ~= n`
-- catches a NaN, which is TRUTHY and defeats every comparison it is fed to; `n < 0`
-- catches a negative, which collapses a walk bound to nothing; `n >= math.huge`
-- catches an infinity; and integrality catches a fraction, which walks a prefix.
local function ownedCount(value)
    local n = tonumber(value)
    if not n or n ~= n or n < 0 or n >= math.huge or n ~= math.floor(n) then return nil end
    return n
end

-- AuctionEntryTuple[3]/[4] are Copper cells (non-negative safe integers; 0 = no bid).
-- An unreadable or absent answer degrades to 0 exactly as the bare `or 0` these cells
-- carried always meant to — but that fallback never fired for a NON-FINITE answer,
-- because NaN and the infinities are truthy: a decode drift could store one verbatim,
-- where it serializes into SavedVariables as bare `nan`, reads back nil on reload, and
-- the desktop's exact-length tuple parser silently drops the row — while -inf raises
-- while the file loads, costing every table in it (Inventory.lua's stored-cell block
-- above `storedItemId` measured both shapes). The clauses are ownedCount's idiom; only
-- the fallback differs, because 0 is
-- a REAL wire value here ("nobody has bid") rather than a missing observation — the
-- same keep-the-row degrade the band and status clamps make.
local function ownedCopper(value)
    local n = tonumber(value)
    if not n or n ~= n or n < 0 or n >= math.huge then return 0 end
    if n >= 2 ^ 53 or n ~= math.floor(n) then return 0 end
    return n
end

-- Which owned-auction API this REALM uses (useLegacyOwnedApi, below). Symbol
-- presence cannot answer that, and the evidence moves between builds: the generated
-- documentation lists C_AuctionHouse on every Classic branch, yet the in-game
-- KethoDoc dumps show ZERO C_AuctionHouse members exported at runtime on Classic Era
-- 1.15.9.69109 and Anniversary 2.5.6.68575, against 85 on MoP Classic and live, where
-- MoP 5.5.4 runs the modern house. Even the modern UI's own manifest disagrees with
-- itself across builds (Blizzard_AuctionHouseUI_Classic.toc reads `cata, mists` on
-- the Era 69722, Anniversary 69795 and Titan 69874 exports and `tbc, wrath, cata,
-- mists` on MoP 69934). A presence test therefore answers a different question on
-- every build — and where it once selected "modern" on a realm running the legacy
-- house, the modern query was never serviced, its completion event never came, and
-- entry.auctions stayed nil with nothing reporting a failure.
--
-- IsUsingLegacyAuctionClient is Blizzard's own discriminator — their UIParent uses
-- it to decide whether to load Blizzard_AuctionUI or Blizzard_AuctionHouseUI — so
-- it answers the actual question on every build. pcall'd because a client may
-- publish the name without a working implementation.
--
-- One member read for the modern auction namespace, type-tested before it indexes.
-- `_G.C_AuctionHouse and C_AuctionHouse.X` short-circuits on nil and false alone, so
-- every other value a co-resident addon left there reached the index and raised —
-- and the raise landed in different places at each of the six sites that wrote it:
-- inside protectedRead's pcall at three, inside OnEnable ahead of the Black Market
-- wiring at one. Six spellings of one rule is how the two that were NOT contained
-- came to exist, so there is one spelling now.
local function auctionHouseMember(member)
    local ns = _G.C_AuctionHouse
    if type(ns) ~= "table" then return nil end
    local value = ns[member]
    if type(value) ~= "function" then return nil end
    return value
end

-- The bands' published edges (under 30 min, 30 min – 2 h, 2 – 12 h, over 12 h), for
-- a client that states seconds but publishes no GetTimeLeftBandInfo. AHSearch.lua's
-- commodity rows fall back to the same three.
local OWNED_BAND_EDGES_SECONDS = { 30 * 60, 2 * 60 * 60, 12 * 60 * 60 }

-- The time-left band, 1..4, of ONE modern `OwnedAuctionInfo`, or nil where the row
-- states none. Read by both modern owned readers — this collector's and the
-- cancel-scan lane's (AHCancel.lua), whose snapshot pane 1 and the cancel scan
-- render — so the two cannot disagree about one listing.
--
-- OwnedAuctionInfo declares both `timeLeftSeconds` and the `timeLeft` band Nilable,
-- and Blizzard's own owned-list column (`AuctionHouseTableCellTimeLeftMixin:
-- GetTimeLeftSeconds`, wow-ui-source `forever` and `live`) reads the seconds FIRST
-- and the band only as a fallback; this follows the same order. Reading the band
-- alone put every listing on the owner's WoW Forever beta client at the no-band
-- value, which pane 1 rendered as "under 30 min" and "expiring" on every row (owner
-- report 2026-09-25; that client's SavedVariables held six active listings across
-- two captures, all at band 1).
--
-- The seconds are placed by the client's own band edges where
-- `C_AuctionHouse.GetTimeLeftBandInfo` answers (a client's bands need not be
-- Retail's), and by `OWNED_BAND_EDGES_SECONDS` otherwise. A SOLD row answers nil
-- whatever it states: its seconds are the countdown to the mail that carries the
-- money, and any band it carries is not a listing's time left either — the same
-- reason the legacy reader never asks a sold row for a band. A band here would make
-- pane 1 call a sold listing "expiring".
function BBB.OwnedAuctionTimeLeftBand(info)
    if type(info) ~= "table" then return nil end
    if tonumber(info.status) == 1 then return nil end
    local seconds = tonumber(info.timeLeftSeconds)
    if seconds ~= nil and seconds == seconds and seconds >= 0 and seconds < math.huge then
        local edges = auctionHouseMember("GetTimeLeftBandInfo")
        if edges ~= nil then
            for band = 0, 3 do
                local ok, low, high = pcall(edges, band)
                low, high = tonumber(low), tonumber(high)
                if ok and low and high and seconds >= low and seconds <= high then
                    return band + 1
                end
            end
        end
        for index, edge in ipairs(OWNED_BAND_EDGES_SECONDS) do
            if seconds < edge then return index end
        end
        return #OWNED_BAND_EDGES_SECONDS + 1
    end
    -- Enum.AuctionHouseTimeLeftBand is 0..3; the wire's scale is 1..4.
    local band = tonumber(info.timeLeft)
    if band == nil or band ~= math.floor(band) or band < 0 or band > 3 then return nil end
    return band + 1
end

-- The STACK TOTAL of ONE modern `OwnedAuctionInfo` holding `quantity` units: every
-- reader of the modern owned list takes it — this collector's (AuctionEntryTuple[3],
-- "TOTAL for the stack, not per-unit" on the wire), the cancel-scan lane's
-- (AHCancel.lua) and the Dashboard's — so none of them can read one listing two ways.
--
-- ON THE MODERN HOUSE `buyoutAmount` IS A UNIT PRICE. A commodity listing states the
-- price of ONE unit: the owner's WoW Forever client listed ten and four of item 3240
-- at the same 441 (bbb-f5.lua, 2026-09-29), which no stack total can be. An item
-- listing holds one unit — Blizzard's item sell frame posts a quantity as that many
-- auctions (`AUCTION_MULTISELL_START(numRepetitions)`), each at the per-item price
-- (`AuctionHouseItemSellFrameMixin:GetTotalPrice` is `GetQuantity() * buyoutPrice`)
-- — so its figure is its unit price and its total at once. Read as a total, the site
-- was told a ten-stack at 441 a unit asked 441 in all. So the total is the unit price
-- times the quantity on every modern listing, with no client read that could answer
-- differently between two reads of the same auction.
--
-- A money cell by `ownedCopper`'s rule: a unit price or a total that is not a safe
-- non-negative integer degrades to 0, the cell's keep-the-row value.
function BBB.OwnedAuctionStackTotal(info, quantity)
    if type(info) ~= "table" then return 0 end
    local count = ownedCount(quantity)
    if not count then return 0 end
    return ownedCopper(ownedCopper(info.buyoutAmount) * count)
end

-- The hour where the Long band ends and Very Long begins, which is what the time-left
-- words for bands 3 and 4 name ("2 – 12 h", "over 12 h"). It is not the same on
-- every flavor: Classic Era lists auctions for 2/8/24 h and its Long band ends at 8 h
-- ("Between 2hrs and 8 hrs", "Greater than 8 hrs"), while TBC, Mists and the modern
-- house list for 12/24/48 h and end it at 12. Words fixed at 12 told a Classic Era
-- player with 10 h left "over 12 h".
--
-- Asked of the client, the way the modern reader places seconds: on the modern house
-- `C_AuctionHouse.GetTimeLeftBandInfo(Long)`'s upper edge, the same edges
-- OwnedAuctionTimeLeftBand places a listing by, else that function's own 12 h
-- fallback. On the legacy house the band comes from `GetAuctionItemTimeLeft` and the
-- client's own `AUCTION_TIME_LEFT4_DETAIL` says where it starts; that string carries
-- exactly one number in every locale ("Mehr als 8 Stunden", "大于8小时"). Classic
-- Era's client publishes `C_AuctionHouse` as well, so the generation picks the
-- source rather than the namespace's presence.
function BBB.AuctionLongBandEdgeHours()
    local fallback = OWNED_BAND_EDGES_SECONDS[3] / 3600
    local generation = nil
    if type(BBB.AuctionGeneration) == "function" then
        local ok, answer = pcall(BBB.AuctionGeneration, BBB)
        if ok then generation = answer end
    end
    if generation == "modern" then
        local edges = auctionHouseMember("GetTimeLeftBandInfo")
        if edges ~= nil then
            -- Enum.AuctionHouseTimeLeftBand.Long is 2.
            local ok, _, high = pcall(edges, 2)
            high = ok and tonumber(high) or nil
            if high and high > 2 * 60 * 60 and high < math.huge then
                return math.floor(high / 3600 + 0.5)
            end
        end
        return fallback
    end
    local detail = _G.AUCTION_TIME_LEFT4_DETAIL
    if type(detail) == "string" then
        local hours = tonumber(detail:match("%d+"))
        if hours and hours > 2 and hours <= 48 then return hours end
    end
    return fallback
end

local function useLegacyOwnedApi()
    local probe = _G.IsUsingLegacyAuctionClient
    if type(probe) == "function" then
        local ok, isLegacy = pcall(probe)
        if ok then return isLegacy and true or false end
    end
    -- No predicate. Retail removed the entire legacy auction API in 8.3.0, so it is
    -- modern by construction; anywhere else, a client that still exports the legacy
    -- owner-list call is a legacy-auction-house client.
    if BBB.IS_RETAIL then return false end
    return _G.GetOwnerAuctionItems ~= nil
end

-- Blizzard's own auction frame, per auction-house generation. The owner-list
-- getters answer only while it is up, so the frame IS the readability signal for
-- them. AUCTION_HOUSE_CLOSED would be the direct signal, but Scanner registers it
-- with a bare RegisterEvent and AceEvent binds one handler per (addon, event) —
-- taking that slot here would silently replace the scanner's crawl teardown.
-- InitOwnedAuctions does take it on the clients that ship no scanner, but only to
-- reset the coalescer: the frame probe stays the readability answer everywhere,
-- because it is the one signal every flavor has.
local AUCTION_FRAMES = { "AuctionHouseFrame", "AuctionFrame" }

-- true = open, false = closed, nil = this client publishes no frame we recognise,
-- so the question cannot be answered. Callers must treat nil as "cannot tell" and
-- never as "closed".
local function auctionHouseVisible()
    for _, name in ipairs(AUCTION_FRAMES) do
        local frame = _G[name]
        if type(frame) == "table" and type(frame.IsShown) == "function" then
            local ok, shown = pcall(frame.IsShown, frame)
            if ok then return shown and true or false end
        end
    end
    return nil
end

-- ── Burst coalescing ────────────────────────────────────────────────────────
-- OWNED_AUCTIONS_UPDATED (retail) and AUCTION_OWNED_LIST_UPDATE (Classic) re-fire
-- on every post, cancel, buyout and expiry while the auction house is open, and
-- each one is a full N-row re-read: N GetAuctionItemInfo calls, N link strings, N
-- pattern captures, N tables. A bulk poster with 200 live auctions posting a
-- 20-stack batch pays that twenty times in a few seconds and discards every result
-- but the last — during the exact seconds the player is interacting with the frame.
--
-- Gold and Inventory coalesce with a trailing debounce, which works because their
-- source is readable at any time. The owner list is readable only while the frame
-- is open, so this one runs the capture on the LEADING edge (where the data is
-- guaranteed readable) and suppresses the rest of the burst. If events were
-- dropped, ONE trailing re-read picks up the final state.
--
-- Either read can land with the frame already shut and the owner list dropped, and
-- StoreOwnedAuctions refuses an EMPTY capture in that state on BOTH edges — a
-- zero-row read against a shut frame is indistinguishable from "the client dropped
-- the list", and storing it erases a live ledger. That guard used to ask about the
-- trailing edge alone, on the reasoning that the leading capture had always just
-- recorded a real observation for the visit; it had not, because the trailing timer
-- reopens the window every OWNED_AUCTIONS_DEBOUNCE seconds and the FIRST event after
-- that is another leading read.
local suppressing = false
local droppedDuringWindow = false
-- Two kinds of caller reach coalesce(): the two READERS, which walk the owner list and
-- store it, and requeryOwnedAuctions, which only asks the server and stores nothing.
-- The window used to close over whichever one opened it, so the weaker caller could win
-- both edges. These two locals are what tells them apart within one window —
-- `windowCaptured` is whether a reader has run on this window at all, `pendingRead` the
-- strongest callback dropped into it. Both are window-scoped, like `suppressing`.
local windowCaptured = false
local pendingRead = nil
-- Bumped on every reset, and captured by each trailing timer. C_Timer.After cannot
-- be cancelled, so a fast close -> reopen leaves the previous visit's timer queued;
-- firing it unconditionally cleared the NEW visit's flag a fraction of the way into
-- its window and consumed its dropped-event marker, so the burst protection this
-- module exists to provide degraded to nothing under repeated open/close. Scanner
-- solved the same problem the same way and its comment names the rule: a stale timer
-- does not own the current chain and must return without touching the shared flags.
local coalesceGeneration = 0
-- Owner-list events skipped this visit because the client said its result set was
-- still assembling. Visit-scoped, like the suppression window itself. It bounds the
-- READINESS gate alone: the page request that drives assembly forward is not on this
-- budget (see OnOwnedAuctionsModernUpdate).
local pendingSkips = 0
-- The legacy arm's twin: reads refused this visit because some row's hasAllInfo said
-- the client had not finished resolving it. Separate from pendingSkips rather than
-- shared with it — the two arms are mutually exclusive per client, but one counter
-- for two questions is exactly the trap the paging budget fell into, and a shared
-- one would also make either arm's bound depend on which reader ran.
local incompleteSkips = 0
-- One report per session for a read that threw, on the same budget Collectors uses
-- for a listener fault: a client that throws on one row throws on every re-read, and
-- a message per event would be the spam the budget exists to prevent.
local readFaultReported = false

-- Everything above that means "we are mid-visit". The window and BOTH skip budgets
-- are scoped to ONE auction-house visit, so they are cleared together.
local function resetCoalescer()
    suppressing = false
    droppedDuringWindow = false
    windowCaptured = false
    pendingRead = nil
    pendingSkips = 0
    incompleteSkips = 0
    coalesceGeneration = coalesceGeneration + 1
end

-- Run a read without letting a throw escape or latch the window. AceEvent's safecall
-- catches the throw at the dispatch boundary, so the old code lost the flag silently:
-- `suppressing` was set BEFORE the read and the clearing timer armed AFTER it, so one
-- throwing row cost the rest of the visit — every later event took the "already
-- suppressing" branch and nothing was ever captured. That a client can throw
-- mid-traversal is not hypothetical; Scanner.lua guards the browse list for it.
local function protectedRead(self, read, trailing)
    local ok, err = pcall(read, self, trailing)
    if not ok and not readFaultReported then
        readFaultReported = true
        -- `self`, not the BBB upvalue — the rule this file states twenty-four lines
        -- below and this call site did not keep: they are the same table only because
        -- Core registers BBB itself as the AceAddon object, and the day that changes
        -- the two halves of one visit would write into different databases. The
        -- parameter was already here and was being ignored for the print alone.
        --
        -- And a NEXT ACTION. `tostring(err)` on a Lua runtime error yields
        -- "Interface\AddOns\BootyBayBroker\OwnedAuctions.lua:403: attempt to …",
        -- which is honest and useless: once per session is acceptable noise, but the
        -- message named nothing the player could do with it. One shared clause, so
        -- the four fault prints in this addon read as one voice — the fourth is
        -- Bridge.lua's, which the count missed when the clause was added.
        self:Print(BBB.FormatLabel("CMD_FAULT_OWNER_READ",
            "owner list read failed (reported once): %s", tostring(err))
            .. BBB.LocaleLabel("CMD_FAULT_REPORT",
                " — please report it at bootybaybroker.com."))
    end
    return ok
end

-- `capturing` says whether `read` is one of the two readers rather than the re-query.
local function coalesce(self, read, capturing)
    if suppressing then
        -- A window the re-query opened has read NOTHING, so it has no leading edge in
        -- the sense the header above describes, and folding the first completion event
        -- into it as a burst duplicate discards the only callback that stores anything.
        -- Promote that event to be the leading edge instead. The owner list is readable
        -- only while the frame is open and resetCoalescer strands the trailing timer, so
        -- deferring it lost the capture outright whenever the player closed the auction
        -- house inside the window — leaving the visit's opening ledger on the record,
        -- under `truncated = false`, with the posts that opened the window missing from
        -- it. That made the post/cancel registrations WORSE than not having them, since
        -- without them the completion event would have opened the window itself and read
        -- at once.
        if capturing and not windowCaptured then
            windowCaptured = true
            protectedRead(self, read, false)
            return
        end
        droppedDuringWindow = true
        -- RANK the pending action rather than replaying the opener: a read supersedes a
        -- queued re-query. Otherwise a window opened by a post spent both its edges on
        -- queries while the completion event that landed between them was dropped.
        if capturing then pendingRead = read end
        return
    end
    suppressing = true
    droppedDuringWindow = false
    windowCaptured = capturing and true or false
    pendingRead = nil
    local generation = coalesceGeneration
    protectedRead(self, read, false)
    -- The SHIPPED window, not 0. This is the coalescing window itself, so an
    -- unreadable value does not shorten it — it removes the debounce entirely and
    -- every burst event re-walks the whole owner list on the frame it arrives
    -- (measured: 6 full re-reads where the shipped default takes 1). An explicit 0
    -- still means "no debounce", which is what the tests and the escape hatch ask
    -- for; only the unreadable case moves. The value is reachable at runtime — the
    -- addon registers with AceAddon and AppData.lua loads after this file — so this
    -- is the only place that can decide what unreadable means.
    local delay = BBB.StoredBound(BBB.OWNED_AUCTIONS_DEBOUNCE, 2)
    if delay <= 0 then
        suppressing = false
        return
    end
    local scheduled = BBB.ClientAfter(delay, function()
        -- A stale timer owns none of this: its visit ended at a reset.
        if generation ~= coalesceGeneration then return end
        suppressing = false
        if droppedDuringWindow then
            droppedDuringWindow = false
            local trailingRead = pendingRead or read
            pendingRead = nil
            -- `self`, not the BBB upvalue: they are the same table only because Core
            -- registers BBB itself as the AceAddon object, and the day that changes
            -- the two halves of one visit would write into different databases.
            protectedRead(self, trailingRead, true)
        end
    end)
    -- The window closes with the timer that would have closed it. `suppressing` is
    -- this lane's only exit from the coalescing window — nothing else clears it
    -- inside a visit — so an unarmed timer left it latched and every later
    -- completion event of the visit was dropped rather than coalesced, with the
    -- trailing re-read that would have caught them never running. The zero-delay
    -- branch a few lines up already states the rule for the other way of having no
    -- timer: no timer, no window.
    if not scheduled then suppressing = false end
end

function BBB:InitOwnedAuctions()
    -- The suppression window is scoped to one auction-house visit, and a fresh Init
    -- is not inside one. Normally the trailing timer clears it, but that timer is the
    -- only thing that does — so if an :Enable() lands between a dropped event and its
    -- trailing read, the window is still standing and the first owner-list event of
    -- the next visit is swallowed as though it were part of a burst that ended before
    -- the addon was re-enabled. Same rule as Inventory's bankOpen: state that means
    -- "we are mid-something" cannot survive an init that proves we are not.
    resetCoalescer()
    -- Priority 10 — behind the scanner, which registers at the default 0. Core wires
    -- this collector FIRST, and with registration order as dispatch order the owner
    -- query went out before Scanner reached CanSendAuctionQuery on every auction
    -- house visit. The scanner is the throttle-sensitive, time-critical consumer (a
    -- missed first slot costs it a full retry interval per visit, forever); the
    -- owner list is neither. The ordering is contractual now, not incidental.
    self:AddEventListener("AUCTION_HOUSE_SHOW", "OnOwnedAuctionsShow", 10)
    -- Register the completion event of the CHOSEN path only, keyed off the same
    -- predicate the query uses. Retail removed AUCTION_OWNED_LIST_UPDATE with the
    -- rest of the legacy auction API in 8.3.0, and RegisterEvent on an event the
    -- client does not know raises — inside OnEnable, ahead of the Black Market
    -- wiring, so an unconditional registration cost the player a Lua error on every
    -- login AND silently took BMAH collection down with it. Registering only one
    -- also means a live completion event can never arrive for the path we did not
    -- choose, so no handler ever has to decide whether to discard one.
    -- WHICH owner-list API this client actually took, as reportable addon state.
    -- Both guards above are individually defensible — registering an unknown event
    -- RAISES, inside OnEnable and ahead of the Black Market wiring — but between them
    -- they have a silent dead end: a client whose own predicate answers "legacy"
    -- while GetOwnerAuctionItems is absent registers NO completion event, queries
    -- nothing on every visit, and renders `auctions —` exactly as a character with no
    -- listings does. Nothing anywhere said so.
    --
    -- THREE states, not two. "none" means this function RAN and found no API, which
    -- is the reportable one; nil means it never ran at all (no consent, or a harness
    -- that loads the file without booting Core), and a surface must not report that
    -- as a client defect. Reset first, so a re-init on a client that lost the API
    -- cannot keep a stale claim.
    self._ownedApi = "none"
    if useLegacyOwnedApi() then
        if _G.GetOwnerAuctionItems then
            self._ownedApi = "legacy"
            self:RegisterEvent("AUCTION_OWNED_LIST_UPDATE", "OnOwnedAuctionsLegacyUpdate")
        end
    -- Through the shared member read, which type-tests the namespace before it
    -- indexes. A raise here lands inside OnEnable, ahead of the Black Market wiring —
    -- the ordering hazard the comment above spends a paragraph on.
    elseif auctionHouseMember("QueryOwnedAuctions") then
        self._ownedApi = "modern"
        self:RegisterEvent("OWNED_AUCTIONS_UPDATED", "OnOwnedAuctionsModernUpdate")
        -- AUCTION_HOUSE_CLOSED is the direct end-of-visit signal, and the reason
        -- AUCTION_FRAMES exists (above) is that Scanner already owns the slot. That
        -- reason does not hold everywhere: Scanner.lua is excluded from the Mainline
        -- TOC ("Retail is never crowdsourced"), so on Retail the slot is free and the
        -- window can be closed deterministically instead of inferred from a
        -- load-on-demand Blizzard frame. Probe for the scanner's OWN handler rather
        -- than the flavor: every addon file is loaded long before OnEnable wires the
        -- collectors, so its absence is proof the scanner did not ship on this
        -- client, and the guard stays correct if that ever changes. AddEventListener
        -- rather than a bare RegisterEvent because it re-asserts through an
        -- AceAddon :Disable() -> :Enable() cycle (see Collectors.lua).
        if not self.OnAuctionHouseClosed then
            self:AddEventListener("AUCTION_HOUSE_CLOSED", "OnOwnedAuctionsClosed")
        end
        -- The client's OWN post and cancel signals, as a second way for a visit's
        -- changes to reach the ledger (F3). The query goes out once per visit, at
        -- AUCTION_HOUSE_SHOW, and everything after it rests on the completion event
        -- re-firing — which this file asserts as fact in the coalescing header above
        -- and which nothing in this repo verifies. If the assertion holds, these
        -- registrations are inert in effect: the re-query folds into the window the
        -- completion event has already opened, so it costs one extra client call per
        -- burst and moves nothing. If it does not, they are the only thing between a
        -- player who posts twenty stacks and walks away and an uploaded ledger that
        -- predates every one of them, under `truncated = false`, with no reader able to
        -- tell. BELT AND BRACES, pending the live check #171 owns.
        --
        -- RETAIL ONLY, which is why they sit in this branch. Classic's legacy lane has
        -- no equivalent per-action pair and would need AUCTION_HOUSE_CLOSED, which
        -- Scanner owns (see the AUCTION_FRAMES note above); it keeps relying on
        -- AUCTION_OWNED_LIST_UPDATE exactly as before.
        --
        -- `AUCTION_CANCELED` is Blizzard's own spelling — one L, the American form
        -- their AuctionHouseFrame registers — and it is the half of this pair worth
        -- confirming in game, because a name the client does not publish costs its
        -- registration silently rather than loudly.
        --
        -- pcall'd SEPARATELY, per InitInventory's rule: AddEventListener ends in a bare
        -- RegisterEvent, which RAISES on an event the client does not publish, and this
        -- runs inside OnEnable ahead of the Black Market wiring — so one retired name
        -- would otherwise cost its neighbour and everything below it.
        pcall(self.AddEventListener, self, "AUCTION_HOUSE_AUCTION_CREATED",
            "OnOwnedAuctionChanged")
        pcall(self.AddEventListener, self, "AUCTION_CANCELED", "OnOwnedAuctionChanged")
    end
end

-- Retail only, and only where nothing else claims the event — see InitOwnedAuctions.
function BBB:OnOwnedAuctionsClosed()
    resetCoalescer()
end

function BBB:OnOwnedAuctionsShow()
    -- A new visit ends the previous visit's suppression window: the burst this
    -- coalesces is a within-visit phenomenon.
    resetCoalescer()
    if useLegacyOwnedApi() then
        if _G.GetOwnerAuctionItems then GetOwnerAuctionItems() end
    else
        local query = auctionHouseMember("QueryOwnedAuctions")
        if query then query({}) end
    end
end

-- Ask the client for the owner list again. The modern call only, because the two
-- events that reach it are registered in the modern branch alone.
--
-- Feature-detected and pcall'd in the house style, and the pcall is this function's
-- own rather than borrowed from protectedRead: protectedRead prints "owner list read
-- failed" once per session, which is the right sentence for a READ that threw and the
-- wrong one for a query the client declined — nothing was read and nothing was lost, so
-- a refusal here is a no-op and not an outage.
local function requeryOwnedAuctions()
    local query = auctionHouseMember("QueryOwnedAuctions")
    if type(query) ~= "function" then return end
    pcall(query, {})
end

-- A post or a cancellation the client told us about (retail; see InitOwnedAuctions).
--
-- THROUGH THE SAME COALESCER the reads use, which is what makes this affordable: a
-- bulk poster's twenty-stack batch fires this twenty times in a few seconds, and the
-- leading-edge window collapses them into one query with at most one trailing repeat.
-- It composes with a completion event that DOES re-fire only because coalesce() ranks
-- its callers: this one is not a read, so it can open a window but never owns it — the
-- first completion event inside that window is promoted to the leading read, and a
-- later one supersedes the queued re-query on the trailing edge. Folding them together
-- by arrival order alone spent both edges on queries and stored nothing.
function BBB:OnOwnedAuctionChanged()
    -- NOT capturing: this asks the server and stores nothing, which is what makes the
    -- promotion and ranking rules in coalesce() necessary.
    coalesce(self, requeryOwnedAuctions, false)
end

-- Feed the public item-name index from the rows a capture is about to store. Both
-- readers do it, so an auction row's item resolves to a name (and a vendor sell
-- price) on the desktop instead of showing as a bare id. Until this existed the
-- owned list was the ONE capture path that never fed the index — the whole feed was
-- bags, tooltips and browse scans — so a stack posted straight from the bank and
-- never re-bought, hovered or scanned was unresolvable by construction, which is
-- the ordinary case for a seller.
--
-- One lookup per UNIQUE id, never per row: a bulk poster's ledger is mostly repeats
-- of a handful of items (up to OWNED_AUCTIONS_MAX rows of them), and RecordItemName
-- itself only short-circuits ids the index already holds complete. Declared ABOVE
-- both readers because a `local` referenced from a function defined earlier in the
-- file resolves to a nil global instead. Guarded on the method the way
-- Inventory.lua's call site is, so a raw-repo build without Names.lua still
-- captures auctions.
local function recordEntryNames(self, entries)
    -- CALLABILITY, not presence (#308). A truthy non-function passes an `if` and raises
    -- at the call, and this feed runs ABOVE StoreOwnedAuctions — so protectedRead
    -- contains the raise and discards the WHOLE capture, leaving the stale ledger the
    -- desktop keeps uploading as current. `AppData.lua` is desktop-written and executes
    -- as ordinary addon Lua, which is where such a value comes from.
    if type(self.RecordItemName) ~= "function" then return end
    local seen = {}
    for _, row in ipairs(entries) do
        local itemId = row[1]
        if itemId and not seen[itemId] then
            seen[itemId] = true
            self:RecordItemName(itemId)
        end
    end
end

-- Has the client finished assembling the owned-auction result set? Presence-checked
-- and pcall'd in the same house style as useLegacyOwnedApi: an absent symbol or a
-- throwing one means "cannot tell", which resolves to ready — never to "not ready",
-- because that direction is a silent outage rather than an early capture.
--
-- Declared ABOVE readModern, not just above the gate in OnOwnedAuctionsModernUpdate,
-- for the reason recordEntryNames states: a `local` referenced from a function
-- defined earlier in the file resolves to a nil global instead. The reader needs the
-- answer because the completeness metadata it records depends on it.
local function ownedResultsReady()
    local probe = auctionHouseMember("HasFullOwnedAuctionResults")
    if type(probe) ~= "function" then return true end
    local ok, full = pcall(probe)
    return (not ok) or full ~= false
end

local function readModern(self, trailing)
    if auctionHouseMember("GetOwnedAuctions") == nil then return end
    -- Asked HERE rather than inherited from the gate in OnOwnedAuctionsModernUpdate,
    -- because the two ask at different moments and the answer is a property of THIS
    -- read: the trailing re-read runs up to OWNED_AUCTIONS_DEBOUNCE seconds after the
    -- event that armed it, and the read the skip budget FORCES runs with the answer
    -- already known to be false.
    local ready = ownedResultsReady()
    -- Read the cap the way BlackMarket.lua reads BMAH_MAX_LISTINGS and Collectors.lua
    -- reads both prune caps. `BBB.OWNED_AUCTIONS_MAX = BBB.OWNED_AUCTIONS_MAX or 500`
    -- runs at this file's LOAD, and AppData.lua — desktop-written, executed as
    -- ordinary addon Lua — loads after it in every TOC, so a later assignment
    -- survives that default. A non-numeric one made the loop bound below throw
    -- inside a safecalled handler that swallows it: the lane stopped with no error and
    -- no chat line while the desktop kept reporting a healthy sync.
    local cap = BBB.StoredBound(BBB.OWNED_AUCTIONS_MAX, 500)
    local list = C_AuctionHouse.GetOwnedAuctions() or {}
    local entries = {}
    for _, a in ipairs(list) do
        if #entries >= cap then break end
        -- A caged battle pet is auctioned as the "Pet Cage" item, so every one of
        -- them keys to 82800 and itemKey.battlePetSpeciesID is dropped. That is a
        -- wire limit, not a choice: AuctionEntryTuple has one id cell. The legacy
        -- reader now lands on the same 82800 for the same listing.
        local itemId = a.itemKey and tonumber(a.itemKey.itemID)
        -- Skip a zero/nil/non-numeric quantity (a sold/expired row lingering in the
        -- owned list): the server tuple schema requires quantity >= 1, and one bad row
        -- 400s the WHOLE upload. Mirrors the legacy path's `count and count > 0` guard.
        local qty = tonumber(a.quantity)
        if itemId and itemId > 0 and qty and qty > 0 then
            entries[#entries + 1] = {
                itemId,
                qty,
                -- The stack's TOTAL, from the client's per-unit figure
                -- (OwnedAuctionStackTotal).
                BBB.OwnedAuctionStackTotal(a, qty),
                -- The CURRENT high bid for the whole stack, 0 when nobody has bid.
                -- See readLegacy for why the asking price is deliberately not
                -- substituted here.
                ownedCopper(a.bidAmount),
                -- The listing's own time left, seconds first (see
                -- OwnedAuctionTimeLeftBand). A row that states none, a SOLD row
                -- among them, takes clampBand's no-information 1, the value the
                -- legacy reader pins a sold row to.
                clampBand(BBB.OwnedAuctionTimeLeftBand(a)),
                clampStatus(a.status),
            }
        end
    end
    recordEntryNames(self, entries)
    self:StoreOwnedAuctions("modern", entries, trailing, {
        -- `#list` is the LEDGER total only while the client says the result set is
        -- complete. On the read OWNED_AUCTIONS_PENDING_SKIP_MAX forces it is a PAGE
        -- count, and reporting a page count as listingsTotal is what let a 2-row page
        -- of a 300-row ledger print as "auctions 2 listings" on /bbb characters and
        -- "2 listings" on the desktop: BOTH completeness ladders prefer an exact total
        -- the stored rows fully cover over the flag (see StoreOwnedAuctions and
        -- holdings::auction_completeness), so a present-and-equal total OVERRIDES
        -- `truncated` and re-asserts the very claim it was added to refuse. Omitting
        -- it is therefore required, not tidier: with no usable total both ladders fall
        -- through to the flag and say "2+ listings", which is what a page is.
        listingsTotal = ready and #list or nil,
        truncated = (not ready) or (#entries >= cap),
    })
end

local function readLegacy(self, trailing)
    -- BOTH returns. The second is the server's TOTAL, which the readable batch need
    -- not reach, and it used to be unreachable rather than merely unused: an `and`
    -- expression adjusts to one value, and that one value was then the sole argument
    -- to tonumber(). Whether the owner batch caps at all is unsettled — Blizzard's
    -- own owner tab never advances a page and two independent Classic addons read
    -- only the first return — so this RECORDS the discrepancy, as `truncated`, and
    -- the discrepancy ON ITS OWN decides nothing about whether the capture is stored.
    -- Refusing every capture where total > num would permanently blind the lane for
    -- exactly the sellers whose ledger matters most, which is worse than the partial
    -- capture it would be avoiding; the recorded field is also the only way to settle
    -- the question from real data.
    --
    -- ONE shape is refused downstream, and it is not the discrepancy: a batch of ZERO
    -- readable rows against a NON-ZERO total. StoreOwnedAuctions drops that, because
    -- a reader that produced no rows and declared its capture a slice in the same
    -- breath has reported the absence of an answer, not "this seller has no
    -- auctions" — see the guard there for why an empty array is the one payload the
    -- completeness fields cannot qualify. The lane is not blinded by it: a batch that
    -- reads even one row still stores, and a genuine empty ledger (num and total both
    -- 0) sets no slice flag and stores too.
    --
    -- Through Constants' ClientCallAll, in its TUPLE form because both returns are
    -- wanted. `_G.GetNumAuctionItems and GetNumAuctionItems(…)` probed truthiness, so
    -- a table another addon left over the global — the accident the clock accessors
    -- and this file's own two link/time-left reads already guard against — raised
    -- "attempt to call a table value" straight into protectedRead, which discards the
    -- WHOLE capture and leaves the desktop uploading the stale ledger.
    --
    -- `ok` IS tested here, unlike the sibling call Collectors.lua makes over
    -- UnitClass. A refused count read yields no values, and the tonumber defaults
    -- below would turn that into num == 0 against total == 0 — the exact shape of a
    -- GENUINE empty ledger, which StoreOwnedAuctions must keep accepting (a seller
    -- whose last auction just sold or cancelled IS the answer, frame open). The two
    -- are indistinguishable downstream by construction, so the refusal can only be
    -- told apart at the call that refused; walking on would store the phantom mass
    -- cancellation over a live ledger. Return instead — the prior capture survives,
    -- exactly as it does when protectedRead loses the whole event — and say so once
    -- per session, because a permanently unreadable count is otherwise a silent
    -- outage of the whole lane.
    local countOk, rawNum, rawTotal = BBB.ClientCallAll(_G.GetNumAuctionItems, "owner")
    -- The SHAPE of the answer joins the refusal, not just the ability to ask (F7). Both
    -- returns feed arithmetic — a walk bound, three comparisons and the stored
    -- listingsTotal — and `tonumber` hands back every value that is not a count as
    -- readily as one that is:
    --
    --   * a NaN is truthy and passes `or 0`, and every comparison against it is false,
    --     so `total > num`, `num > walk` and `num > 0` all read false: the capture came
    --     out `truncated = false` with a NaN listingsTotal, after driving the full
    --     cap*4 walk. An infinity clamps to the ceiling and lands in the record as-is.
    --   * a negative, a fraction or a string collapses the walk to
    --     nothing or to a prefix, so `entries` came out EMPTY with `truncated` false and
    --     every store guard satisfied — the phantom mass cancellation over a live
    --     ledger that the refusal below exists to prevent, reached by the other door.
    --
    -- So an answer that is not a count takes the same path as no answer at all: it IS
    -- the same observation, and the reasoning already written for the refused read
    -- applies to it word for word.
    local num
    if countOk then num = ownedCount(rawNum) end
    if num == nil then
        if not self._ownedCountWarned then
            self._ownedCountWarned = true
            self:Print(BBB.FormatLabel("CMD_OWNED_COUNT_UNREADABLE",
                "the owner-list count could not be read — nothing was stored."))
        end
        return
    end
    -- An unreadable TOTAL degrades to `num` rather than refusing the capture, which is
    -- exactly what an ABSENT total has always meant here: the batch is the only count
    -- there is, and the disagreement clause below already declines to draw conclusions
    -- from a total that does not match it.
    local total = ownedCount(rawTotal) or num
    -- Through BBB.StoredBound for the reason readModern states one function above:
    -- this default is set at file load and AppData.lua can outlive it with a value
    -- that made the comparison below throw inside a safecalled handler.
    local cap = BBB.StoredBound(BBB.OWNED_AUCTIONS_MAX, 500)
    -- A BOUND ON THE WALK, which `#entries >= cap` is not: that break never advances
    -- when rows are being DROPPED rather than collected — a hasAllInfo == false row, an
    -- unattributable one, a zero-count one — so a bogus `num` drove that many full-cost
    -- iterations (one 18-return GetAuctionItemInfo each, plus a link read and a fresh
    -- string capture whenever the api id is unreadable) on an event that re-fires on
    -- every post, cancel, buyout and expiry for the whole auction-house visit, with
    -- `entries` staying empty. BlackMarket.lua fixed the identical shape with the
    -- identical arithmetic and states the rule; this was the lane that never got it.
    --
    -- cap * 4 rather than cap: an index past the cap can only ever contribute a row
    -- that gets dropped, and the multiple leaves room for a ledger whose rows really
    -- are being refused one at a time while still bounding the pathological count. The
    -- RAW num and total stay for listingsTotal below, which must keep naming what the
    -- client advertised.
    local walk = math.min(num, cap * 4)
    local entries = {}
    local incomplete = false
    -- Rows the client answered for but NEITHER source could name. Counted, never
    -- folded into `incomplete`: that flag triggers the whole-capture early return
    -- below, so a chronically unreadable row type would wedge the lane permanently
    -- and silently. nil rather than 0 when there were none, so the field is omitted.
    local unattributable = nil
    for i = 1, walk do
        if #entries >= cap then break end
        -- name,texture,count,quality,canUse,level,levelColHeader,minBid,minIncrement,
        -- buyoutPrice,bidAmount,highBidder,bidderFullName,owner,ownerFullName,
        -- saleStatus,itemId,hasAllInfo
        --
        -- Through ClientCallAll like its three siblings in this reader, so the leading
        -- `_` is pcall's own ok flag and every field below sits one position further
        -- right than the signature above. This was the ONE read here with no probe at
        -- all, called once per row: an uncallable or throwing GetAuctionItemInfo raised
        -- into protectedRead, which contains it but discards the whole capture — and a
        -- discarded capture is a stale ledger the desktop keeps uploading, which is the
        -- exact failure the two ClientCall reads below were introduced to stop. A
        -- refusal yields no values, so `hasAllInfo` is nil rather than false (no
        -- incomplete-skip), `apiItemId` is nil, and the row falls through to the
        -- unattributable arm — row-level refusal, every other row still stored, which
        -- is what an absent global has always meant here.
        local _, _, _, count, _, _, _, _, _, _, buyout, bid,
              _, _, _, _, saleStatus, apiItemId, hasAllInfo =
            BBB.ClientCallAll(_G.GetAuctionItemInfo, "owner", i)
        -- Position 17 is itemID in the SAME signature revision that puts hasAllInfo at
        -- 18 — which the destructure above already depends on. Scanner.lua's browse
        -- lane takes it here for the same reasons (one fewer C call and one fewer
        -- ~60-character link string per row), and the link parse stays as the fallback
        -- so a signature change degrades to the old cost instead of dropping rows.
        -- On this list it also decides correctness, not just cost: a caged battle pet
        -- is auctioned as the "Pet Cage" item and its SPECIES rides in a
        -- |Hbattlepet: link, so `item:(%d+)` finds nothing while the API still
        -- answers 82800 — and the row was dropped from a capture hasAllInfo had just
        -- certified as complete.
        local itemId = tonumber(apiItemId)
        if not (itemId and itemId > 0) then
            -- Through Constants' ClientCall. protectedRead contains a raise from here,
            -- but containment is not the same as cost: it discards the WHOLE capture,
            -- so one uncallable global turned a readable ledger into a fault line and
            -- a stale snapshot the desktop kept uploading. Unreadable is the row-level
            -- refusal below instead — counted as unattributable, every other row still
            -- stored — which is what an absent global has always meant here.
            local link = BBB.ClientCall(_G.GetAuctionItemLink, "owner", i)
            itemId = (type(link) == "string") and tonumber(link:match("item:(%d+)")) or nil
        end
        local status = clampStatus(saleStatus)
        -- GetAuctionItemTimeLeft's return means two different things and saleStatus is
        -- the discriminator, which is exactly how Blizzard's Classic owner tab reads
        -- it: an ACTIVE row's value goes through the AUCTION_TIME_LEFT<n> band table
        -- (1..4), a SOLD row's through SecondsToTime — it is the delivery countdown,
        -- in seconds, of the one-hour mail delay. Feeding that countdown to clampBand
        -- stamped every sold-but-uncollected row band 4 ("Very Long") for 3596 of
        -- those 3600 seconds. A sold row simply has no band, so it does not ask for
        -- one: clampBand(nil) is 1, which is what the modern reader already yields
        -- for a sold row, so the two readers agree. Band 0 or a 7th cell would both
        -- make the desktop DROP the row (tuple_i64::<6>, then a 1..4 filter).
        local band = nil
        if status == 0 then
            -- ClientCall for the reason its sibling twenty lines up states, and the
            -- absent arm is already the documented answer here: clampBand(nil) is 1,
            -- which is the band the modern reader yields for the same row. So an
            -- unreadable time-left costs this row its band and nothing else, where a
            -- raise cost the visit its whole capture.
            band = BBB.ClientCall(_G.GetAuctionItemTimeLeft, "owner", i)
        end
        count = tonumber(count)
        if hasAllInfo == false then
            -- The client has not finished resolving this row. Its link is nil, so it
            -- would be silently skipped and the capture would look like a smaller
            -- but complete list — the one thing hasAllInfo exists to distinguish:
            -- "you have 40 auctions" versus "we could only read 40 of them".
            -- Scanner.lua learned this on the browse list (GoodMem 019e76ba); the
            -- owner list is the same API and the same failure.
            incomplete = true
        elseif itemId and itemId > 0 and count and count > 0 then
            entries[#entries + 1] = {
                itemId,
                count,
                ownedCopper(buyout),
                -- Position 11, the CURRENT high bid for the whole stack, 0 when the
                -- auction has no bidder. Position 8 (the asking bid) is deliberately
                -- discarded rather than substituted the way Blizzard, aux and TSM all
                -- do: theirs is a DISPLAY affordance — they grey the number out — and
                -- writing it into a cell named bidCopper would erase the only signal
                -- that separates "nobody bid" from "someone bid the asking price".
                -- OwnedAuctionInfo carries no minBid either, so substituting here
                -- would also diverge the two readers.
                ownedCopper(bid),
                clampBand(band), -- an active row's band is already 1..4
                status,
            }
        elseif not (itemId and itemId > 0) then
            unattributable = (unattributable or 0) + 1
        end
    end
    -- Keep the prior COMPLETE capture rather than replacing it with a partial read.
    -- AUCTION_OWNED_LIST_UPDATE re-fires as the client resolves the rest, and that
    -- event carries the full list; a capture that never completes leaves the last
    -- good one in place, which is the safe direction — the alternative uploads a
    -- phantom mass cancellation.
    --
    -- BOUNDED, on the same budget and for the same reason the modern arm's readiness
    -- gate is bounded (see OWNED_AUCTIONS_PENDING_SKIP_MAX). Re-firing is the client's
    -- to do and it owes us nothing: this refusal had no counter, no forced read and no
    -- report, so a row whose item data never resolves refused EVERY capture for as long
    -- as the seller keeps it listed, while `/bbb characters` and the desktop kept
    -- rendering an older visit's ledger with nothing marking it stale. Scanner.lua
    -- removed the identical dependency on the browse list (waitForAnotherListUpdate
    -- plus its `work.force` path); this arm never got it. Past the budget, store what
    -- DID resolve and say out loud that it is a slice — one over-cautious capture per
    -- visit instead of silence. A forced read that resolved NOTHING still stores
    -- nothing: StoreOwnedAuctions refuses a zero-row capture that declares itself
    -- truncated, so the prior ledger survives that case unchanged.
    --
    -- BBB.StoredBudget, so an unreadable budget is 0 and the shipped 3 is
    -- deliberately NOT the fallback: this counts a consumable, and spending none of a
    -- budget nobody can read is the cautious answer. `or 0` already said that for a
    -- string and a nil and said the opposite for an infinity — `n <= inf` is true on
    -- every pass, so the lane refused EVERY capture for the rest of the session,
    -- which is the permanent silent wedge this budget exists to bound. Same reader at
    -- the modern arm's paging skip below.
    if incomplete then
        incompleteSkips = incompleteSkips + 1
        if incompleteSkips <= BBB.StoredBudget(BBB.OWNED_AUCTIONS_PENDING_SKIP_MAX) then
            return
        end
    end
    -- The client counted rows and NOT ONE of them could be attributed. That is a
    -- TUPLE-SHAPE failure — an uncallable or throwing GetAuctionItemInfo, or a
    -- signature revision that moved position 17 — and it is the absence of an answer,
    -- never "this character has no auctions". It became reachable the moment the row
    -- read above stopped raising into protectedRead: a raise discarded the whole
    -- capture, so the prior ledger survived by accident, and row-level refusal alone
    -- would have walked an empty `entries` straight into a stored phantom mass
    -- cancellation with `truncated` false and every store guard satisfied.
    --
    -- Declared as a SLICE rather than refused with a fourth early return: an empty
    -- capture that says it is a slice is exactly what StoreOwnedAuctions already
    -- drops, so this reuses the refusal instead of adding a second one to keep in
    -- step with it. `num > 0` is the discriminator a genuinely empty ledger clears.
    local unreadable = num > 0 and #entries == 0
    if unreadable and not self._ownedDecodeWarned then
        self._ownedDecodeWarned = true
        -- Once per session, like the fault line this replaces and like the Black
        -- Market's twin of this exact sentence: the capture path is otherwise silent
        -- because the owner-list event re-fires on every post, cancel and buyout, and
        -- without a line the lane is a SILENT outage — nothing captured, no error, and
        -- the desktop still reporting a healthy sync off the stale snapshot.
        self:Print(BBB.FormatLabel("CMD_OWNED_DECODE_FAILED",
            "the owner list reported %d auctions but none could be read —"
            .. " nothing was stored.", num))
    end
    recordEntryNames(self, entries)
    self:StoreOwnedAuctions("legacy", entries, trailing, {
        -- `total` stays even on a forced read, unlike readModern's page count, because
        -- it is a LEDGER count either way: the unresolved rows are rows the client
        -- counted, so a capture missing one is short of a total that still describes
        -- the ledger. An incomplete row is by construction one `entries` does not
        -- carry, so stored < num, and the ladders render "stored of total listings" —
        -- a truer statement than "stored+". The one shape that reads worse is a client
        -- answering a total BELOW its own batch, where the ladder falls through to a
        -- bare count; `truncated` is still on the record for every reader that looks
        -- past the sentence, and readLegacy already declines to draw conclusions from
        -- a total/num disagreement (see the head of this function).
        listingsTotal = total,
        -- `num > walk` joins the disjunction so the honesty claim tracks the new bound:
        -- a client advertising more rows than the walk visits is a ledger these entries
        -- are a slice of, by construction, whatever the other three terms say.
        truncated = (total > num) or (num > walk) or (#entries >= cap) or incomplete
            or unreadable,
        unattributable = unattributable,
    })
end

function BBB:OnOwnedAuctionsModernUpdate()
    -- Gate BEFORE the coalescer, not inside readModern. readModern takes
    -- GetOwnedAuctions() at face value, and StoreOwnedAuctions's empty-capture guards
    -- both need evidence this event does not carry: the frame is OPEN while the
    -- result set assembles, and a still-assembling list that has already returned
    -- some rows is not empty. So an event fired mid-assembly wrote a partial or empty
    -- ledger over a real one, and a /reload or logout in that gap uploaded it. Gating
    -- inside the read instead would burn the suppression window on an event that
    -- stored nothing, and the real capture arriving behind it would be swallowed as a
    -- burst duplicate.
    --
    -- Bounded, though. A predicate that answers false forever on some client would
    -- otherwise be a silent TOTAL outage of this lane — the failure class the
    -- IsUsingLegacyAuctionClient dispatch above exists to prevent. After
    -- OWNED_AUCTIONS_PENDING_SKIP_MAX skips in one visit, read anyway: the cost of a
    -- wrong predicate is then one possibly-early capture per visit, not silence.
    --
    -- The forced read pays that cost HONESTLY, which it did not always do. readModern
    -- re-asks ownedResultsReady() for itself, so a forced capture records no
    -- listingsTotal and sets truncated — it is a page, and both completeness ladders
    -- must read it as one — and a forced read with nothing assembled stores nothing at
    -- all rather than uploading an empty ledger over a real one (StoreOwnedAuctions).
    if not ownedResultsReady() then
        -- NOTHING IS REQUESTED HERE, and nothing can be (A4-12). This path used to
        -- call `C_AuctionHouse.RequestMoreOwnedAuctionResults` as "the owned twin" of
        -- the browse lane's RequestMoreBrowseResults, and no client publishes one:
        -- Blizzard's generated C_AuctionHouse documentation on live 12.1, Forever
        -- 1.60.1 and MoP 5.5.4 lists RequestMoreBrowseResults,
        -- RequestMoreCommoditySearchResults and RequestMoreItemSearchResults only, and
        -- Blizzard's own AllAuctionsList data provider reads the owned list through
        -- GetNumOwnedAuctions, GetOwnedAuctionInfo and HasFullOwnedAuctionResults with
        -- no paging call at all. Whether the owned list ever pages is for the in-client
        -- check to prove; until then the next OWNED_AUCTIONS_UPDATED is the client's
        -- own, and the skip budget below is what bounds a list that never says full.
        pendingSkips = pendingSkips + 1
        if pendingSkips <= BBB.StoredBudget(BBB.OWNED_AUCTIONS_PENDING_SKIP_MAX) then
            return
        end
    end
    coalesce(self, readModern, true)
end

function BBB:OnOwnedAuctionsLegacyUpdate()
    coalesce(self, readLegacy, true)
end

-- `stats` is optional {listingsTotal, truncated, unattributable} from the reader that
-- produced `entries`, in the shape Scanner.lua's StoreExport already uses.
function BBB:StoreOwnedAuctions(api, entries, trailing, stats)
    -- A zero-row capture is two completely different observations, and they must not
    -- be treated alike.
    --
    --   * The player cancelled or sold their LAST auction and the frame is still
    --     open. Zero rows is the answer to the question, and refusing it leaves
    --     phantom auctions in the record until the next visit. This is real data.
    --   * The frame is shut and the client has dropped the owner list. Zero rows is
    --     the absence of an answer, and storing it erases a live list.
    --
    -- Reject only the second. `auctionHouseVisible() == false` is a POSITIVE reading
    -- of "closed", so an unrecognised client (nil) keeps the real observation rather
    -- than discarding it: losing a genuine cancellation is the failure that actually
    -- happens, while the closed-frame race needs the frame to be shut at the moment
    -- of the read.
    --
    -- Which of the two it is, is a property of the CLIENT, and this guard used to ask
    -- `trailing and …` — so it answered for the trailing re-read alone. The reasoning
    -- for that narrowing was never sound: it described the debounce window (the frame
    -- can close inside it) rather than the only thing the branch actually turns on,
    -- and the frame probe is available on both edges. A leading read reaches the same
    -- shut-frame state by an ordinary route, because a leading read is simply the
    -- FIRST owner-list event after the window opens: resetCoalescer() clears it at
    -- AUCTION_HOUSE_SHOW and (retail) AUCTION_HOUSE_CLOSED, and the trailing timer
    -- clears `suppressing` OWNED_AUCTIONS_DEBOUNCE seconds after every burst. Any
    -- empty owner-list event arriving with the frame shut therefore took the leading
    -- path and wiped a live ledger — and if the player reloaded or logged out before
    -- the next visit, that phantom mass cancellation is what flushed and uploaded.
    --
    -- `trailing` stays in the signature: both readers report which edge produced the
    -- capture, coalesce() genuinely distinguishes the two, and the parameter is how
    -- the reader says so. It no longer narrows THIS guard, and nothing else here is
    -- edge-specific.
    if #entries == 0 and auctionHouseVisible() == false then return end
    -- The same distinction reached from the reader's own side, and it needs neither
    -- edge nor frame: a reader that has just declared its capture a SLICE and produced
    -- no rows has reported the absence of an answer, not "this character has no
    -- auctions". The modern reader lands here on the read the pending-skip budget
    -- forces with nothing assembled yet; the legacy reader lands here when
    -- GetNumAuctionItems answers a batch of 0 against a non-zero total. Storing it
    -- replaced a complete ledger with zero rows — and the completeness fields below
    -- cannot soften that.
    --
    -- Not for the reason this comment used to give. `listingsTotal` and `truncated`
    -- have CROSSED THE WIRE since helper 1.6.0, as `auctions.listingsTotal` and
    -- `auctions.truncated` (desktop protocol.rs AuctionCapture); the superseded text
    -- said they were "LOCAL only: the wire carries `api` and `entries` alone", and a
    -- future editor reading that would conclude a change here has no wire impact.
    -- `unattributable` is the one field in that table still local. What the flags
    -- crossing does NOT change is this guard: they describe the rows, they do not
    -- restore them, so an empty `entries` array still uploads as the phantom mass
    -- cancellation the pending gate in OnOwnedAuctionsModernUpdate exists to prevent
    -- for the events it does skip — now merely labelled as a slice. A capture with
    -- rows is still stored — refusing those would be the silent outage the skip
    -- budget exists to avoid — it just says out loud that it is a slice.
    if #entries == 0 and stats and stats.truncated then return end
    local entry = self:EnsureCharacterEntry()
    if not entry then return end
    entry.auctions = {
        api = api,
        entries = entries,
        -- WHEN this block was observed. The record's own capturedAt is re-stamped by
        -- EnsureCharacterEntry on every call, and Gold does that on a debounce after
        -- every PLAYER_MONEY — so a Monday owner list uploaded on Friday under a
        -- timestamp seconds old, and the payload's single clock was honest about gold
        -- while silently lying about auctions. Omitted rather than zeroed when the
        -- client publishes no clock: the wire wants a positive integer, so a 0 would
        -- be a lie the reader cannot detect (same rule as the character envelope).
        at = self:ServerNow(),
        -- Completeness signals, both optional and both NAMED. The row count alone
        -- cannot tell a complete small ledger from a truncated large one, and neither
        -- reader could say which it had produced. listingsTotal is the count the
        -- client advertised; truncated says the stored rows are a slice of it. Same
        -- field names Scanner.lua's export already uses, which is also what #163
        -- tracks for desktop adoption.
        --
        -- `truncated` is deliberately true at exactly OWNED_AUCTIONS_MAX rows, where
        -- nothing need have been dropped: over-declaring a slice costs a reader
        -- caution it can resolve against listingsTotal, while under-declaring one is
        -- the silent failure being fixed.
        listingsTotal = stats and stats.listingsTotal or nil,
        truncated = stats and stats.truncated or false,
        -- Rows the client answered for and no source could name. Absent when none.
        unattributable = stats and stats.unattributable or nil,
    }
    -- The location record's `auctions` block is a re-read of this ledger, and it is
    -- refreshed HERE, where the ledger changes (A4-7). Nothing else triggered it but
    -- the PLAYER_ENTERING_WORLD sweep, so a player who posted and logged out uploaded
    -- the posted stock in no block at all — the bags block had already dropped it —
    -- and sold listings stayed counted until the next zone change. Feature-detected
    -- and contained: Locations.lua is absent where the manifest omits it, and a raise
    -- there must not cost the ledger that has already been stored.
    if type(self.OnLocationsOwnedAuctions) == "function" then
        pcall(self.OnLocationsOwnedAuctions, self)
    end
end
