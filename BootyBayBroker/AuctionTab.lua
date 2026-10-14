-- AuctionTab.lua — CLASSIC ONLY, LEGACY auction house only. The addon's first and
-- only in-game frame.
--
-- Adds a fourth tab to Blizzard's legacy `AuctionFrame` (Blizzard_AuctionUI). The
-- panel answers TWO questions, in two columns, because they are not one list:
--
--   * LEFT — what this addon is doing on this realm: the verdict (which collection
--     axis is closed, if any, and whether the SCAN lane specifically is open), how
--     long ago a scan was stored, whether the automatic crawl is armed, then the
--     data key and the desktop helper's version as a sign-off;
--   * RIGHT — what it holds for the player: characters tracked and this one's gold,
--     the player's own auction rows, and the Black Market realms it has seen.
--
-- Below both, in reserved space: a Sync now button, a Scan now button, and a band
-- that always has something in it — the sweep in flight, the verdict of the one that
-- just settled, or the idle sentence saying why no scan is running and what one
-- would earn.
--
-- Two surfaces report a sweep in flight, and they are deliberately different sizes:
--
--   * the PANEL's progress section — a bar and a full line ("scanning — 42% ·
--     1,218 of 2,900 listings"), in space reserved so starting a scan moves nothing;
--   * the INDICATOR (BootyBayBrokerScanIndicator) — one small right-aligned line
--     in the auction house's header ("bbb scan: 42%", or "bbb scan: 42% paused"
--     while another addon's search holds the query slot), OUR frame parented to
--     Blizzard's, visible on every AH tab. The whole point is that a player
--     browsing the auction house can see the scan progress WITHOUT opening our
--     tab — which is also why that line, alone among our surfaces, names the addon.
--
-- Every count they render is a count of ROWS — listings read, characters tracked,
-- the player's own auctions stored — and never of prices: see below.
--
-- NO MARKET DATA, EVER; AND, SINCE ES-SHOP-16, THE ONE THING THAT IS NOT MARKET
-- DATA. This file's own panel reads only consent, capability, identity and counters
-- — never GetMinBuyout, GetMarketValue, HasPrices or any part of the price index,
-- whatever window happens to be open. That did not move when in-game delivery became
-- a thing a scan can earn: what the window opens is the ITEM TOOLTIP, one item at a
-- time, on the realm that was scanned, and a panel listing values in bulk is a
-- different product — the one that lives on bootybaybroker.com (this repo's
-- CLAUDE.md).
--
-- What DID move is the tab. The reserved region below (`BBB:AuctionPanelDock`) hosts
-- the execution surfaces — guided buying first — and
-- docs/workflow-plans-design.md section 4.2 states their contract exactly: a task
-- surface may render the CURRENT VALIDATED TASK's own attributed numbers (its item,
-- its quantity, its resolved cap with the source and age it was compiled from, the
-- live listing backing the action in flight, and that action's unit and total price)
-- and MUST NOT become a market browser — no bulk browsing, no arbitrary lookups, no
-- searchable price index, no view of a scanned market. The player's own money and
-- transactions are not market data and may render freely.
--
-- addon/tests/test_auction_tab.lua pins BOTH halves mechanically, in one case per
-- render state, over a loaded chunk under an OPEN window, a live scan-fresh snapshot
-- and an owned-auction ledger whose rows carry the player's own buyout and bid:
-- nothing out of any of the three reaches any surface this tab draws, and every
-- figure that IS rendered resolves to the task or to the response behind it. The
-- COUNT of the ledger's rows renders here, and no value out of one.
--
-- The one sentence on this panel that mentions prices at all is the idle band's
-- reward line, and it is static and forward-looking by construction — gated on the
-- kill switch alone, naming no realm, no deadline and no number. A live window clock
-- would mean consulting price state, which this surface may not do; that clock lives
-- on /bbb status and in the item tooltip.
--
-- Listed ONLY in the Vanilla / TBC / Mists TOCs, the three Classic manifests, each of
-- which carries Scanner.lua. Mainline never loads this file at all: absence,
-- not a runtime gate. (Mainline does load Scanner.lua, for WoW Forever only, under
-- `[AllowLoadGameType camelot]`; this panel is not part of that.)

local ADDON_NAME, BBB = ...

if BBB.IS_RETAIL then return end -- defence in depth; Retail has no legacy AH

-- Resolve locale labels at CALL time, not module-load time — the same rule (and
-- the same three lines) as Tooltip.lua. The mechanism differs by file and this one
-- is the milder of the two: Locales\enUS.lua loads before this file, so a caption
-- captured here at load would resolve to the enUS TABLE value rather than to nil,
-- and then FREEZE it — silently ignoring any translated locale installed
-- afterwards. Tooltip.lua loads before enUS, where the same capture is nil for the
-- life of the session. Constants.lua enumerates the load order; the
-- rule is one rule, and it is held here because the failure is quieter, not louder.
--
-- FOR PLAIN STRINGS ONLY. Anything carrying a conversion goes through
-- BBB.FormatLabel (Constants.lua), which applies the format under a pcall and
-- falls back to the shipped English on a translator's arity error: this helper
-- resolves at call time but does not protect, and `string.format` raising inside
-- statusLines() costs the player the whole panel rather than one sentence.
-- test_locales' no_locale_template_is_applied_with_a_raw_format keeps the split.
--
-- FORWARDED to Constants.lua's resolver rather than spelled again, exactly as
-- Tooltip.lua's is and for the same reason: `(L and L[key])` is a truthiness test,
-- so a TABLE or a number under the key came straight back, and this panel
-- concatenates what it returns (verdictLine, statusLines, the holdings cells). That
-- raise lands inside the refresh ticker's pcall, which swallows it before the first
-- SetText — the blank frame BBB.FormatLabel's own docstring describes. LocaleLabel
-- type-guards the table AND the value; one copy of that rule is the point.
local function label(key, fallback)
    local resolve = BBB.LocaleLabel
    if not resolve then return fallback end
    return resolve(key, fallback)
end

-- ── The in-game shell's widget catalog ──────────────────────────────────────
--
-- UI/Widgets.lua is listed by every TOC and this file by three of the four, so the
-- catalog is normally there — but it is asked for at CALL time and never assumed,
-- for the same reason the locale table is: the namespace is a field another file
-- fills, and a load-time capture would freeze whatever it held at position 12.
--
-- What the toolkit gives this panel is a LOOK — a flat ground and a border under the
-- cells, the theme's typography and palette on them, two rules and a state glyph —
-- and one behaviour, the container the auction-house dock's first sub-tab carries. A
-- file set without it renders exactly what the panel shipped, which is why every
-- helper that uses this has a Blizzard fallback and none of them can fail the build.
local function toolkit()
    local shell = BBB.UI
    if type(shell) ~= "table" then return nil end
    return shell
end

-- Our tab button, our panel frame, our always-on scan indicator, and the index we
-- took. All nil until the first auction-house visit builds them; WoW frames are not
-- destroyable, so once built they live for the session and the AuctionFrame hiding
-- takes both of ours with it.
local tabButton = nil
local panel = nil
local indicator = nil
local tabIndex = nil
local clickHookInstalled = false
-- The indicator has been BUILT AT, whether or not `indicator` came out of it. Its
-- own `if indicator then return end` latches on the success path alone, so a client
-- that stood the frame down — or raised somewhere inside the placement — re-entered
-- buildIndicator on every AUCTION_HOUSE_SHOW and made one more frame that nothing
-- can destroy, every visit, for the session. Same bound the tab button's
-- cooperation check has (`_G[name] ~= nil`) and the same one ensureTab's
-- panel-failure path argues for: a client that cannot build this now cannot build it
-- on the next visit either, so one leaked frame rather than one per visit.
local indicatorAttempted = false
-- One deferred build retry per session (see ensureTab): the AH frame is
-- load-on-demand, and while UIParent is documented to load and show it before our
-- handler runs, "the engine dispatches in registration order" is not a claim this
-- codebase asserts without a fallback.
local retryScheduled = false
-- A refresh ticker is pending. ONE chain drives both surfaces, and it runs once per
-- second while either has something to say — the panel is on screen, or a sweep is
-- running with the auction house still open (see tickWanted). Otherwise nothing is
-- armed at all: a tab nobody opened, or an auction house nobody is scanning, must
-- not cost a timer per second for the rest of the session.
local refreshScheduled = false

-- ── Blizzard's legacy tab machinery ─────────────────────────────────────────
-- Verified against Blizzard's shipped source (Gethe/wow-ui-source, branch
-- classic_anniversary; the same symbols sit on identical lines in `classic` and
-- `classic_era`, i.e. the file is common to all three flavors):
--
--  * Blizzard_AuctionUI.xml:60/69/78 declare AuctionFrameTab1|2|3, each inheriting
--    AuctionTabTemplate with id=N, anchored TOPLEFT -> TOPRIGHT of the previous at
--    x=-8. AuctionTabTemplate (Blizzard_AuctionUITemplates.xml:1166) inherits
--    CharacterFrameTabButtonTemplate and already wires
--    <OnClick>AuctionFrameTab_OnClick(self, button, down)</OnClick>.
--  * AuctionFrame_OnLoad (Blizzard_AuctionUI.lua:271) calls
--    PanelTemplates_SetNumTabs(self, 3) then PanelTemplates_SetTab(self, 1).
--  * AuctionFrameTab_OnClick (:395-435) reads self:GetID(), hides
--    AuctionFrameBrowse/Bid/Auctions unconditionally, then branches if index==1/2/3.
--    An index of 4 FALLS THROUGH the whole chain: every Blizzard pane is hidden,
--    none is shown, and SetAuctionsTabShowing is never called. That fall-through is
--    the extension point third-party AH tabs have always used.
--  * PanelTemplates_SetNumTabs (SharedUIPanelTemplates.lua:454) is a BARE
--    ASSIGNMENT — `frame.numTabs = n`, nothing else. PanelTemplates_UpdateTabs
--    (:334) then iterates 1..numTabs resolving each tab through GetTabByIndex
--    (:330) = `frame.Tabs and frame.Tabs[i] or _G[frame:GetName().."Tab"..i]` and
--    indexes the result UNGUARDED. AuctionFrame has no .Tabs array, so the lookup
--    is BY GLOBAL NAME and raising numTabs before that global exists makes
--    Blizzard's own next tab click throw. Ordering below is therefore mandatory:
--    create and publish the named button FIRST, raise numTabs SECOND.

local function auctionFrame()
    local af = _G.AuctionFrame
    if type(af) ~= "table" or type(af.GetName) ~= "function" then return nil end
    return af
end

-- Is the auction house still in front of the player? Asking the frame is the ONLY
-- end-of-visit signal this file may use. AceEvent binds exactly one handler per
-- (addon, event) and Scanner.lua claims AUCTION_HOUSE_CLOSED with a bare
-- RegisterEvent, on every flavor that carries this file; registering it here —
-- directly, or through the collector fan-out — would silently REPLACE the crawl's
-- teardown with ours. OwnedAuctions.lua documents the same trap from the other
-- side and stands down for the same reason (test_collectors pins it:
-- a_classic_client_never_claims_the_scanners_auction_house_closed_slot).
--
-- A client that cannot answer counts as still open: the tick's other conditions
-- still stop the chain, and both our frames are CHILDREN of the auction frame, so a
-- closed auction house takes them off screen whatever this returns.
local function auctionHouseShown()
    local af = auctionFrame()
    if not (af and af.IsShown) then return true end
    local ok, shown = pcall(af.IsShown, af)
    if not ok then return true end
    return shown and true or false
end

-- Everything the build needs from the client, checked in one place so a client
-- missing any of it produces no half-built tab. hooksecurefunc is included
-- deliberately: without a post-hook our panel could never be shown or hidden, and
-- a dead fourth tab that swallows the player's click is worse than no tab.
--
-- CALLABILITY, not presence (#308), for all four. hooksecurefunc alone was checked
-- for presence, and a truthy non-function passes an `if` and raises at the call —
-- which lands at the one build step that had no stand-down behind it, after the
-- button is published and before numTabs and tabButton are set. `AppData.lua` is
-- desktop-written and executes as ordinary addon Lua, which is one route to such a
-- value; a co-resident addon assigning the global is the other.
local function tabMachineryAvailable()
    return type(_G.CreateFrame) == "function"
        and type(_G.PanelTemplates_SetNumTabs) == "function"
        and type(_G.hooksecurefunc) == "function"
        and type(_G.AuctionFrameTab_OnClick) == "function"
end

-- ── Sweep progress ──────────────────────────────────────────────────────────
-- Everything below reads BBB:GetScanProgress and renders it. It is the addon's
-- only live-updating text, and it says nothing about MONEY: a listing count is a
-- count of rows the scanner has walked past, and the panel's file header applies
-- here in full — no buyout, no market value, no price index, ever.

-- The idle answer, shared rather than rebuilt: every caller below only reads it.
local IDLE = { running = false }

-- The scanner's read-only accessor, defended twice. The method may be absent (all
-- three TOCs that carry this file carry Scanner.lua, but tolerating its absence is
-- cheaper than asserting it) and every caller here runs either in a timer closure
-- or inside Blizzard's own click frame.
local function scanProgress()
    if not BBB.GetScanProgress then return IDLE end
    local ok, progress = pcall(BBB.GetScanProgress, BBB)
    if not ok or type(progress) ~= "table" then return IDLE end
    return progress
end

-- A counter this surface is willing to render: whole, non-negative, and small
-- enough to be a real auction house. A FIELD THE ACCESSOR DOES NOT PUBLISH answers
-- nil here, and so does one it could not read (a getAll before the server answers, a
-- crawl before its first page) — the renderer treats both the same way, by dropping
-- that segment rather than inventing a number. NaN, an infinity and an absurdity are
-- corrupted reads and go the same way: rendering "nan of inf listings" to a player
-- is worse than rendering neither. Same posture FormatMoney takes to a gold balance
-- it cannot believe, and the ceiling is also what keeps `groupDigits` off LuaJIT's
-- exponent notation (tostring switches at ~1e15).
--
-- This decides which COUNT SEGMENTS may be printed. Whether those counts may be
-- spoken as a PERCENTAGE is a separate and shared decision — BBB:ScanSharePercent
-- in Core.lua — and both decisions read the SAME ceiling, BBB.SCAN_SHARE_MAX_COUNT
-- (published there; Core.lua loads before this file in every TOC), so the panel
-- cannot print "1,218 of 2,900" beside a percentage /bbb status refuses. Read at
-- call time with the same fallback Core seeds, so a load-order surprise degrades
-- to the identical bound rather than to a different one.
local function renderableCount(v)
    v = tonumber(v)
    local cap = BBB.StoredBound(BBB.SCAN_SHARE_MAX_COUNT, 1e9)
    if not v or v ~= v or v < 0 or v > cap then return nil end
    return math.floor(v)
end

-- Digit grouping for the listing counts, with the CLIENT's separator (#164): "1.204"
-- on a German client, "1204" on a French one, through Constants.lua's one grouping
-- rule. Not Blizzard's BreakUpLargeNumbers: this file cannot verify that symbol on
-- all three Classic flavors, while the separator it reads is a plain global string.
local function groupDigits(n)
    return BBB.GroupDigits(tostring(n))
end

-- Call one of Core's promoted formatters and accept ONLY the type this file is about
-- to render with it. Written once because the family is what matters, not the member
-- a bug report happens to reach: membership is decidable from the CALL SHAPE — a
-- cross-file read whose answer gets concatenated or `%s`/`%d`-formatted into a line
-- the body is assembled from — and every member has the same two failure modes.
--
-- The PCALL is not about losing a cell. Every one of these reads is evaluated as an
-- ARGUMENT to `setTextIfChanged(region, statusLines())`, so a raise unwinds past the
-- assignment and the body is NEVER SET: a blank panel, once a second, inside a pcall'd
-- refresh that reports nothing to anyone. One bad answer costing one line is the
-- behaviour this file wants; one bad answer costing the panel is the bug.
--
-- The TYPE CHECK is the second half, and a raise-only guard does not cover it: a
-- formatter answering with a table does not raise HERE. It raises one line later
-- inside `..` ("attempt to concatenate"), back inside the same argument position, or
-- it survives into `%s` and prints a table address to the player.
--
-- Feature detection is folded in — a missing method is not a function — but WHAT to
-- render instead is argued at each call site, because it differs per cell.
local function formatterAnswer(method, kind, ...)
    if type(method) ~= "function" then return nil end
    local ok, answer = pcall(method, BBB, ...)
    if not ok or type(answer) ~= kind then return nil end
    return answer
end

-- The same treatment for the CAPABILITY PREDICATES this file reads across the same
-- file boundary, under one rule: a predicate that is PRESENT but cannot ANSWER is
-- treated as not granting the capability. Every site lands on the conservative side of
-- that — the Scan-now button hides, the last-scan cell drops, a command the player may
-- not have goes unnamed — which is the same posture as never offering an action the
-- scanner would decline.
--
-- `whenAbsent` is a DIFFERENT question and its answer is not uniform: a file set built
-- without IsAuctionHouseScannable is a client that never had a legacy lane to shut,
-- while one built without IsScanUploadSupported cannot promise the command exists. So
-- it stays a per-call-site decision, and passing it keeps each rung's existing meaning
-- exactly — the only behaviour this helper changes is that a raise stops unwinding.
local function grants(method, whenAbsent)
    if type(method) ~= "function" then return whenAbsent end
    local ok, allowed = pcall(method, BBB)
    if not ok then return false end
    return allowed and true or false
end

-- The third member of the same family, for the IDENTITY readers this file asks the
-- client about — the data key, the upload realm, the faction. Same two failure modes
-- as formatterAnswer above and the same two halves of the answer (feature-detect +
-- pcall, then the type the caller is about to render with), differing only in what it
-- reads: Core's promoted formatters versus Constants/Bridge's own accessors, each of
-- which resolves several client globals per call and therefore has several ways to
-- throw.
--
-- These are the reads that most needed it and looked like they needed it least.
-- identityLine memoizes, so on an ordinary client the trio runs once and a raise there
-- would cost one render — but the memo is REFUSED exactly where the client cannot name
-- its realm or a Classic character has no side yet, so on those clients the trio runs
-- on EVERY 1 Hz refresh, and it is assembled into statusLines() as the argument to
-- setTextIfChanged. A raise unwinds past the assignment and the panel freezes on its
-- last living render, silently, for the session (#309).
--
-- nil for absent / raising / wrong-typed, which every call site below already has a
-- rendering for: the key falls through `tostring` and the two identity probes are
-- tested for truthiness, so an unreadable answer leaves the memo refused — which is
-- the same conservative posture `grants` takes for a predicate that cannot answer.
local function clientAnswer(method, kind)
    if type(method) ~= "function" then return nil end
    local ok, answer = pcall(method, BBB)
    if not ok or type(answer) ~= kind then return nil end
    return answer
end

-- The share of the sweep, from Core's SHARED rule — the same call /bbb status
-- makes, so the two surfaces cannot disagree about the same sweep in the same
-- second. Feature-detected like every other promoted formatter this file reads
-- (CollectionStatusText, ScanAgeText): a file set without it renders the
-- indeterminate line, which is a complete surface on its own.
--
-- The rule itself lives in Core.lua and is stated there: FLOOR, never round (2,899
-- of 2,900 listings is not the end); nil whenever a percentage would be a claim we
-- cannot make — an unreadable total, an auction house with nothing in it, or a
-- corrupted reading; and `seen` past `total` clamped, because a page can land after
-- the server revised the total and 103% is worse than a pause at 100%.
--
-- A NUMBER, because the percentage reaches `%d`, which prints a table address rather
-- than raising. And this one sits FURTHER outside the protection than the rest: two of
-- its call sites are `pcall(refreshIndicator, p, sharePercent(p))`, where the argument
-- is evaluated before the pcall it looks like it is inside of.
local function sharePercent(p)
    return formatterAnswer(BBB.ScanSharePercent, "number", p)
end

-- What the sweep that just ENDED did, in one sentence, or nil when there is nothing
-- to say. TWO accessors, both feature-detected like every other promoted formatter
-- this file reads: the RECORD is Scanner's (GetLastScanOutcome) and the SENTENCE is
-- Core's (ScanOutcomeText, the fourth promotion — /bbb status renders it too, off
-- the same record, so the two surfaces cannot drift about a verdict).
--
-- pcall for the reason scanProgress has one: this runs inside a timer closure or
-- inside Blizzard's own click frame, and a raise in either place is swallowed
-- somewhere the player will never see it while the surface stays frozen.
--
-- The RECORD comes back beside the sentence. It is read here either way, and the
-- band's second line is a claim about what the sweep DID rather than about what it
-- can be described as — see outcomeCaptured, which is the caller that wanted it.
local function outcomeText()
    if not (BBB.GetLastScanOutcome and BBB.ScanOutcomeText) then return nil end
    local ok, outcome = pcall(BBB.GetLastScanOutcome, BBB)
    if not ok then return nil end
    local rendered, text = pcall(BBB.ScanOutcomeText, BBB, outcome)
    if not rendered or type(text) ~= "string" then return nil end
    return text, outcome
end

-- Did the sweep that just settled put something where a reload can bank it?
--
-- THE RECORD ANSWERS, never the existence of a sentence. ScanOutcomeText returns a
-- non-nil sentence for the three StoreExport refusals it names — "kept-better",
-- "no-clock", "identity" — and for a sweep that read nothing, so a hint keyed on
-- "there is a verdict" printed "press Sync now to save it" directly under a
-- sentence saying the write had been refused.
--
-- ScanCaptureText's gate, on the one field this surface is allowed to read.
-- Core's chat renderer refuses the same record on two counts — `stored`, then a
-- listing count that is nil or zero — and its docstring states the rule for both:
-- "a refused write, an unusable count and an empty auction house all answer nil:
-- there is nothing to announce". Chat and this panel render ONE record through TWO
-- renderers, and a second rule here is exactly how the two would come to disagree
-- about one sweep, which is the drift every promotion this file reads exists to
-- stop.
--
-- The count half is DELIBERATELY not re-derived, and not merely because it is
-- redundant. It is UNSPELLABLE here: the record's row field is spelled the way the
-- price index's own accessor is, and test_locales treats that spelling anywhere in
-- this file as a price token — the severed surface may not name one. It is
-- redundant as well, twice over: Scanner's two finishers both guard their
-- StoreExport call on having read at least one row, so a stored export always
-- carries a count; and a record whose count Core could not measure never reaches
-- this function at all, because ScanOutcomeText answers nil for it and the caller
-- takes the idle arm instead.
--
-- NOT a claim that pressing the button would be wasted: a reload flushes every
-- pending SavedVariable this addon holds, characters and gold and a prior export
-- included. It is a claim about the word "it" — the sentence points at the scan the
-- band above is describing, and that scan is the one that was refused.
local function outcomeCaptured(outcome)
    return (type(outcome) == "table" and outcome.stored) and true or false
end

-- The panel's line. Assembled from the segments that are actually knowable, so a
-- missing field costs its own segment and nothing else:
--
--   scanning — 42% · 1,218 of 2,900 listings            (a sweep it can measure)
--   scanning — page 3 · 1,204 listings so far           (total unreadable)
--   scanning — 100% · 3,100 listings so far             (a count past the total)
--   scanning — no listings to read                      (an empty auction house)
--   scanning — reading what the auction house sent      (a download being resolved)
--   scanning — starting the listing again               (the counts were zeroed)
--   scanning — waiting for the auction house to answer  (nothing readable yet)
--
-- and the same segments under a different wrapper for each of the three states that
-- change what the numbers MEAN rather than what they are — a crawl stepped aside for
-- a query it did not issue, a client refusing to take another query, and a sweep
-- carrying an earlier visit's pages:
--
--   another search is running — 42% · 1,218 of 2,900 listings
--   another search is running — the scan carries on by itself
--   can't query the auction house — 33% · 2 of 6 listings
--   continuing an earlier scan — 42% · 1,218 of 2,900 listings
--
-- Those distinctions are the whole reason this line was rewritten. Each pair of
-- states used to render the IDENTICAL string: a scan starved by a second
-- auction-house addon read exactly like a healthy one waiting on a slow server, a
-- crawl the client kept refusing held a frozen percentage that read like a working
-- sweep, and a resumed crawl presented its predecessor's pages as this visit's
-- progress. Every discriminator here — `yielded`, `waiting`, `phase`, `resumed`,
-- `restarts` — is the SCANNER's own (GetScanProgress), never a guess made here.
-- `percent` is passed IN rather than computed here. ScanSharePercent is pure over
-- its argument, so the three call sites that used to ask for it independently
-- (this line, the bar, the header indicator) were guaranteed the same answer by
-- construction — but they asked three times per tick, and the comment claiming one
-- computation behind all three was true of the VALUE and not of the evaluation.
-- ONLY the wrapper changes. Every segment rule in progressLine below — floor-never-
-- round, drop-don't-invent, "of" against "so far", singular at one, the page number
-- suppressed beside a percentage — is the same on every branch, so a player watching
-- the counts move does not also watch them change shape.
--
-- FOUR WRAPPERS, in falling order of "why is this not moving", and the first two are
-- mutually exclusive by construction rather than by this precedence: waitingReason
-- tests the yield window BEFORE the client's gate (Scanner.lua), so a stepped-aside
-- crawl never reports "throttle".
--
--   * the step-aside, which names no culprit the API cannot identify;
--   * the client's own query gate, which spends no budget and has no give-up — only
--     the auction house closing ends it — so a crawl held a frozen
--     "33% · 2 of 6 listings" for as long as the client kept refusing,
--     indistinguishable from a working sweep. The sentence echoes the refusal
--     /bbb scan already prints for the same gate;
--   * a RESUMED crawl, whose counts begin at an earlier visit's checkpoint —
--     "scanning — 42% · 1,218 of 2,900 listings" implied every one of those was read
--     in the last few seconds. It ranks below the two hold-ups because they answer a
--     question the player is asking now and this one answers where the numbers came
--     from; the provenance returns the moment the hold-up ends.
--
-- A FUNCTION rather than the tail of progressLine, because the sprint and the
-- whole-market wait build their own segments and return early: a wrapper reachable
-- from only one of three exits is a wrapper that silently stops applying.
-- How long the client's query gate must have been refusing us CONTINUOUSLY before the
-- panel says so.
--
-- The scanner publishes `waiting == "gate"` truthfully and continuously, and on an
-- ordinary client that state is true dozens of times a minute: the gate shuts after
-- every single query and reopens a fraction of a second later. A surface that renders
-- the reason directly therefore tells the player "can't query the auction house"
-- during a sweep that is working perfectly — which is the exact complaint the field
-- report made, and it trains the player to ignore the sentence for the one time it
-- matters. Accuracy at the wrong time scale is noise.
--
-- TWO SECONDS is two ordinary page cycles at the shipped SCAN_PAGE_INTERVAL, and the
-- same order as the scanner's own shortest stand-down (SCAN_ADDON_YIELD, 1.5 s) — i.e.
-- taken from this addon's own scale rather than from anyone else's. Below it, the
-- ordinary sentence stands and nothing is hidden: the counts, the page and the
-- percentage all keep rendering, because the sweep really is fine.
--
-- HYSTERESIS IN THE RENDERER, never in the state machine: GetScanProgress goes on
-- publishing the truth every second, and this decides when it is worth saying.
local GATE_NOTICE_SECONDS = 2

local function wrapProgress(p, body)
    if p.yielded then
        return BBB.FormatLabel("AH_TAB_SCAN_YIELD", "Another search is running: %s", body)
    end
    if p.waiting == "gate" and (tonumber(p.gateRefusedFor) or 0) >= GATE_NOTICE_SECONDS then
        return BBB.FormatLabel("AH_TAB_SCAN_THROTTLE",
            "Can't query the auction house: %s", body)
    end
    if p.resumed then
        return BBB.FormatLabel("AH_TAB_SCAN_CONTINUE",
            "Continuing an earlier scan: %s", body)
    end
    return BBB.FormatLabel("AH_TAB_SCAN_LINE", "Scanning: %s", body)
end

local function progressLine(p, percent)
    local seen, total, pages =
        renderableCount(p.seen), renderableCount(p.total), renderableCount(p.pages)
    local segments = {}
    -- TWO STATES WHERE THE PERCENTAGE IS TRUE AND USELESS, and they are the first
    -- seconds of every visit on a large realm. A hundred-thousand-listing auction
    -- house is at 0% for the whole opening sprint and stays there while the scan waits
    -- for the whole-market download it then asks for — so the line the owner
    -- photographed read "scanning — 0% · 350 of 135,780 listings", which is an
    -- accurate rendering of a scan a player reads as broken. What is worth saying in
    -- those seconds is what has actually been read, which is both true and the number
    -- their next reload banks.
    --
    -- The wrappers below are deliberately still reached: a sprint the player
    -- interrupted is "another search is running — page 7 · 350 listings this visit",
    -- which is the same sentence about the same thing.
    local visit = renderableCount(p.visitSeen)
    if p.waiting == "download" then
        -- ONE SEGMENT, and no count beside it. This row is 440 px with word wrap OFF
        -- (see the FontString's SetWidth below), which the suite's own ceiling puts at
        -- 71 glyphs — and the widest wrapper this body can take costs 32 of them
        -- ("can't query the auction house — "). A count segment plus a hedged sentence
        -- measured 100 and truncated mid-word in game, so the hedge the sentence
        -- existed for was the part the player never saw. The count is on the header
        -- indicator, which is up on every auction-house tab and has room for it.
        segments[#segments + 1] = label("AH_TAB_SCAN_DOWNLOAD",
            "asking for the whole listing at once")
        return wrapProgress(p, table.concat(segments, " · "))
    end
    if p.sprinting then
        if pages and pages > 0 then
            segments[#segments + 1] = BBB.FormatLabel("AH_TAB_SCAN_PAGE", "page %d", pages)
        end
        -- A count of ZERO is not a thing to say: a sprint that has banked nothing yet
        -- is exactly the state the ladder below has sentences for — the sweep is
        -- waiting, or it began the listing again — and "0 listings this visit" would
        -- displace every one of them with a number that names no cause.
        if visit and visit > 0 then
            segments[#segments + 1] = visit == 1
                and BBB.FormatLabel("AH_TAB_SCAN_VISIT_ONE", "%s listing this visit",
                    groupDigits(visit))
                or BBB.FormatLabel("AH_TAB_SCAN_VISIT", "%s listings this visit",
                    groupDigits(visit))
        end
        if #segments > 0 then
            return wrapProgress(p, table.concat(segments, " · "))
        end
    end
    -- The theme's accent, the colour the bar under this line fills in (one accent, used
    -- twice), through the window's palette; Blizzard's NORMAL_FONT_COLOR gold where
    -- the palette did not load, which is what this segment always was. It wraps a NEW
    -- substring by itself: the body's lines are pinned verbatim by tests, and a colour
    -- code inside one of those would break the pin.
    if percent then
        local digits = ("%d%%"):format(percent)
        local painted = nil
        if type(BBB.PaletteText) == "function" then
            local ok, text = pcall(BBB.PaletteText, "token", "accent", "ffd100", digits)
            if ok and type(text) == "string" then painted = text end
        end
        segments[#segments + 1] = painted or ("|cffffd100" .. digits .. "|r")
    end
    -- The page number is the state machine's own bookkeeping, and a player acts on
    -- the percentage rather than on it. It earns its place in exactly one state: an
    -- unreadable total, where it is the only proof the sweep is moving at all.
    -- Dropped beside a percentage, and dropped on an empty auction house, where
    -- "page 1" would be the only figure standing beside "no listings to read" — a
    -- page count for a market with nothing on it.
    if not percent and total ~= 0 and pages and pages > 0 then
        segments[#segments + 1] = BBB.FormatLabel("AH_TAB_SCAN_PAGE", "page %d", pages)
    end
    -- `seen <= total` deliberately: an OVERRUN falls through to the "so far" phrasing
    -- below rather than rendering "3,100 of 2,900 listings", which reads as a broken
    -- counter beside a percentage already clamped to 100 — the line would claim to be
    -- finished and to have more to read in one breath. Every number the scanner
    -- reported is still on screen either way; only the phrasing that cannot
    -- contradict itself is chosen. Singular at one on both arms, under the rule
    -- Core's ListingPhrase states.
    if seen and total and total > 0 and seen <= total then
        segments[#segments + 1] = total == 1
            and BBB.FormatLabel("AH_TAB_SCAN_OF_ONE", "%s of %s listing",
                groupDigits(seen), groupDigits(total))
            or BBB.FormatLabel("AH_TAB_SCAN_OF", "%s of %s listings",
                groupDigits(seen), groupDigits(total))
    elseif total == 0 and (seen or 0) == 0 then
        -- A READ total of zero is an empty auction house, not an unknown one. It is
        -- also the one running state with no fill to claim, which is why the bar
        -- hides itself here rather than sit at 0% (refreshProgress).
        --
        -- Guarded on `seen` as well, because the first arm above requires
        -- `total > 0`: a non-zero count beside a zero total would otherwise fall in
        -- here and print "no listings to read" over listings the scanner had
        -- reported reading. Today's scanner never produces that pair, and the
        -- panel's posture everywhere else is drop-don't-contradict — so the pair
        -- falls through to the "so far" phrasing that already exists for a count
        -- with no total to measure it against.
        segments[#segments + 1] = label("AH_TAB_SCAN_EMPTY", "no listings to read")
    elseif seen and seen > 0 then
        segments[#segments + 1] = seen == 1
            and BBB.FormatLabel("AH_TAB_SCAN_SEEN_ONE", "%s listing so far",
                groupDigits(seen))
            or BBB.FormatLabel("AH_TAB_SCAN_SEEN", "%s listings so far",
                groupDigits(seen))
    end
    if #segments == 0 then
        -- The no-segments fallback, and the ONE place the states have to say
        -- genuinely different things: with nothing readable yet, the wrapper alone
        -- would leave "another search is running —" trailing into nothing.
        --
        -- A LADDER, most specific first, and the top two rungs are the sentences the
        -- scanner published `phase` and `restarts` for:
        --
        --   * READING is the getAll readiness probe. `seen` and `total` are both
        --     gated on the extract phase, deliberately, so a real total beside a zero
        --     `seen` cannot render as a definite "0%" — which leaves no segments at
        --     all, and the bottom rung is the one sentence that is FALSE here:
        --     "waiting for the auction house to answer", over a download that has
        --     already landed and is being resolved row by row. Seconds of wall clock
        --     on a large listing, at the start of the first sweep of a visit.
        --   * RESTARTED is the regression's explanation. A restart zeroes `seen`,
        --     `pagesSeen` and the total together, so the line collapses to exactly
        --     this fallback and the bar vanishes; without the rung, a counter the
        --     player watched climb drops to nothing with no sentence naming why.
        --     Fallback-only on purpose: once the sweep is counting again the
        --     regression is over, and a clause keyed on a CUMULATIVE count would sit
        --     on the line for the rest of the visit.
        --   * Stepped aside, the honest sentence is that the player need do nothing;
        --     otherwise it is that we are waiting on the auction house.
        local restarts = renderableCount(p.restarts)
        if p.phase == "reading" then
            segments[1] = label("AH_TAB_SCAN_READING", "reading what the auction house sent")
        elseif restarts and restarts > 0 then
            segments[1] = label("AH_TAB_SCAN_RESTARTED", "starting the listing again")
        elseif p.yielded then
            segments[1] = label("AH_TAB_SCAN_YIELD_WAIT", "the scan carries on by itself")
        else
            segments[1] = label("AH_TAB_SCAN_WAIT", "waiting for the auction house to answer")
        end
    end
    return wrapProgress(p, table.concat(segments, " · "))
end

-- ── The bar's own fill: a PHASE model, not a row ratio ──────────────────────────
--
-- The bar and the line's percentage answer two different questions, and conflating
-- them is what made the bar read as broken on a megarealm. The LINE's percentage is a
-- claim about the market — "how much of this listing has been read" — and Core's
-- ScanSharePercent is right to withhold it whenever it would be read as the opposite
-- of what is happening. The BAR is an instrument: its job is to show that something is
-- happening and roughly how far into it we are, and a bar that is hidden for the first
-- two hundred seconds of a visit and then appears at zero fails that job completely,
-- however defensible each of its two states is on its own.
--
-- So the fill is bought with PHASES, in the visit the player is actually present for:
--
--   * the query is out and nothing has come back    →  a small, visible fill
--   * the auction house answered                    →  BAR_ANSWERED
--   * from there, row progress:
--       inside the sprint, against SCAN_SPRINT_ROWS — the allowance a visit actually
--       spends, which reaches its end in the ten seconds most visits last;
--       after it, Core's share itself, against min(SCAN_MAX_ROWS, listingsTotal) —
--       the CAP-HONEST denominator, so full means "this sweep's slice is done; it
--       carries on next visit" rather than a quarter of a bar nobody can explain —
--       drawn at the percentage the line prints, never re-anchored above it.
--
-- VISIT-SCOPED INPUTS, which is also what stops a restart from blanking the bar: a
-- restart puts listingsTotal back to nil and the counts back to zero (Scanner.lua's
-- pagedTick), and `visitSeen` — how long the player has been standing at the
-- auctioneer reading listings — is untouched by it.
--
-- PRESENTATION ONLY. Nothing here reaches back into the scanner, and GetScanProgress
-- goes on publishing raw truth; this file decides how to draw it.
local BAR_ASKED = 0.06
local BAR_ANSWERED = 0.20

-- `percent` is Core's shared share for this same sweep — the number the LINE prints,
-- computed once by the caller and passed in rather than re-derived here. See the
-- post-sprint arm for why that matters twice over.
local function barFill(p, percent)
    if not p.running then return nil end
    local seen = tonumber(p.seen) or 0
    local visit = tonumber(p.visitSeen) or 0
    local pages = tonumber(p.pages) or 0
    local total = tonumber(p.total)
    -- A READ total of zero is an empty auction house: the one running state with
    -- nothing to claim a fill over, and the line says so in words (AH_TAB_SCAN_EMPTY).
    if total == 0 and seen == 0 then return nil end
    -- Has anything at all come back yet? Any one of these is the auction house having
    -- answered us: a readable total, a banked page, a row read this visit.
    if not (total or pages > 0 or visit > 0) then return BAR_ASKED end
    local share = 0
    if p.sprinting then
        -- THE SCANNER'S OWN ALLOWANCE, published beside the count it bounds
        -- (GetScanProgress().sprintRows), never a second copy of its shipped default
        -- kept here: two literals for one tunable agree today and drift silently the
        -- day either moves. A scanner that does not publish it leaves the fill at the
        -- answer-landed anchor below, which is the same conservative answer this file
        -- gives every other reading it cannot take.
        local allowance = tonumber(p.sprintRows) or 0
        if allowance > 0 then share = visit / allowance end
    else
        -- CORE'S SHARE, not a second copy of the arithmetic. That rule has to decide
        -- which numerator belongs to which denominator — SCAN_MAX_ROWS bounds RETAINED
        -- rows while the raw listing count is what the realm total measures, and the
        -- export filter drops every bid-only, itemless and sub-1c-per-unit listing in
        -- between — and a panel that re-derived it got that wrong once already (the bar
        -- filled while the crawl was still querying). One rule, in Core, for the line
        -- and the bar alike.
        --
        -- This file also may not so much as NAME the retained-row field: it is the
        -- severed surface, and `test_locales`'s panel guard holds that line. Taking the
        -- decided share is what keeps the arithmetic right without reaching for it.
        --
        -- nil is a share Core will not speak (nothing banked yet, or no honest
        -- denominator), which leaves the fill at the answer-landed anchor below — the
        -- bar's own claim, and a weaker one than a percentage.
        --
        -- A SHARE CORE DID SPEAK IS THE FILL, UNANCHORED. The line prints this very
        -- number beside the bar, and a bar anchored at BAR_ANSWERED drew "30%" as 44% of
        -- its track — two readings of one sweep on one row. The phase anchors are for
        -- the phases the line has no percentage for (asked, answered, the sprint, the
        -- download wait, a restart); once it has one, the bar shows the same number.
        local known = tonumber(percent)
        if known ~= nil and known == known then
            share = known / 100
            if share < 0 then share = 0 end
            if share > 1 then share = 1 end
            return math.floor(share * 1000 + 0.5) / 1000
        end
    end
    -- Defensive on both ends: a corrupted count must not paint a bar past its track or
    -- behind its start, and NaN fails `share == share`.
    if share ~= share or share < 0 then share = 0 end
    if share > 1 then share = 1 end
    -- ROUNDED to a thousandth, which is finer than the bar's own track can express and
    -- coarser than binary floating point's noise: 0.2 + 0.8 * 0.5 is 0.6000000000000001
    -- otherwise, and a fill that differs from the number this file computed by an
    -- invisible amount is a value nothing can assert about.
    return math.floor((BAR_ANSWERED + (1 - BAR_ANSWERED) * share) * 1000 + 0.5) / 1000
end

-- The indicator's line. One glance, from across the auction house's own header, so
-- it carries the percentage or nothing at all — never a page number, never a count.
--
-- Both forms NAME THE ADDON. This frame sits inside BLIZZARD's window, is up on
-- every auction-house visit with collection on, and is the only surface of ours
-- most players ever meet — so an unattributed live counter there is
-- indistinguishable from the five other addons a Classic player runs. The
-- lowercase "bbb" and the gold on the percent are argued in Locales/enUS.lua; the
-- extra ~22 px grows leftward into ~100 px of measured clearance (see the geometry
-- block below buildIndicator) and stays inside the existing 180-px box.
-- FOUR forms, not two, and the pair that is new is the step-aside. `p.yielded` is the
-- scanner's own discriminator, the panel's line has branched on it since the yield
-- wrapper landed, and /bbb status prints "another search is running" — the indicator
-- was the one live surface that did not. Inside a yield window the crawl stops
-- advancing, so the percentage simply FROZE here with no explanation, and a scan
-- starved by a second auction-house addon read exactly like a healthy one waiting on
-- a slow server. That is the defect the wrapper exists to fix, and it had been
-- applied to the surface a player must open a tab to see and not to this one.
--
-- "paused" rather than a culprit — Scanner.lua's OnForeignAuctionQuery states why
-- no surface may name one.
local function indicatorLine(p, percent)
    if p.yielded then
        if percent then
            return BBB.FormatLabel("AH_TAB_SCAN_SHORT_YIELD",
                "bbb scan: |cffffd100%d%%|r paused", percent)
        end
        return label("AH_TAB_SCAN_BUSY_YIELD", "bbb scan paused")
    end
    if percent then
        return BBB.FormatLabel("AH_TAB_SCAN_SHORT", "bbb scan: |cffffd100%d%%|r", percent)
    end
    -- A COUNT where the percentage would be a true and useless zero: the opening
    -- sprint, and the wait for the whole-market download that follows it. On a
    -- hundred-thousand-listing realm those are the first seconds of every visit, and
    -- "bbb scanning..." for all of them is the indicator saying nothing while the
    -- number a player actually gets is climbing. Still one glance and still no page
    -- number — the count is the same figure the panel's line carries, so the two
    -- surfaces cannot disagree about the same sweep.
    if p.sprinting or p.waiting == "download" then
        local visit = renderableCount(p.visitSeen)
        if visit and visit > 0 then
            return BBB.FormatLabel("AH_TAB_SCAN_SHORT_COUNT",
                "bbb scan: |cffffd100%s|r", groupDigits(visit))
        end
    end
    return label("AH_TAB_SCAN_BUSY", "bbb scanning...")
end

-- SetText only when the string actually moved. A FontString re-layout is not free
-- and this panel re-rendered its whole body once a second for as long as a player
-- left the tab open — which, during a paged crawl on a large realm, is thirteen to
-- twenty minutes of re-laying-out eight wrapped lines that had not changed a byte.
--
-- The RENDERED string is what is compared, colour escapes included: comparing an
-- input would swallow a change that is only a colour, and this panel's verdict says
-- one of its two states in exactly that way.
-- Kept in a WEAK-KEYED table beside the regions rather than as a field ON them: the
-- panel's regions live for the session either way, and a private record is one fewer
-- name written onto a Blizzard widget we did not create the metatable for.
local lastRendered = setmetatable({}, { __mode = "k" })

-- The WRITE first, the memo after (#309). The memo is what suppresses a redundant
-- SetText, so recording it before the write means a raising region leaves
-- `lastRendered` claiming a string that was never drawn — and the next refresh
-- computing the same string then skips it, so the panel holds the previous text for
-- ever while the render count keeps climbing. That is the one genuine false-health
-- shape for panel.bodyRenders, and it costs nothing to remove: nothing in this addon
-- hardens SetText today, and with the order this way round a write that did not land is
-- simply retried on the next tick.
local function setTextIfChanged(region, text)
    text = text or ""
    if lastRendered[region] == text then return end
    region:SetText(text)
    lastRendered[region] = text
end

-- ── Panel content ───────────────────────────────────────────────────────────

local function scannerEnabled()
    -- Through Bridge:ProfileTable, the one reader of this section (#300). It answers
    -- nil for BOTH corruptions this cell can meet, which the copy that used to live
    -- here answered only one of: AceDB's copyDefaults leaves a pre-existing truthy
    -- non-table `scanner` uncoerced, and the SECTION above it raises while it is
    -- being evaluated. That raise mattered here more than anywhere: this cell is
    -- assembled into statusLines(), evaluated as the ARGUMENT to setTextIfChanged, so
    -- it unwound past refreshPanel's render count and froze the whole panel.
    local sc = BBB.ProfileTable and BBB:ProfileTable("scanner")
    if not sc then return nil end
    return sc.enabled and true or false
end

-- The characters-tracked cell, through Core's SEVENTH promotion rather than the copy
-- that used to live here. The copy and /bbb characters' had ALREADY produced two
-- different answers to one question — this panel type-guarded the table and said
-- "characters tracked: unknown" where the printer did `or {}` and said "0" — and the
-- promoted version carries the qualifier neither had: with market consent granted
-- and character consent withheld the count sat under a green verdict for the life of
-- the install with nothing naming the closed axis.
--
-- A LINE OF ITS OWN HERE, where /bbb status joins the same words after " · " and
-- /bbb characters prints them after the addon's name: so the copy stays lower case and
-- the cell opens on a capital at the draw, through the kit's one raise
-- (`UI.OpenOnCapital`), as Cancel scan's state view raises its spliced reasons.
local function characterSummary()
    if not BBB.CharacterSummaryText then return nil end
    local ok, text = pcall(BBB.CharacterSummaryText, BBB)
    if not ok or type(text) ~= "string" then return nil end
    local kit = BBB.UI
    if type(kit) == "table" and type(kit.OpenOnCapital) == "function" then
        local okRaise, raised = pcall(kit.OpenOnCapital, text)
        if okRaise and type(raised) == "string" then text = raised end
    end
    return text
end

-- PCALL THE CALL, not the result — Bridge:GlobalTable's own docstring states the rule
-- and names the readers that already keep it ("every slash handler reading it pcalls
-- the call rather than the result"). The SECTION itself can be the scalar, and AceDB's
-- copyDefaults raises while `self.db.global` is being EVALUATED, one call too early for
-- any `type` guard on the answer; because it never rawsets, it raises on every access
-- rather than once. Both readers below are reached from holdingsLines(), which is
-- evaluated as the ARGUMENT to setTextIfChanged — the same unwind path scannerEnabled()
-- names above and #309 hardened nothingConsented() and identityLine() against. This is
-- Collectors.lua's globalSection, three lines, for the same reason.
local function globalSection(name)
    if not BBB.GlobalTable then return nil end
    local ok, section = pcall(BBB.GlobalTable, BBB, name)
    if ok and type(section) == "table" then return section end
    return nil
end

-- THIS character's record, or nil. The one table the two cells below read, fetched
-- once: `chars[key]` is a disk-loaded structure and both the auction ledger and the
-- gold cell hang off it.
local function myCharacter()
    local chars = globalSection("characters")
    if not chars then return nil end
    local key = BBB.GetCharacterKey and BBB:GetCharacterKey()
    return key and type(chars[key]) == "table" and chars[key] or nil
end

-- How many of the player's OWN auction rows this install is holding, or nil when
-- there is no ledger to report. A COUNT of rows walked past, never a value out of
-- one: the entries carry the player's buyout and bid, and rendering either would put
-- money on this panel for the first time — see the file header and
-- test_auction_tab's the_selected_task_renders_no_price_before_a_search, the
-- successor of the retired the_panel_never_renders_a_price, which loads a ledger with
-- distinctive buyout digits and asserts they never reach any surface;
-- the_idle_panel_renders_no_value plants the same ledger over the idle band.
--
-- The completeness ladder ("3 of 42 listings" / "500+ listings") is Collectors.lua's
-- promoted BBB:AuctionCompletenessText — shared verbatim with /bbb characters and the
-- desktop's holdings::auction_completeness, so this cell renders it rather than
-- keeping a second copy of the rungs. Feature-detected because the ladder lives in a
-- collectors file: a harness profile (or a failed load) without it still gets the
-- count-only form, which is also why AH_TAB_AUCTIONS survives as the fallback key.
-- Either way the cell stays a COUNT — the ladder's every rung is row arithmetic.
local function ownedAuctionLine(me)
    local ledger = me and me.auctions
    if type(ledger) ~= "table" or type(ledger.entries) ~= "table" then return nil end
    -- pcall'd and TYPE-CHECKED, like the panel's other cross-file cells, and this one
    -- is read over the same disk-loaded ledger the guard above type-checks. A raise
    -- unwinds out of holdingsLines — which is evaluated as the ARGUMENT to
    -- setTextIfChanged, so it takes the progress band and the button block with it —
    -- and a non-string answer goes straight through the `%s` below as a table address.
    -- Both degrade to the count-only rung, which is exactly what an ABSENT ladder
    -- already gets: one rung lost, never the column.
    local held = formatterAnswer(BBB.AuctionCompletenessText, "string", ledger)
    if held then
        return BBB.FormatLabel and BBB.FormatLabel("AH_TAB_AUCTIONS_HELD", "Your auctions: %s", held)
            or nil
    end
    local stored = #ledger.entries
    return BBB.FormatLabel and BBB.FormatLabel("AH_TAB_AUCTIONS", "Your auctions: %d stored", stored)
        or nil
end

-- How many realms' Black Market snapshots are held. Gated on the FILE existing
-- (BlackMarket.lua ships only in the Mists and Mainline TOCs, and only Mists carries
-- this panel), never on a printer or a consent flag: the count describes what is
-- stored, and a client that captured under an older consent still holds it.
local function blackMarketLine()
    if not BBB.InitBlackMarket then return nil end
    local bmah = globalSection("bmah")
    if not bmah then return nil end
    local n = 0
    for _ in pairs(bmah) do n = n + 1 end
    if n == 0 then return nil end
    if not BBB.FormatLabel then return nil end
    -- SINGULAR AT ONE, which is the rule Core.lua states canonically for every
    -- surface in this addon and which /bbb status already renders off THIS table
    -- (CMD_STATUS_BMAH_ONE / _MANY). One realm's snapshot is the commonest holding
    -- there is — it is what a player has after their first visit to a Black Market
    -- auctioneer — and this cell answered it with "Black Market: 1 markets" while the
    -- slash command, over the same table in the same session, said "1 market". The
    -- panel already obeys the rule for its own listing counts (AH_TAB_SCAN_OF_ONE,
    -- AH_TAB_SCAN_SEEN_ONE); the branch is Core's own, spelled the same way.
    return n == 1 and BBB.FormatLabel("AH_TAB_BMAH_ONE", "Black Market: %d market", n)
        or BBB.FormatLabel("AH_TAB_BMAH", "Black Market: %d markets", n)
end

-- The desktop helper's own heartbeat, dimmed, beside the diagnostic identity. The
-- panel's single hardest question for a player is whether the desktop app is
-- actually talking to this install, and APP_INFO has carried the answer into memory
-- since the bridge existed (Bridge.lua stores it as BBB.appInfo) with nothing
-- displaying it.
--
-- THE VERSION ONLY. `lastSync` is documented desktop-side as PRICE freshness — the
-- last successful network price pull — and a policy-only rewrite deliberately
-- carries the previous file's value forward, so an age rendered from it would be a
-- line that lies during exactly the consent change a player is trying to diagnose.
-- The value is UNTRUSTED, and this is the one cell on the panel that renders a
-- string the desktop wrote rather than a number this addon counted. BBB.appInfo is
-- assigned verbatim from AppData.lua, which Core.lua's own header calls "arbitrary
-- Lua executed in the addon sandbox" — so an appVersion of
-- `1.2.0|r|cffff0000BUY GOLD|Hitem:…|h[click]|h` renders coloured text and a
-- clickable hyperlink inside our frame, and an unbounded one runs the row off the
-- column. Same rule the slash handler applies to a typed token, through the same
-- shared helper (BBB.SafeEcho): strip every `|`, then cap.
--
-- A version that is NOTHING BUT escapes strips to empty, and an empty string is not
-- a version — the cell drops rather than rendering "desktop app v".
local function appVersionLine()
    local info = BBB.appInfo
    if type(info) ~= "table" then return nil end
    local version = info.appVersion
    if type(version) ~= "string" or version == "" then return nil end
    -- FAIL CLOSED, unlike this file's other feature detects: those drop a decoration
    -- when a helper is absent, and this one drops the only thing standing between an
    -- attacker-writable string and our frame. No sanitizer, no cell.
    if type(BBB.SafeEcho) ~= "function" then return nil end
    version = BBB.SafeEcho(version)
    if version == "" then return nil end
    return "|cff9d9d9d"
        .. BBB.FormatLabel("AH_TAB_APP_VERSION", "desktop app v%s", version) .. "|r"
end

-- Has NOTHING been consented — the state a fresh install is in, and the one whose
-- verdict names an app the player may not have?
--
-- The three predicates are the ones Core's own first consent rung ORs together, read
-- here rather than promoted, and that is a deliberate line: this is one CONDITION,
-- not a copy of the five-rung ladder. Nothing here re-derives an order and nothing
-- here re-words a sentence, which are the two things the promotions exist to stop.
-- The outer three-way presence guard stays EXACTLY as it was: it decides the ABSENT
-- case, and "a file set that publishes none of these predicates does not get told it
-- has consented to nothing" is its current and correct meaning. Only the three CALLS
-- move, onto the `grants` helper forty lines up that sibling scanLaneShut() already
-- uses with a verbatim-applicable rationale (#309). All three route through Bridge's
-- policy(self) -> self.appInfo, an AppData.lua-written table, so a raise is reachable
-- — and this function is assembled into the VERDICT, the panel's first block, so the
-- raise unwound past setTextIfChanged before a single SetText and froze the whole
-- panel on its last living render, once a second, silently.
--
-- `whenAbsent = false` per site is INERT under the outer guard (a nil method cannot
-- reach these lines), so no rung's meaning moves: the only behaviour that changes is
-- that a raise now reads as "this axis grants nothing" instead of taking the panel.
local function nothingConsented()
    if not (BBB.MarketCollectionConsented and BBB.CharacterCollectionAllowed
        and BBB.LocalGoldCaptureAllowed) then
        return false
    end
    return not (grants(BBB.MarketCollectionConsented, false)
        or grants(BBB.CharacterCollectionAllowed, false)
        or grants(BBB.LocalGoldCaptureAllowed, false))
end

-- Is the SCAN lane shut — i.e. would StartScan refuse this client outright? The
-- three predicates are Scanner.lua's own refusal gates in its own order
-- (legacyAuctionClient, then region + ScanSweepAllowed, the scan-permission seam:
-- MarketCollectionConsented AND IsScanUploadSupported, or an install running without
-- the desktop app on that same capability), so the button below cannot offer an
-- action the scanner would decline.
--
-- Deliberately NOT the whole of BBB:ScanStatusText. That ladder's last rung is the
-- automatic crawl's switch, which is a PREFERENCE and not a closed lane: a manual
-- /bbb scan — and this button — still run with it off.
--
-- Both rungs go through `grants` because this function is called from OUTSIDE any
-- protection twice — the Scan-now button's refresh and the panel's own — so a raise
-- in either predicate took the whole body with it rather than shutting the button.
local function scanLaneShut()
    if not grants(BBB.IsAuctionHouseScannable, true) then return true end
    if not grants(BBB.ScanSweepAllowed, true) then return true end
    return false
end

-- Is this install running WITHOUT the desktop app (Bridge.lua `IsStandalone`)? Read
-- through `grants` like every other cross-file predicate here, and absent means no: a
-- file set without the accessor is one that predates the mode.
local function standalone()
    return grants(BBB.IsStandalone, false)
end

-- A NEUTRAL auction house (Booty Bay, Gadgetzan, Everlook) is a small market of its
-- own that no export key can hold, so the scanner stands its crawl down there — on the
-- manual path too, with a sentence it prints to chat, behind this window. The panel
-- says the same sentence where the player is looking instead of offering a press the
-- crawl will refuse. The scanner's own fail-safe reading, never re-derived: true only
-- on a positive neutral deposit rate no auctioneer contradicts, and false for an
-- absent or raising predicate, which is the panel as it always was.
local function neutralHouse()
    return grants(BBB.IsNeutralAuctionHouse, false)
end

local function neutralText()
    return label("SCANMSG_NEUTRAL_HOUSE", "This is a neutral auction house, a market of its own that this"
        .. " addon does not scan. Use your faction's auction house.")
end

-- Would Sync now be REFUSED if it were pressed right now? Exactly one state does it,
-- and it is Core's own first rung: RequestSync declines a reload in combat and prints
-- the refusal TO CHAT, which on this screen sits behind the auction house window.
--
-- That is the identical dead affordance the Scan button's greying argues about three
-- hundred lines below — "an always-enabled button whose only feedback lands where the
-- player is not looking" — and the two buttons were treating one rule two ways for no
-- reason beyond nobody having asked the question on this side. The answer here is the
-- same one: grey it, and say why on hover.
--
-- The client's own call, feature-detected exactly as Core.lua's copy of this read is.
-- Asked at REFRESH time and never captured: combat begins and ends with no event of
-- ours behind it, and the panel already ticks once a second while it is on screen, so
-- the button follows the state within a second in both directions without this file
-- registering PLAYER_REGEN_* — two more events on a frame whose whole event budget is
-- one AUCTION_HOUSE_SHOW listener at priority 20.
local function syncBlocked()
    local f = _G.InCombatLockdown
    if type(f) ~= "function" then return false end
    local ok, inCombat = pcall(f)
    return (ok and inCombat) and true or false
end

-- The scan lane's own closed axis in one sentence, or nil. Core's SIXTH promoted
-- ladder (ScanStatusText), feature-detected and pcall'd exactly as outcomeText is:
-- the sentence is rendered by this panel, by its two button tooltips and by
-- /bbb status, and a copy here is how the surfaces would come to disagree.
local function scanStatusText()
    if not BBB.ScanStatusText then return nil end
    local ok, text = pcall(BBB.ScanStatusText, BBB)
    if not ok or type(text) ~= "string" then return nil end
    return text
end

local function lastScanLine()
    if not (BBB.GetLastScanAt and grants(BBB.ScanSweepAllowed, false)) then
        return nil
    end
    -- A modern-auction-house realm has no legacy scan lane at all, so "last saved
    -- scan: never" there would imply the scanner ran and found nothing. Identical
    -- rung to /bbb status — through Core's promoted formatter now, not the fourth
    -- hand-written copy of the sentence: the four copies had ALREADY drifted on a
    -- trailing period before the promotion deleted them. A file set without the
    -- method drops the cell rather than growing a fifth.
    if not grants(BBB.IsAuctionHouseScannable, true) then
        return formatterAnswer(BBB.NotScannableText, "string")
    end
    local ok, at = pcall(BBB.GetLastScanAt, BBB)
    -- ScanAgeText is Core's promoted formatter, NOT a copy: the "never" / "unknown"
    -- / "just now" ladder and its defences against a non-numeric or future stamp are
    -- hardened, and a duplicate is how this panel would come to disagree with
    -- /bbb status about the same cell.
    --
    -- SAVED, not merely last — AH_TAB_LAST_SCAN's own comment in Locales/enUS.lua
    -- argues the qualifier; this cell and /bbb status's both carry it.
    --
    -- "unknown" is what an unreadable STAMP already renders, so a formatter that
    -- cannot answer about it lands on the same word rather than on no panel: the two
    -- failures are indistinguishable to the player and the sentence stays complete.
    local age = ok and formatterAnswer(BBB.ScanAgeText, "string", at)
    --
    -- Through `label()` like every other locale read in this file (#309). This was the
    -- FOURTH door into the resolver and the only one that called it directly, so a file
    -- set assembled without Locales/enUS.lua — the absent case the file-local exists
    -- for — raised "attempt to call a nil value" from inside statusLines(), evaluated
    -- as the argument to setTextIfChanged, and froze the whole panel. It does not make
    -- the cell safe against a RAISING resolver, and is not meant to: label() forwards
    -- to BBB.LocaleLabel and substitutes only on absence.
    return BBB.FormatLabel("AH_TAB_LAST_SCAN", "Last saved scan: %s",
        age or label("STATUS_AGE_UNKNOWN", "unknown"))
end

-- The panel's verdict, and one of only two lines on it that carry a colour.
--
-- KEYED ON THE RUNG Core's shared ladder names, never on matching one of its
-- sentences, so the panel cannot drift from the ladder and a translation cannot break
-- the test. The register follows the badge beside it: a limit of the game is a muted
-- fact, a lane the player can reopen is a warning, and a capture the game or the
-- client refused (no region, a test client, an unreadable ruleset) is danger, words
-- and mark alike. The inks are the window's own states (`verdictInk`), not literals
-- of this file's.
--
-- The escape wraps the WHOLE line from the OUTSIDE. That is the mechanical rule the
-- file already states about the gold on the percentage: every substring inside stays
-- byte-identical, so /bbb status's copy of the same sentence and every verbatim pin
-- in the suite go on matching.
-- TWO LADDERS now, and the second one is why this function changed. The general
-- ladder answers about three OR'd axes (market, character, local gold), so ANY
-- granted axis clears it — and on a client with character consent granted and market
-- consent revoked it returns nil, which this AUCTION-HOUSE panel rendered as a green
-- "collection is on for this realm" over a lane that scans nothing. The one cell
-- that would have contradicted it, the last saved scan, is dropped by the same
-- consent gate, so the panel said nothing true about the thing it exists for. A
-- realm that answers AUCTION_HOUSE_SCRIPT_DEPRECATED mid-session and a plain
-- Era/Hardcore client reach the identical shape by two other routes.
--
-- The scan rung shown here is the SHUT-LANE one, not the whole of ScanStatusText:
-- that ladder's last rung is the automatic crawl's switch, which is a preference the
-- player set rather than an axis that is closed — a manual scan still runs — and
-- rendering it here would put an orange alarm over a working panel AND print, word
-- for word, the sentence the autoscan cell three lines below already carries.
--
-- THE RE-SKIN'S STATE BADGE READS THIS, and reads nothing else. The badge is a glyph
-- and a hue for the sentence this function returns, so the arm taken here IS the
-- badge's state: recorded on the way through rather than re-derived downstream, so
-- there is one ladder, one set of client reads per body tick, and no second copy to
-- fall out of step with this one. `muted` on every path that returns no line: an
-- unrendered verdict is not a verdict the badge may assert (refreshBadge below).
local verdictBadgeState = "muted"

-- Whether the verdict this body cadence rendered was the scan lane's own refusal (the
-- shut-lane arm below). The band reads it so the panel states that cause once.
local verdictNamesScanLane = false

-- The verdict's sentence in the window's STATE REGISTER (`BBB.PaletteText`: ok and
-- warn, under the colour-vision palette the player picked), which is the colour /bbb
-- status prints the same sentence in. The panel used to carry two chat literals of its
-- own (|cff20ff20, |cffff8000), so one verdict was two greens on one client, and a
-- player who had picked a colour-vision palette got it in chat and not here. The
-- literal is the fallback for a file set without the palette, and is what this line
-- rendered before. The escape wraps the whole sentence and nothing else, so the words
-- carry the state and every substring stays byte-identical inside it.
local function verdictInk(state, literal, text)
    if type(BBB.PaletteText) == "function" then
        local ok, painted = pcall(BBB.PaletteText, "state", state, literal, text)
        if ok and type(painted) == "string" then return painted end
    end
    return "|cff" .. literal .. text .. "|r"
end

-- The rungs of Core's collection ladder that name a LIMIT of the game version, region
-- or realm rather than a closed lane the player can reopen (verdictLine below).
local LIMIT_RUNGS = { unsupported = true, forever_hardcore = true }
-- And the rungs that name a lane the player can reopen from the desktop app.
local REOPENABLE_RUNGS = { sharing_off = true, policy_unwritten = true }

local function verdictLine()
    -- Reset FIRST: a refresh that returns early must not leave the badge asserting
    -- the state of a read that happened a cadence ago.
    verdictBadgeState = "muted"
    verdictNamesScanLane = false
    if not BBB.CollectionStatusText then return nil end
    -- pcall'd and TYPE-CHECKED, like this file's other promoted-formatter reads —
    -- this was the one taken raw, and its answer is CONCATENATED into the colour
    -- escape below, so a table raises "attempt to concatenate" out of statusLines.
    -- That call is the ARGUMENT to setTextIfChanged, so the body is never set, the
    -- progress band never refreshed and the button block never reached: a blank
    -- panel, once a second, inside a refresh whose every call site is pcall'd and
    -- silent.
    --
    -- An unreadable answer is NOT "nothing is closed". The green verdict below is an
    -- assertion, and a read that failed does not support one — the same reading the
    -- absent-formatter return one line above already takes.
    local ok, closed, rung = pcall(BBB.CollectionStatusText, BBB)
    if not ok or (closed ~= nil and type(closed) ~= "string") then return nil end
    -- The wider truth first: with nothing consented at all, naming the scan lane
    -- would answer a narrower question than the one the player has.
    --
    -- Read ONCE into a local, because the badge's arm and the substitution below are
    -- the same question and scanLaneShut() calls two client predicates to answer it.
    --
    -- Except on a STANDALONE install with no scan lane at all (plain Era, Hardcore, a
    -- region with no lane — `IsScanUploadSupported` false): the game version shuts that
    -- lane for good, and with no desktop app there is no collection to be shut out of,
    -- so the verdict is the standalone sentence for that client (Core's
    -- `StandaloneStatusText`: "nothing is shared"), the one /bbb status prints. The band
    -- under it keeps the scan lane's own cause, as it does wherever the verdict is
    -- another sentence, and the greyed Scan now its reason.
    local standaloneWithoutLane = standalone()
        and not grants(BBB.IsScanUploadSupported, false)
    local shutLane = (not closed) and not standaloneWithoutLane and scanLaneShut()
    verdictBadgeState = closed and "danger" or (shutLane and "warn" or "ok")
    if shutLane then
        closed = scanStatusText()
        -- A lane we KNOW is shut and cannot NAME is still shut. scanStatusText is
        -- feature-detected like every other promoted formatter here, so a file set
        -- without Core's scan ladder answered nil — and falling through on that
        -- rendered the green verdict over the very lane this rung exists to name.
        -- Losing the line is the strictly better failure — and the badge loses it
        -- too, because a warning glyph beside no sentence is a state the player
        -- cannot read the cause of anywhere on this panel.
        if not closed then
            verdictBadgeState = "muted"
            return nil
        end
        -- The verdict IS the scan lane's own sentence here, so the band under it has
        -- nothing to add (idleLine).
        verdictNamesScanLane = true
    end
    -- A LIMIT OF THE GAME, NOT A FAULT. A client whose game version or region has no
    -- upload lane at all (plain Era, Hardcore, a region with no pool) and a WoW Forever
    -- hardcore realm are permanent facts the player cannot clear, so they are stated in
    -- the muted register — the plain sentence and a muted mark — and the warning hue
    -- stays for a state the player can act on (spec section 1.4 keeps danger for a
    -- refusal and gives an unsupported state the muted one).
    if closed and LIMIT_RUNGS[rung] then
        verdictBadgeState = "muted"
        return closed
    end
    -- A LANE THE PLAYER CAN REOPEN is a warning, not a refusal: sharing switched off in
    -- the desktop app, or an AppData.lua still waiting for the app's settings. The
    -- dock's scan section titles the same two states under a warning mark
    -- (`scanLaneShut`), and a MoP player sees both hosts, so the two speak one
    -- register. Danger stays for a capture the game or the client refused (no region,
    -- a test client, an unreadable ruleset).
    if closed and REOPENABLE_RUNGS[rung] then verdictBadgeState = "warn" end
    -- THE WORDS IN THE REGISTER OF THE MARK BESIDE THEM. A refusal (no region, a test
    -- client, an unreadable ruleset) keeps the danger badge, and its sentence used to
    -- go out in the warn ink regardless: a red mark beside orange words, one verdict in
    -- two states. Danger on the panel's ground clears the small-text floor (Theme.lua
    -- L2), so the sentence can carry it.
    if closed and verdictBadgeState == "danger" then
        return verdictInk("danger", "e0605c", closed)
    end
    if closed then return verdictInk("warn", "ff8000", closed) end
    -- A NEUTRAL HOUSE, said plainly where the green verdict would otherwise stand: the
    -- lane is open, but this house is a market of its own that no export key holds, so
    -- nothing is scanned HERE. "collection is on for this realm" over the scanner's
    -- refusal was two answers to one question; this is the one, in the muted register,
    -- and the band under it stands down (`idleLine`).
    if neutralHouse() then
        verdictBadgeState = "muted"
        return label("AH_TAB_NEUTRAL", "Neutral auction house: its market is its own,"
            .. " so it is not scanned. Scan at your faction's auction house.")
    end
    -- The green arm on an install running without the desktop app names what runs
    -- there — the player's own scans, nothing shared — rather than a collection that
    -- does not happen. Core's promoted sentence, the one /bbb status renders.
    local own = standalone() and formatterAnswer(BBB.StandaloneStatusText, "string")
    if own then return verdictInk("ok", "20ff20", own) end
    return verdictInk("ok", "20ff20",
        label("AH_TAB_STATE_OK", "Collection is on for this realm"))
end

-- The panel's one pointer at the site, under the verdict, when nothing is consented: the
-- plain address, on every install, standalone ones included. A standalone variant that
-- said what the app ADDS ("adds delivered market prices") was shown on every Auction
-- House visit, which the compliance dossier's "No addon advertisements" row does not
-- cover, so the owner ruled for the plain address (2026-10-10).
local function appSourceLine()
    if not nothingConsented() then return nil end
    return label("AH_TAB_APP_SOURCE", "The desktop app is at bootybaybroker.com")
end

-- The diagnostic identity, and the panel's last line. UNLABELLED and dimmed: "key"
-- is our word for it, not the player's, and it was sitting at the TOP of the panel
-- as though it were the first thing they came to read. Unlabelled and grey at the
-- bottom it reads as an address instead. The addon version rides with it — dimmed
-- rather than dropped for the reason it always was, that a bug report needs it — and
-- so does the GAME version, which /bbb status carries and this line did not: the word
-- "Classic" collapses every Classic flavor into one token, so a report pasted from a Cata
-- client read exactly like a TBC one, and this panel is the surface a player finds
-- without being told a command. All three strings a bug report wants are therefore
-- one copyable line. It is an identity token and not a price — a pool slug names
-- which market this client belongs to, exactly as the key beside it names which
-- realm — so the counters-only rule and both frame-walking guards are untouched.
-- /bbb status keeps the "key " prefix: that line IS the diagnostic.
--
-- MEMOIZED, under Bridge.lua's own prime rules rather than a rule of this file's:
-- GetDataKey resolves the region, the realm and (on Classic) the faction on every
-- call, which measured 12 GetGameVersion, 7 GetUploadRegionKey and 4
-- GetUploadRealmName pcalls per second for a string that cannot change within a
-- session. Bridge documents the three ways such a memo outlives its input — a
-- load-time fill freezes the display spelling, GetRealmName's "UnknownRealm"
-- placeholder outlives the loading screen, and "<Realm>-Neutral" outlives a
-- Pandaren's faction pick — so the fill is refused until the client can name its
-- realm and, on Classic, until the character has a real side. Anything refused falls
-- through to the live computation, which is what this did before the memo existed.
local identityMemo = nil

-- ALL THREE READS go through clientAnswer (#309). The realm and faction probes were
-- presence-checked but not pcall'd, and GetDataKey was raw — no feature detect and no
-- containment at all — while every one of them resolves several client globals and the
-- whole line is built as an ARGUMENT to setTextIfChanged. The memo hid that on an
-- ordinary client and not on the client it matters on: the refusals below are what
-- keep a "<Realm>-Neutral" or "UnknownRealm" identity from being frozen for the
-- session, so precisely where the memo is refused the trio runs on every 1 Hz refresh.
--
-- An unreadable key renders "nil" through the tostring the line already applies, which
-- is the same thing any unresolved value has always rendered here, and the memo stays
-- refused — so the next refresh retries rather than freezing this one in place.
local function identityLine()
    if identityMemo then return identityMemo end
    -- HOISTED to a local so the refusal below can test the ANSWER. Composing it
    -- inline left the fourth refusal reading the token's INPUT instead, which is a
    -- different question — see the comment on that refusal.
    local versionToken = clientAnswer(BBB.GameVersionToken, "string")
    local line = "|cff9d9d9d" .. BBB.FormatLabel("AH_TAB_IDENTITY", "%s · %s · v%s",
        tostring(clientAnswer(BBB.GetDataKey, "string")),
        tostring(versionToken),
        tostring(BBB.version)) .. "|r"
    if not clientAnswer(BBB.GetUploadRealmName, "string") then return line end
    if BBB.IS_CLASSIC then
        local faction = clientAnswer(BBB.GetFactionKey, "string")
        if faction ~= "Alliance" and faction ~= "Horde" then return line end
        -- THE FOURTH REFUSAL, and it arrived with the game version above it. The
        -- other three keep a memo from outliving a realm, a region or a faction the
        -- client had not settled yet; this one keeps it from outliving a BUILD it had
        -- not settled yet. GetGameVersion falls back to classic-era while the client
        -- is not naming its interface number, and Constants.lua re-asks on every
        -- call for exactly that reason — so a memo taken inside that window would pin
        -- a TBC player's panel to the wrong flavor for the session, which is the
        -- defect the live re-read removed, reintroduced at this one surface.
        --
        -- Read AFTER the line is built, and that ordering is the whole cost: the
        -- composition above already asked, so this is the answer that ask produced
        -- rather than a second client call. Classic only — Retail derives its version
        -- from the project id and never consults the interface, so refusing there
        -- would spend the memo on a client whose version cannot change.
        if BBB.INTERFACE == nil then return line end
    end
    -- TWO QUESTIONS, and the line above only asks one of them. `BBB.INTERFACE` is
    -- the token's INPUT: it says the client has named its build, which is what keeps
    -- the classic-era FALLBACK from being frozen. It says nothing about whether this
    -- render's own read succeeded — and a raise inside GameVersionToken (a clobbered
    -- BBB.FormatLabel, a scoped receiver missing an accessor) is reachable on a
    -- client whose interface is settled, so exactly that shape passed the refusal
    -- and froze the literal "nil" into the panel for the session.
    --
    -- Its three siblings never had this gap — each tests the value clientAnswer
    -- handed back — and this one is now spelled the same way. OUTSIDE the IS_CLASSIC
    -- branch, deliberately: "the read failed" is not a statement about the flavor,
    -- and the branch above is scoped the way it is for a reason that does not apply
    -- here (a Retail version cannot CHANGE, but a Retail read can still raise).
    if versionToken == nil then return line end
    identityMemo = line
    return line
end

-- The automatic crawl's switch. The STATE half is Core's promoted formatter — three
-- surfaces spelled this sentence three ways before it existed, and /bbb status could
-- not report the switch at all, so the only way to read it was to type the toggle
-- twice, i.e. to change it in order to observe it. The command pointer and the
-- qualifier below it stay here: they are this panel's, and AutoscanStateText is
-- deliberately the status spelling and nothing more.
--
-- It takes the state rather than reading the profile, because the guarded read is
-- the caller's: a truthy non-table `scanner` survives AceDB's copyDefaults and
-- indexing it throws, and a client that cannot read the preference must render NO
-- line rather than assert one.
-- WHERE THE SWITCH IS A CONTROL. /bbb autoscan is gated on IsScanUploadSupported
-- (Core.lua) and falls through to the help list everywhere else, so exactly there the
-- panel draws a check box bound to the command's own code path (`buildPanel`), and
-- this line stands down: the box carries the state, and typing a command is no longer
-- the only way to change it from the panel the player is looking at.
--
-- AND NOWHERE ELSE. Where the command does not exist (plain Era, Hardcore) no sweep can
-- run at all: `ScanSweepAllowed` opens on that same capability on both of its arms, the
-- consented one and the standalone one (Bridge.lua). The switch does nothing there, and
-- its preference ships `true`, so the line read "automatic auction scanning: on" under
-- a verdict saying nothing is scanned on this game version, a promise of a scan that
-- never comes. The panel names no switch that cannot run.
local function autoscanIsAControl()
    return grants(BBB.IsScanUploadSupported, false)
end

local function autoscanLine()
    if not autoscanIsAControl() then return nil end
    -- The box carries the state wherever it was built; this line is its fallback for a
    -- panel whose box could not be.
    if panel and panel.autoscan then return nil end
    local enabled = scannerEnabled()
    if enabled == nil then return nil end
    -- The hand-written pair below is not a duplicate kept for tidiness — it is the
    -- fallback this cell already had for a file set without the formatter, and it
    -- serves a formatter that cannot answer just as well. The state itself is known
    -- here; only the sentence for it went missing.
    local line = formatterAnswer(BBB.AutoscanStateText, "string", enabled)
        or (enabled and label("AH_TAB_AUTOSCAN_ON", "automatic auction scanning: on")
        or label("AH_TAB_AUTOSCAN_OFF", "automatic auction scanning: off"))
    -- THE SAME QUALIFIER THE BOX CARRIES (`autoscanWords`): with the lane shut, "on"
    -- alone promised a scan that never comes.
    if enabled and not grants(BBB.ScanSweepAllowed, true) then
        line = line .. label("AH_TAB_AUTOSCAN_IDLE", " (nothing is scanned yet)")
    end
    return line
end

-- The check box's words. The preference ships `true` and no capability or consent
-- check ever clears it, so a ticked box would sit directly under this panel's own
-- "sharing is off" line and never be corroborated by a single tick of the progress
-- section; while the sweep is not allowed the words say so, in the token /bbb
-- autoscan prints for the same state ("nothing is scanned").
local function autoscanWords()
    local words = label("AH_TAB_AUTOSCAN_BOX", "Scan automatically when the auction house"
        .. " opens")
    if scannerEnabled() and not grants(BBB.ScanSweepAllowed, true) then
        words = words .. label("AH_TAB_AUTOSCAN_IDLE", " (nothing is scanned yet)")
    end
    return words
end

-- The box's press: the slash command's own arm, `/bbb autoscan on|off` (the handler
-- strips the space), so the box and the command cannot come to disagree about who may
-- flip the switch or what it prints when they do.
local function setAutoscan(on)
    if type(BBB.OnSlashCommand) ~= "function" then return false end
    return (pcall(BBB.OnSlashCommand, BBB, on and "autoscan on" or "autoscan off"))
end

-- The player's OWN switch, read the way the scanner preference above is: through
-- Bridge:ProfileTable, which answers nil for a corrupt sub-key and for a section the
-- library cannot layer defaults over alike. An unreadable cell is nil here, which the
-- caller renders as NO line rather than as an asserted state. Core.lua's /bbb status
-- ladder resolves this identical cell the identical way, and for the identical
-- reason.
local function tooltipPreference()
    local pref = BBB.ProfileTable and BBB:ProfileTable("tooltip")
    if not pref then return nil end
    return pref.enabled and true or false
end

-- Whether the item tooltip's price line is showing, plus the command that flips it,
-- or nil where this client has no such line to speak of.
--
-- THE SECOND SWITCH, and the one this panel had never reported. `/bbb tooltip` is one
-- of the addon's two player-facing price-surface toggles (the other is `/bbb bags`;
-- CLAUDE.md § Price delivery names both), and the only way to read it from inside
-- the game was to type it twice — i.e. to CHANGE the
-- preference in order to observe it. That is word for word the defect
-- AutoscanStateText was promoted to close for the sibling switch directly above,
-- left standing on the other one. /bbb status does carry it, but only as a qualifier
-- INSIDE its open-window arm, so a player with the line switched off and no window
-- open is told nowhere at all.
--
-- It is owed on THIS surface more than on any other. The band's reward sentence
-- promises that a completed scan opens item-tooltip prices on this realm, and a
-- player who has switched that line off will scan, earn the window, and see nothing —
-- a promise this panel makes and this preference silently cancels, with no way from
-- the panel to tell which of the two is happening. Naming the switch beside the
-- promise is the whole fix; the promise itself stays gated on the kill switch alone,
-- because it describes what a scan EARNS rather than what will be drawn.
--
-- CanReceivePriceDelivery is the gate the command and the help row already use — the
-- kill switch AND a price pool for this (game version, region) — so the line appears
-- exactly where a delivery can arrive (TBC, MoP Classic, and Season of Discovery on
-- the Vanilla TOC) and never on plain Era or Hardcore, where it would point at a
-- command that falls through to the help list. It is a PREFERENCE describing the next
-- delivery and deliberately does not flicker with a live window.
--
-- NO PRICE STATE IS CONSULTED, which is what keeps this inside the panel's sever: the
-- gate is capability plus the kill switch, and the value is a profile boolean. Neither
-- reads a delivered chunk, a bucket, a row or an expiry. The live window clock is
-- /bbb status's and the item tooltip's, for the reason the reward sentence's own
-- comment gives.
--
-- Feature-detected and pcall'd like every other cross-file read here: the predicate
-- resolves the region and the game version through client APIs, and a raise inside
-- statusLines costs the player the entire body rather than this one cell.
local function tooltipLine()
    if not BBB.CanReceivePriceDelivery then return nil end
    local ok, deliverable = pcall(BBB.CanReceivePriceDelivery, BBB)
    if not ok or not deliverable then return nil end
    local showing = tooltipPreference()
    if showing == nil then return nil end
    local line = showing and label("AH_TAB_TOOLTIP_ON", "Tooltip prices: on")
        or label("AH_TAB_TOOLTIP_OFF", "Tooltip prices: off")
    -- The command pointer is unconditional here, unlike the autoscan line's: the gate
    -- above IS `/bbb tooltip`'s own arm condition (Core.lua), so a client that renders
    -- this line has the command by construction.
    return line .. label("AH_TAB_TOOLTIP_CMD", " (/bbb tooltip)")
end

-- BLOCKS, not a flat list, and that is the whole layout rule for the left column.
-- Unrelated facts in one column read as a form to be filled in: the verdict — the
-- one line that answers "is this working" — was buried at row two between two
-- diagnostics, and the identity the player has no use for was at the top.
--
-- An EMPTY block produces no double blank: the last-saved-scan line is dropped whole
-- when collection is off (lastScanLine), and on a client with no readable scanner
-- preference the autoscan line goes too, which would otherwise leave a gap where a
-- block used to be.
--
-- select("#", ...) rather than an array literal, and it is not a style choice:
-- `{ lastScanLine(), autoscanLine() }` with a nil FIRST element is a table with a
-- hole at index 1, and ipairs stops dead there — silently taking the autoscan line
-- off the panel on exactly the clients where collection is off, which is the case the
-- block split exists to render.
--
-- A FILE LOCAL rather than a closure inside statusLines: it captures nothing, and it
-- was being re-created on every refresh of a panel that refreshes once a second.
local function block(...)
    local lines = {}
    for i = 1, select("#", ...) do
        local line = select(i, ...)
        if line then lines[#lines + 1] = line end
    end
    if #lines == 0 then return nil end
    return table.concat(lines, "\n")
end

-- The order is: the verdict; what the scanner has done and whether it is armed; then
-- the sign-off and the address. What the account HOLDS is the other column's.
-- Nothing here reads a price — see the file header.
local function statusLines()
    local blocks = {}
    local function add(entry) if entry then blocks[#blocks + 1] = entry end end

    -- The verdict, first, with the one thing the ship-default state never said. The
    -- packaged AppData.lua writes no consent keys, so a fresh install renders "the
    -- desktop app has not written its settings to this install yet … /reload after
    -- the app's next sync" (and a signed-out app "collection is off — open the
    -- BootyBayBroker desktop app and follow its prompts, then /reload") — naming a
    -- prerequisite an addon-first installer (CurseForge, GitHub Releases) does not
    -- have, with no pointer anywhere to where it comes from. It is where to GET the app, the panel's one pointer at
    -- the site, and only in those states. Constraint-safe by construction: it names
    -- no price.
    add(block(verdictLine(), appSourceLine()))
    -- The scanner's record and the TWO switches the player holds, as one block: what
    -- was last saved, whether the automatic scan is armed, and whether the tooltip
    -- line a delivery would draw is showing. The two switches belong together because
    -- they are the only things on this panel a player can change from inside the game
    -- — and because each was, until it was reported here, observable only by being
    -- changed. An absent cell costs its own line and nothing else (block()).
    add(block(lastScanLine(), autoscanLine(), tooltipLine()))
    -- The sign-off — the data key, the versions — is no longer a block of this column:
    -- it is the panel's dim footer on the button row (`signOffLine`), where an
    -- identifier a bug report needs reads as an address rather than as a fact the
    -- player came to read.
    return table.concat(blocks, "\n\n")
end

-- The sign-off: the two strings a bug report needs — the data key and the version —
-- and the desktop app's own version beside them, as ONE dim line. No line here says
-- where prices are viewed or where a scan goes (owner 2026-09-25: a player learns that
-- when they sign up, and the panel does not repeat it). No price, no market value, no
-- "loaded" count.
local function signOffLine()
    local identity, app = identityLine(), appVersionLine()
    if identity and app then return identity .. " · " .. app end
    return identity or app
end

-- The right column: what this addon HOLDS for the player, as counters. It exists
-- because on a client that cannot scan — plain Era, Hardcore, or any realm with
-- collection off — the panel showed nothing the addon had actually done, and because
-- the account facts were reading as rows four and five of a list about scanning.
--
-- COUNTS ONLY, and the rule is the file header's: a count is a count of rows walked
-- past. The owned-auction ledger carries the player's own buyout and bid, and
-- neither ever renders here.
local function holdingsLines()
    local blocks = {}
    local function add(line) if line then blocks[#blocks + 1] = line end end
    local me = myCharacter()
    add(characterSummary())
    add(ownedAuctionLine(me))
    add(blackMarketLine())
    if #blocks == 0 then return nil end
    return table.concat(blocks, "\n")
end

-- The panel's reserved progress section, driven from the same progress table the
-- rest of the refresh reads. Hidden whole while nothing is running: the section
-- sits in space the body never uses, so showing and hiding it moves no other line.
--
-- The settled half below is the panel's missing one. Until it existed the section
-- simply VANISHED when a sweep ended, so a player watched "scanning — waiting for
-- the auction house to answer" and then watched nothing, with "last saved scan:
-- never" still above it — a completed scan and a starved one looking identical.
-- What the band says when nothing is running and nothing settled THIS visit — the
-- state a player is in the FIRST time they open the tab in a session, which is the
-- commonest one there is. It used to say nothing at all: the whole reserved band was
-- hidden and Scan now sat under empty space.
--
-- Three rungs, in the order the player can act on them:
--   1. the lane is shut, and the sentence is the one the greyed button gives on
--      hover — Core's shared ladder, so this cannot drift from /bbb status;
--   2. an automatic start is actually pending, so it will happen on its own;
--   3. none is, so the button beside the band is the way to start one.
--
-- Rung 2 reads the SCANNER'S record rather than the scanner PREFERENCE, and that is
-- the difference between a promise and a wish. `waiting == "starting"` is the one
-- state waitingReason names for an armed automatic start (Scanner.lua; the flag
-- behind it is cleared on every give-up path and by the commit block), whereas
-- `scanner.enabled` is on for the whole session — including after the bounded retry
-- chain has spent its budget and stood down, which is precisely the visit where the
-- band promised a scan that was never coming and the enabled button beside it was
-- the only thing that could still produce one.
--
-- A progress table with no `waiting` in it falls to rung 3, which is the one that is
-- true either way: that covers scanProgress's IDLE (a client with no accessor, or an
-- accessor that raised) as well as a genuine give-up.
-- The verdict rungs whose sentence can already say why the scan lane is shut, so the
-- band under them would state the same cause a second time: Core's
-- CollectionStatusText names its rung as a second return.
--
-- ONE STATEMENT OF ONE CAUSE. The same desktop-app instruction used to appear two and
-- three times on one panel — the verdict, the band under it, and the right column —
-- and a plain-Era client read a danger "x" over "not available for this game version"
-- and then the band's own "not available for this game version" under it. So the band
-- stands down wherever the verdict already names why the scan lane is shut:
--
--   * `sharing_off` and `unsupported` when the scan lane's own sentence is the one
--     that names the SAME cause: the two differ in words by design ("collection is
--     off" against "auction scans are not collected") but are one cause. Read off the
--     lane's sentence rather than assumed from the rung, because a lane can be shut
--     for a second reason the verdict does not state (a game version with no scan
--     lane at all, a realm whose house went modern mid-session), and that sentence is
--     the only place the player would read it;
--   * `policy_unwritten` only when the two STRINGS match. An unwritten policy is the
--     verdict on plain Classic Era too, where the game version shuts the scan lane
--     before any policy could open it, and silencing the band there took the one
--     sentence saying no sync will ever open that lane. Both come from Core's ladders
--     and the same locale key, so they match exactly when they are one cause.
--
-- The greyed Scan now still gives the lane's own sentence on hover.
local VERDICT_COVERS_SCAN = {
    policy_unwritten = function(verdict) return verdict end,
    sharing_off = function()
        return label("STATUS_SCAN_SHARING_OFF", "Auction scans are not collected; open the BootyBayBroker"
            .. " desktop app and follow its prompts, then /reload")
    end,
    unsupported = function()
        return label("STATUS_SCAN_UNSUPPORTED",
            "Auction scan sharing is not available for this game version or region")
    end,
}

local function verdictCoversScanLane(scanText)
    if scanText == nil or not BBB.CollectionStatusText then return false end
    local ok, text, rung = pcall(BBB.CollectionStatusText, BBB)
    if not ok or type(text) ~= "string" then return false end
    local same = VERDICT_COVERS_SCAN[rung]
    return same ~= nil and same(text) == scanText
end

local function idleLine(p)
    if scanLaneShut() then
        if verdictNamesScanLane then return nil end
        local text = scanStatusText()
        if verdictCoversScanLane(text) then return nil end
        return text
    end
    -- At a neutral house the verdict above already says it, in the panel's own
    -- sentence (verdictLine), so the band says nothing a second time.
    if neutralHouse() then return nil end
    if p and p.waiting == "starting" then
        return label("AH_TAB_IDLE_AUTO",
            "No scan yet this visit. The automatic scan starts on its own.")
    end
    return label("AH_TAB_IDLE_PRESS", "Press Scan now to read this auction house.")
end

-- The dim second line under the band, and the two states share it because they can
-- never both hold: a sweep has either just settled or it has not.
--
--   settled → the next action. The data is not on disk until the player reloads and
--     the button that does it is thirty pixels below. Panel-owned, deliberately NOT
--     a change to ScanOutcomeText: Core argues that sentence is a STATUS sitting
--     above a Sync now button, which is exactly why it does not carry chat's
--     "/reload or log out to sync". The caller only ASKS for this state when the
--     record says the sweep's export was actually stored (outcomeCaptured) — the
--     refusal verdicts have a sentence and nothing to sync, and this line names the
--     scan they are about.
--   idle → what a scan earns. Since 2026-08-10 a valid scan earns a bounded in-game
--     tooltip window on the realm it read, and the one in-game surface with a Scan
--     now button never said so. STATIC and forward-looking, gated on the kill switch
--     ALONE: it reads no window, calls no price accessor and names no realm or
--     deadline, so the panel's price sever is untouched. A live clock here would
--     mean consulting price state, which test_auction_tab's
--     the_idle_panel_renders_no_value — the idle band's successor to the retired
--     the_idle_panel_never_renders_a_price — forbids mechanically.
local function hintLine(state)
    if state == "settled" then
        -- On an install running without the desktop app the press is Save now, and
        -- nothing syncs: the reload keeps the sweep (`buildPanel` captions it).
        if standalone() then
            return label("AH_TAB_SAVE_HINT", "Press Save now to write it to disk.")
        end
        return label("AH_TAB_SYNC_HINT", "Press Sync now to write it to disk.")
    end
    -- Anything else — a sweep in flight above all — has no next action to name.
    if state ~= "idle" then return nil end
    if not BBB.IN_GAME_PRICE_DELIVERY_ENABLED then return nil end
    -- Not beside a refusal: a player whose lane is shut cannot earn the window, and
    -- naming the reward under "market sharing is off" would read as a taunt. Nor at a
    -- neutral house, where no scan runs to earn it.
    if scanLaneShut() or neutralHouse() then return nil end
    return label("AH_TAB_SCAN_REWARD",
        "A completed scan opens item-tooltip prices on this realm for a few hours.")
end

-- Both of these are the PANEL's regions, not the progress section's, and that is
-- deliberate: the section reports a SWEEP — a bar and the line above it — and it is
-- down whenever there is no sweep to report. The idle sentence and the hint are what
-- the panel says in that reserved band instead, so they cannot be children of the
-- frame whose absence they are describing.
local function refreshIdle(p, idle)
    local line = panel and panel.idle
    if not line then return end
    local text = idle and idleLine(p) or nil
    if not text then
        if line.Hide then line:Hide() end
        return
    end
    if line.SetText then setTextIfChanged(line, text) end
    if line.Show then line:Show() end
end

local function refreshHint(state)
    local hint = panel and panel.hint
    if not hint then return end
    local text = hintLine(state)
    if not text then
        if hint.Hide then hint:Hide() end
        return
    end
    if hint.SetText then setTextIfChanged(hint, text) end
    if hint.Show then hint:Show() end
end

-- The bar's fill, a fraction 0..1. The kit's bar (UI.ProgressBar) takes it as a pair
-- and draws it on either of its two bodies, a StatusBar or a texture fill; the client's
-- own StatusBar, the build without the kit, takes it as a value against its 0..1 range.
local function fillBar(bar, fill)
    if type(bar.SetProgress) == "function" then
        pcall(bar.SetProgress, bar, fill, 1)
        return
    end
    bar:SetValue(fill)
end

-- Grey or offer one of the band's two presses (`bandPress`). The kit's press greys
-- through its own state (`SetUIEnabled`: the disabled fill, ink and edge come with it),
-- the template's through the client's Disable and Enable, whose art it already carries.
local function offerPress(button, offered)
    if type(button.SetUIEnabled) == "function" then
        pcall(button.SetUIEnabled, button, offered and true or false)
    elseif offered then
        if button.Enable then button:Enable() end
    elseif button.Disable then
        button:Disable()
    end
end

local function refreshProgress(p, percent)
    local section = panel and panel.progress
    if not section then return end
    local bar = section.bar
    if not p.running then
        -- The verdict of the sweep that just ended, through Core's shared formatter
        -- so this panel and /bbb status render byte-identical sentences off one
        -- record. Feature-detected exactly as sharePercent is; a file set without
        -- either accessor falls through to the idle sentence, which is a complete
        -- surface on its own.
        local text, outcome = outcomeText()
        -- THREE hint states here, not two, and the third is the one the sentence
        -- alone could not express: a settled record whose export was refused has a
        -- verdict to render and nothing to sync, so the row under it stays empty
        -- rather than pointing at Sync now (outcomeCaptured) or promising what a
        -- scan would earn (the idle arm, which is about not having had one).
        local hint = "idle"
        if text then hint = outcomeCaptured(outcome) and "settled" or nil end
        refreshHint(hint)
        refreshIdle(p, text == nil)
        if not text then
            -- No sweep to report, so the SECTION goes down — the idle sentence
            -- above has the band. Keeping the section up with a line about nothing
            -- would also make a stale verdict indistinguishable from a fresh one,
            -- which is the property test_scan_outcome pins on the visit after a
            -- scan (a_new_visit_never_opens_on_the_last_visits_verdict).
            --
            -- THE BAR GOES DOWN WITH IT, explicitly. Hiding a parent takes a child off
            -- screen but leaves its own shown flag set, and the arm below is the only
            -- one that used to clear the fill — which was invisible only while the
            -- running branch happened to hide the bar on its way past. It no longer
            -- does (barFill answers for every running state), so a settled sweep with
            -- nothing to report would otherwise keep both.
            if bar then
                fillBar(bar, 0)
                if bar.Hide then bar:Hide() end
            end
            if section.Hide then section:Hide() end
            return
        end
        if section.text and section.text.SetText then setTextIfChanged(section.text, text) end
        -- A settled sweep has no fill to claim. The clear must not wait for the
        -- Hide, for the reason the running branch states below: buildPanel probes a
        -- bar for its fill (SetProgress or SetValue) but not for Hide.
        if bar then
            fillBar(bar, 0)
            if bar.Hide then bar:Hide() end
        end
        if section.Show then section:Show() end
        return
    end
    -- A sweep in flight owns the whole band: the idle sentence is about not having
    -- one, and the hint's two states are "what to do next" and "what this would earn
    -- you" — neither is an answer while the thing is happening. The bar draws in the
    -- hint's row anyway.
    refreshIdle(p, false)
    refreshHint(nil)
    if section.text and section.text.SetText then
        setTextIfChanged(section.text, progressLine(p, percent))
    end
    if bar then
        -- The fill needs no guard: buildPanel keeps no bar it could not probe for one.
        --
        -- THE BAR'S OWN NUMBER, not the line's percentage divided by a hundred. That
        -- coupling is what hid the bar for the whole opening sprint and the whole
        -- whole-market wait — up to ~200 s of a visit — and then showed it at zero:
        -- ScanSharePercent is a claim about the MARKET and withholds itself whenever
        -- the claim would mislead, which is exactly the state an instrument most needs
        -- to be visible in. barFill answers the instrument's question instead, off the
        -- same published progress table, in the visit the player is present for. See it
        -- for the phase model and for why the two are allowed to differ.
        local fill = barFill(p, percent)
        if fill then
            -- A fraction 0..1, on whichever body the bar has (fillBar).
            fillBar(bar, fill)
            if bar.Show then bar:Show() end
        else
            -- An auction house with nothing in it: the one running state with no fill
            -- to claim. An empty bar reads as "0% done", which is a different claim
            -- from "there is nothing to read": hide it and let the line carry the
            -- whole message. The fill is cleared on the way down, and the clear needs
            -- no Hide and must not wait for one — buildPanel probes a bar for its fill
            -- but not for Hide, so a bar that cannot hide still must not hold a stale
            -- fraction.
            fillBar(bar, 0)
            if bar.Hide then bar:Hide() end
        end
    end
    if section.Show then section:Show() end
end

-- ── The state badge ─────────────────────────────────────────────────────────
--
-- The badge mirrors the verdict the left column's FIRST LINE already states, as a
-- glyph and a hue. It says nothing the panel does not already say in words — which
-- is the whole of its licence: this story re-skins, and a badge that carried a fact
-- of its own would be new content on a surface whose contract is counters only.
--
-- The ladder is not a COPY of verdictLine's, it is verdictLine's own: that function
-- records which arm it took as it takes it (`verdictBadgeState`), and this one only
-- reads the record. A second ladder here would be a second set of client reads —
-- CollectionStatusText and both scan predicates, once more per body tick, which the
-- panel's own cadence case counts and refuses — and, worse, two ladders that could
-- come to disagree after one of them was edited. A line the panel dropped (an
-- absent formatter, an unreadable answer, a shut lane it could not name) records
-- `muted`: an unrendered verdict is not a verdict the badge may assert.
--
-- NO KEY, and that is a decision rather than an omission: a word on the badge would
-- be a new translator-editable string, and this story reuses the panel's existing
-- AH_TAB_* keys and adds none. UI.Badge renders the state's ASCII glyph and its hue
-- for a nil key, which is the half that survives greyscale, dichromacy and a client
-- whose font lost the texture escape; the sentence beside it carries the words.
local function refreshBadge()
    local badge = panel and panel.stateBadge
    if type(badge) ~= "table" or type(badge.SetState) ~= "function" then return end
    pcall(badge.SetState, badge, verdictBadgeState, nil, nil)
end

-- ── The hand-over to the dock's first sub-tab ───────────────────────────────
--
-- The auction-house dock mounts into this panel's reserved region (BBB:AuctionPanelDock)
-- and puts a tab bar across the top of the well, whose FIRST tab is this view. So the
-- status content moves under that tab: the dock's own status frame is already placed
-- below the bar and is shown and hidden with the tab, and re-parenting the container
-- into it is what makes one click take the whole view down. Spec 01 §9.6, verbatim:
-- "one tab bar is added at the top of the well and the status content shifts down by
-- that much", and nothing is re-laid-out — every cell keeps the anchor it had, inside
-- a container that moved.
--
-- READ-ONLY and LATCHED. This file asks the dock three published questions
-- (UI.AHDock, Dock:Mode, Dock:Content) and writes nothing back; a dock that is not
-- embedded, not built, or not there at all leaves the panel exactly as it shipped,
-- which is also what the shell's kill switch produces. `statusDocked` bounds it to
-- one hand-over per mount — the container would otherwise collect a second pair of
-- anchors on every refresh — and `statusHosted` is the build's own answer to whether
-- the cells could be carried at all (see carry(): without SetParent the sub-tab
-- cannot hide them, and a view it cannot hide must not be docked).
--
-- TWO-WAY, because the mount is the player's choice and can change between visits:
-- Settings' "Keep a separate window" makes the next visit's dock a companion, which
-- moves the whole content tree — the status slot with it — into its own chrome and
-- hides that slot. A view still parented there is a view our tab can never show, so
-- the latch is released by handing the view back to the panel, anchored the way
-- buildPanel anchored it; the next embedded mount docks it again.
local statusDocked = false
local statusHosted = false

-- THE VIEW'S OWN GROUND, up while it stands alone in the well and down while the dock
-- carries it. Docked, the dock's well is one ground under its tab row and every pane
-- (UI/AHDock.lua `buildContent`), and a second ground and edge of ours inside it drew
-- a box within the box under the Status tab alone. The fill is hidden and the edge put
-- away (alpha 0) through the theme's own repaint, so nothing new is drawn and the
-- handles a re-skin case reads stay where they were.
local function showStatusGround(host, shown)
    if type(host) ~= "table" then return end
    local fill = host.bgTexture
    if type(fill) == "table" then
        local method = shown and fill.Show or fill.Hide
        if type(method) == "function" then pcall(method, fill) end
    end
    local shell = toolkit()
    local theme = shell and shell.Theme
    if type(theme) == "table" and type(theme.paintBorder) == "function" then
        pcall(theme.paintBorder, host, "line.hard", (not shown) and 0 or nil)
    end
end

local function releaseStatus(host)
    if not pcall(host.SetParent, host, panel) then return end
    showStatusGround(host, true)
    if host.ClearAllPoints then pcall(host.ClearAllPoints, host) end
    if host.SetPoint then
        pcall(host.SetPoint, host, "TOPLEFT", panel, "TOPLEFT", 0, 0)
        pcall(host.SetPoint, host, "BOTTOMRIGHT", panel, "BOTTOMRIGHT", 0, 0)
    end
    statusDocked = false
end

local function ensureStatusDocked()
    if not statusHosted then return end
    local host = panel and panel.status
    if type(host) ~= "table" or type(host.SetParent) ~= "function" then return end
    local shell = toolkit()
    if not shell or type(shell.AHDock) ~= "function" then return end
    local ok, dock = pcall(shell.AHDock)
    if not ok or type(dock) ~= "table" then return end
    if type(dock.Mode) ~= "function" or type(dock.Content) ~= "function" then return end
    local modeRead, mode = pcall(dock.Mode, dock)
    if statusDocked then
        if modeRead and mode ~= "embedded" then releaseStatus(host) end
        return
    end
    -- The embedded mount is the only one that carries this panel: the companion mount
    -- is the surface a client with no panel at all gets, and there is nothing of ours
    -- in the auction frame for it to host.
    if not modeRead or mode ~= "embedded" then return end
    local contentRead, content = pcall(dock.Content, dock)
    if not contentRead or type(content) ~= "table" then return end
    local slot = content.status
    if type(slot) ~= "table" then return end
    if not pcall(host.SetParent, host, slot) then return end
    if host.ClearAllPoints then pcall(host.ClearAllPoints, host) end
    if host.SetPoint then
        pcall(host.SetPoint, host, "TOPLEFT", slot, "TOPLEFT", 0, 0)
        pcall(host.SetPoint, host, "BOTTOMRIGHT", slot, "BOTTOMRIGHT", 0, 0)
    end
    showStatusGround(host, false)
    statusDocked = true
end

-- TWO SPEEDS, and this is the split. The progress line, the bar and the header
-- indicator answer to a sweep and want the full second; the BODY does not. Every
-- quantity in it is either session-invariant (region, realm, faction, game version,
-- data key, upload capability) or moves at minute granularity (the last-saved-scan
-- age), and rebuilding it re-ran 19-27 pcall'd client API calls per second and
-- re-laid-out eight wrapped lines — for as long as the player left the tab open,
-- which during a paged crawl is the whole crawl.
--
-- The floor is in TICKS rather than seconds deliberately: the chain is the clock
-- here, and a client that publishes no server time still has to refresh. Anything
-- that opens the panel — a tab click, the Scan-now button, a scan-state change —
-- passes `force`, so what the player is looking at is never stale by the floor.
--
-- The trap this walks past is consent revocation, which is the body's most important
-- cell: it lands via a desktop write PLUS a /reload (SavedVariables flush), so it
-- cannot appear mid-tick and a slow body cannot go stale against it. Anything that
-- later makes consent changeable live puts the body back on the fast path.
local BODY_REFRESH_TICKS = 5
local bodyCooldown = 0

-- The body's row cap for what the band is showing RIGHT NOW: the rows above the band
-- while any of its three occupants is up, and the band's own rows too while none is
-- (BODY_OPEN_MAX_LINES says when that is and why it cannot jump). Read off the band's
-- regions rather than re-derived from the states that fill them, so the body can never
-- fold into a row something else is drawing. Latched, like the body's text.
local function fitBodyToBand()
    local body = panel and panel.body
    if type(body) ~= "table" or type(body.SetMaxLines) ~= "function" then return end
    local open = true
    for _, region in ipairs({ panel.progress, panel.idle, panel.hint }) do
        if type(region) == "table" and type(region.IsShown) == "function"
            and region:IsShown() then
            open = false
            break
        end
    end
    local cap = open and panel._bodyOpenCap or panel._bodyCap
    if type(cap) ~= "number" or panel._bodyCapApplied == cap then return end
    if pcall(body.SetMaxLines, body, cap) then panel._bodyCapApplied = cap end
end

-- The automatic-scan check box, brought to the preference's current state: shown only
-- where the command it stands for exists and the preference can be read, ticked as the
-- preference is, and its words re-resolved (they carry the "nothing is scanned yet"
-- qualifier while the sweep is not allowed).
local function refreshAutoscan()
    local box = panel and panel.autoscan
    if type(box) ~= "table" then return end
    local enabled = scannerEnabled()
    if autoscanIsAControl() and enabled ~= nil then
        if type(box.SetChecked) == "function" then pcall(box.SetChecked, box, enabled) end
        if type(box.Refresh) == "function" then pcall(box.Refresh, box) end
        if box.Show then box:Show() end
    elseif box.Hide then
        box:Hide()
    end
end

-- THE LEFT COLUMN, STACKED FROM WHAT IT MEASURED: the body from under its heading, the
-- check box one gap under the body, and the band one gap under both — never lower than
-- its floor. Re-anchored only when the stack's measured height changes (on the body's
-- own slow cadence), and FROZEN while a sweep runs, so the band never moves under the
-- player mid-scan and starting or settling one still moves nothing.
local function placeBand(p)
    local layout = panel and panel._column
    local progress, body = panel and panel.progress, panel and panel.body
    if type(layout) ~= "table" or type(progress) ~= "table" or type(body) ~= "table" then
        return
    end
    if p and p.running and panel._bandTop ~= nil then return end
    local host = panel.status or panel
    local height = 0
    local shell = toolkit()
    if shell and type(shell.TextHeight) == "function" then
        local ok, measured = pcall(shell.TextHeight, body, layout.lineBox)
        if ok and type(measured) == "number" then height = measured end
    elseif type(body.GetStringHeight) == "function" then
        local ok, measured = pcall(body.GetStringHeight, body)
        if ok and type(measured) == "number" then height = measured end
    end
    local y = layout.bodyTop + height
    local box = panel.autoscan
    if type(box) == "table" and box.IsShown and box:IsShown() then
        y = y + layout.autoscanGap
        if panel._autoscanTop ~= y and box.SetPoint then
            panel._autoscanTop = y
            if box.ClearAllPoints then box:ClearAllPoints() end
            box:SetPoint("TOPLEFT", host, "TOPLEFT", layout.inset, -y)
        end
        y = y + layout.autoscanRow
    end
    local top = math.min(y + layout.bandGap, layout.bandFloor)
    if panel._bandTop == top or type(progress.SetPoint) ~= "function" then return end
    panel._bandTop = top
    if progress.ClearAllPoints then progress:ClearAllPoints() end
    progress:SetPoint("TOPLEFT", host, "TOPLEFT", layout.inset, -top)
end

-- `p` is optional so a caller that already read the scanner (the ticker) does not
-- read it twice; every other call site just wants the panel brought up to date.
local function refreshPanel(p, percent, force)
    if not panel then return end
    -- FIRST, and outside everything below: the dock mounts at fan-out priority 40
    -- and this file's own handler runs at 20, so the sub-tab that carries this view
    -- does not exist yet on the visit that builds the panel. The hand-over is
    -- latched, so once it has happened this is one read of the dock's mode a tick
    -- (the release edge), and it is pcall'd because a refresh that died here would
    -- cost the panel every cell —
    -- the one thing a presentation change must not be able to do.
    pcall(ensureStatusDocked)
    p = p or scanProgress()
    if force or bodyCooldown <= 0 then
        -- MINUS the tick doing the rebuilding. `= BODY_REFRESH_TICKS` here meant five
        -- decrements followed by a rebuild on the SIXTH tick, so the constant named 5
        -- and the body refreshed every 6 — the sort of drift that makes a measured
        -- cadence disagree with the constant it is supposed to be reading.
        bodyCooldown = BODY_REFRESH_TICKS - 1
        if panel.body and panel.body.SetText then
            setTextIfChanged(panel.body, statusLines())
        end
        if panel.holdings and panel.holdings.SetText then
            setTextIfChanged(panel.holdings, holdingsLines() or "")
        end
        if panel.signOff and panel.signOff.SetText then
            setTextIfChanged(panel.signOff, signOffLine() or "")
        end
        refreshAutoscan()
        -- THE ASSEMBLY GOT ALL THE WAY HERE, counted. Both columns above are built by
        -- cross-file reads evaluated as the ARGUMENT to setTextIfChanged, so a raise
        -- in any of them unwinds past this line — and the REGION keeps the last string
        -- it was given, so the player is left looking at the panel as it stood before
        -- the reader broke: stale, plausible, and refreshed never again. The memo in
        -- setTextIfChanged only suppresses a redundant SetText; what freezes the panel
        -- is that SetText is never REACHED, so removing the memo would not remove the
        -- freeze. A frozen panel and a panel with nothing new to say render
        -- byte-identically; a count that only a completed assembly advances is what
        -- tells them apart, and there is no other tell to have.
        --
        -- LAST STATEMENT OF THE BRANCH, and the position is the design. At the top it
        -- would count ATTEMPTS and stand for nothing. At the end of refreshPanel it
        -- would keep advancing on the four ticks in five that skip the body entirely
        -- — the cadence that makes a dead body invisible. Between the two writes above
        -- it would count a refresh whose holdings column had already died. What it
        -- does NOT speak for is the second half of this function — refreshProgress,
        -- the idle and hint lines, both button blocks — so a raise down there would
        -- freeze those regions while the count kept beating. That blind spot is empty
        -- today (every read below is pcall'd, or is one the columns above share and so
        -- stops the count anyway) and opens the moment an unguarded reader lands in it.
        --
        -- tonumber, not `or 0`: this field hangs off a frame published under a global
        -- name, so a foreign write can leave a string in it, and `or 0` guards only
        -- nil — the arithmetic would then raise HERE, upstream of everything below,
        -- costing the panel its progress band and both button states on every body
        -- tick (measured: 10 combat checks in twelve ticks where a healthy panel makes
        -- 12). The instrument must not be able to break what it instruments. Same
        -- idiom this file already applies to `af.numTabs`.
        --
        -- Nothing in the addon reads it, deliberately — it is the off-client handle
        -- on a state no screenshot shows, as `bar.track` below is the handle on the
        -- progress bar's parenting. A field on OUR OWN frame, unlike the weak table
        -- setTextIfChanged keeps: this file already hangs the title, both columns and
        -- both buttons off it, and none of that is a Blizzard widget's namespace.
        -- ON THE BODY'S CADENCE, because the badge mirrors the verdict the body's
        -- first line carries and the two must not be able to move apart. ABOVE the
        -- heartbeat, so that line keeps being the branch's last statement and keeps
        -- meaning what its comment says it means — a badge that could not be set is
        -- a refresh that did not complete, exactly like a column that could not.
        refreshBadge()
        panel.bodyRenders = (tonumber(panel.bodyRenders) or 0) + 1
    else
        bodyCooldown = bodyCooldown - 1
    end
    refreshProgress(p, percent)
    -- AFTER the band, which is what it reads. pcall'd for the reason the hand-over at
    -- the top is: a presentation step that raised must not cost the buttons below.
    pcall(fitBodyToBand)
    pcall(placeBand, p)
    if panel.scanButton then
        -- Disabled while a sweep is live: StartScan would only refuse ("a scan is
        -- already running"), and an in-flight crawl is exactly when a player is most
        -- likely to press it. GetScanProgress is Scanner's read-only accessor and
        -- always answers a fresh table, never the crawl itself.
        --
        -- And disabled wherever the lane is SHUT, which is the larger case: on plain
        -- Era and Hardcore — two of Classic's most-played modes, both shipping this
        -- file — IsScanUploadSupported is false for every region, so StartScan
        -- returned after printing its refusal TO CHAT, which sits behind the auction
        -- house window a player is looking at. Nothing on the panel moved. An
        -- always-enabled button whose only feedback lands where the player is not
        -- looking is a dead affordance; the hover reason above names the same cause.
        --
        -- And at a NEUTRAL house, where the crawl stands down on the manual path as well
        -- (`neutralHouse`): the idle band says why, and so does the hover.
        offerPress(panel.scanButton, not (p.running or scanLaneShut() or neutralHouse()))
    end
    if panel.syncButton then
        -- The SAME rule, on the button that did not have it. RequestSync refuses in
        -- combat (Core.lua's first rung) and prints the refusal to chat, behind this
        -- window — so the enabled button did nothing a player could see, which is
        -- exactly what the sibling button above is greyed to avoid.
        --
        -- Greyed for combat ALONE, never for a running scan. RequestSync deliberately
        -- does not refuse mid-scan — the player's explicit save outranks a partial
        -- sweep, and Core.lua's own comment concedes the cost — so greying it there
        -- would take back a decision that file deliberately leaves with the player.
        -- The hover line says what it costs instead.
        offerPress(panel.syncButton, not syncBlocked())
    end
end

-- The indicator answers to the sweep, not to our tab: it is up on Browse, Bids and
-- Auctions alike, and down the moment the sweep settles. It is also a CHILD of the
-- auction frame, so a player who closes the window has already stopped seeing it —
-- the auctionHouseShown() arm is what stops us from claiming otherwise (and what
-- takes the flag down before the next visit re-shows the frame).
local function refreshIndicator(p, percent)
    if not indicator then return end
    if not (p.running and auctionHouseShown()) then
        if indicator.Hide then indicator:Hide() end
        return
    end
    if indicator.text and indicator.text.SetText then
        setTextIfChanged(indicator.text, indicatorLine(p, percent))
    end
    if indicator.Show then indicator:Show() end
end

-- IsShown is the frame's OWN flag, not effective visibility — which is the property
-- wanted here: Blizzard's AuctionFrame_OnShow (Blizzard_AuctionUI.lua:367-376)
-- clicks tab 1 on every open, so a panel left flagged shown by a closed window is
-- put back down by Blizzard's own reset before the player sees it.
local function panelIsShown()
    return (panel and panel.IsShown and panel:IsShown()) and true or false
end

-- Does anything on screen still need a tick? Two independent reasons, and the chain
-- runs while EITHER holds. Neither survives the auction house closing.
--
-- The frame probe alone FAILS OPEN — both of auctionHouseShown's refusals answer
-- "still open", deliberately, since our frames are children of the auction frame and
-- a closed window takes them off screen whatever we believe. Combined with a panel
-- the player left open, that gave a client which cannot answer IsShown a 1 Hz chain
-- for the rest of the session, refreshing a panel nobody can see. The scanner
-- already holds the authoritative bit: it maintains `ahOpen` from the real
-- AUCTION_HOUSE_SHOW/CLOSED pair, and publishing it as a READ is how this file gets
-- an event-driven end-of-visit signal WITHOUT registering AUCTION_HOUSE_CLOSED —
-- which Scanner.lua owns and which claiming here would silently replace.
--
-- `open == false` and not `not open`: nil means the scanner has not been told
-- anything yet this session, which is not the same claim as "the window is shut" —
-- StartScan makes the identical distinction on the identical field.
local function tickWanted(p)
    if not auctionHouseShown() then return false end
    if BBB.IsAuctionHouseOpen then
        local ok, open = pcall(BBB.IsAuctionHouseOpen, BBB)
        if ok and open == false then return false end
    end
    if panelIsShown() then return true end
    if not indicator then return false end
    p = p or scanProgress()
    return p.running and true or false
end

-- One second, and ONLY while tickWanted. The chain re-arms itself from inside its
-- own callback and simply stops otherwise, so a player who never opens our tab and
-- never runs a scan pays nothing, and one who closes the auction house — or whose
-- sweep just finished — stops paying within a second.
local function scheduleRefresh(p)
    if refreshScheduled then return end
    -- `p` is the progress table the caller has already read, threaded through so the
    -- tick does not ask the scanner twice: with the panel closed and only the
    -- indicator live, the arm's own tickWanted was a second GetScanProgress call —
    -- and each one allocates a fresh ten-field table by contract.
    if not tickWanted(p) then return end
    -- THROUGH THE SHARED ARM (Constants.lua's BBB.ClientAfter), which contains the
    -- NAMESPACE read as well as the call. `_G.C_Timer and C_Timer.After` was not a
    -- guard: `and` short-circuits on nil and false alone, so a co-resident addon
    -- that left a function (or a number, or a boolean) in that ordinary global
    -- reached the index and raised one expression BEFORE the pcall meant to contain
    -- it — out of the Scan-now OnClick, which has nothing above it to catch it.
    --
    -- The flag is armed only once the arm has RETURNED true. Set before it, a
    -- refused arm would leave it true for the rest of the session and no surface
    -- would ever refresh again — a single-flight guard turning a dropped tick into a
    -- dead chain. NOTHING TO CLEAR on the refused path, though: refreshScheduled has
    -- exactly two readers, this function's own early return and the callback below
    -- that clears it, and neither reads it as work owed — so leaving it false is the
    -- whole unwind, and the next caller simply tries again.
    local armed = BBB.ClientAfter(1, function()
        refreshScheduled = false
        -- pcall: this runs in a bare timer closure, where a raise is swallowed by
        -- the global error handler and nothing re-arms. The re-arm is the LAST
        -- statement and needs its own, for exactly that reason: a throw here would
        -- stop the chain silently, with both surfaces frozen mid-sweep.
        --
        -- ONE read of the scanner and ONE percentage per tick, threaded into both
        -- surfaces: ScanSharePercent is pure over its argument, so the three
        -- independent calls it used to take were guaranteed to agree — and the
        -- comment claiming one computation behind the line, the bar and the header
        -- was true of the value rather than of the evaluation.
        local ticked = scanProgress()
        local share = sharePercent(ticked)
        if panelIsShown() then pcall(refreshPanel, ticked, share) end
        pcall(refreshIndicator, ticked, share)
        pcall(scheduleRefresh, ticked)
    end)
    if armed then refreshScheduled = true end
end

-- Our own frames carry global names, unlike the tab button's, whose name is
-- Blizzard's contract. Ours is ordinary WoW practice — a named frame is
-- addressable from a macro, another addon or /framestack — and it is the only
-- handle an off-client test has on a panel nobody can screenshot. The two ROOTS
-- are named and the pieces inside them are not: a global per sub-frame is a global
-- another addon can collide with, and every piece is reachable through its root.
local PANEL_NAME = "BootyBayBrokerAuctionPanel"
local INDICATOR_NAME = "BootyBayBrokerScanIndicator"

-- ── The panel's layout, as named quantities ─────────────────────────────────
-- Derived, not chosen. The panel is anchored TOPLEFT (22, -75) / BOTTOMRIGHT
-- (-74, 40) inside Blizzard's 832 x 447 AuctionFrame, so the well it gets is
-- 736 x 332 — and every offset below is a fraction of that, on a 4-px scale, rather
-- than one of the eleven unrelated constants this file used to carry.
--
-- Named because the RELATIONSHIPS are what the suite asserts: the two columns do not
-- overlap, the progress band matches the left column's width, the bar sits inside
-- the band a text line below its top, and the second button sits a gutter past the
-- first. A deliberate re-layout moves these numbers and keeps every pin.
--
-- THE WELL IS INSET (PANEL_INSET, the theme's `lg`), and that is the change from the
-- full-bleed panel this used to be: every cell, the badge, both buttons and the band
-- stood on the well's 1-unit border, so the first word of the verdict and the corner
-- of Scan now touched the line they sit inside. The status view's own frame still
-- spans the well (its ground and its border are the well's edge); everything drawn on
-- it starts one inset in. 12 + 440 + 24 + 248 + 12 = 736.
local PANEL_WIDTH = 736
local PANEL_INSET = 12
local COLUMN_GUTTER = 24
local COLUMN_WIDTH = 440
-- One text line of the panel's 10-px face, which is what the bar has to clear: the
-- band's line and the bar were 0-2 px apart, and the strings that render there are
-- full of descenders ("scanning", "page", "waiting").
local LINE_BOX = 14
-- The body's leading: the lines are separate facts, not a paragraph.
local BODY_SPACING = 4
-- The column headings ("This auction house", "Your account"): one row of the small
-- face, then a gap, then the column's first line. The body and the holdings start
-- under them at BODY_TOP.
local HEADING_GAP = 6
local BODY_TOP = PANEL_INSET + LINE_BOX + HEADING_GAP
-- The automatic-scan check box (where /bbb autoscan exists): one control row, a gap
-- under the body.
local AUTOSCAN_ROW = 22
local AUTOSCAN_GAP = 8
-- The buttons: a floor, the padding a caption gets past it, and the gutter between
-- them. 120 is what "Scan now" and "Sync now" have always occupied, so enUS pixels
-- do not move.
local BUTTON_MIN_WIDTH = 120
local BUTTON_PADDING = 24
local BUTTON_HEIGHT = 22
local BUTTON_GUTTER = 8
-- The re-skin's own two quantities, both derived from the button row rather than
-- chosen: the footer rule sits one comfortable gap above the buttons, and the gutter
-- rule keeps the same gap off it.
local FOOTER_RULE_Y = PANEL_INSET + BUTTON_HEIGHT + 10
local RULE_INSET = 4
-- The well's height where it is SHORTEST: under the dock's tab row the status view's
-- slot is the 332-px well less the row and its top gap (UI.DOCK_WELL_INSET's
-- neighbours in UI/AHDock.lua: 8 + 22), and every cap below is derived against it so
-- it holds in both mounts.
local PANEL_HEIGHT = 332
local SLOT_HEIGHT = PANEL_HEIGHT - 30
-- The idle sentence's line cap (see its cell): the longest sentence it carries takes
-- three rows of the column translated or not, and a fourth is the margin for a face
-- whose glyphs run wider than the column's 71-glyph budget assumes — Cyrillic's do.
local IDLE_MAX_LINES = 4
-- THE BAND FOLLOWS THE BODY. It stands one BAND_GAP under the body (and the check box,
-- where there is one), measured, so a two-line verdict no longer sits over a 100-unit
-- void with the sentence that names Scan now stranded at the bottom of the column. It
-- moves only when the body's rendered height changes, which happens on the body's own
-- slow cadence and never while a sweep runs (`placeBand` freezes it then), so starting
-- or settling a scan still moves nothing. BAND_FLOOR is the lowest it may start: its
-- tallest occupant (the idle sentence's four rows) still ends a rule inset above the
-- footer rule of the shortest slot.
local BAND_GAP = 12
local BAND_HEIGHT = 30
local BAND_FLOOR = SLOT_HEIGHT - FOOTER_RULE_Y - RULE_INSET - IDLE_MAX_LINES * LINE_BOX
-- The body's LINE CAP: every row it may occupy above the lowest band, with the check
-- box under it. The body FOLDS since the translated locales shipped (#164): its verdict
-- is the sentence naming the fix, up to three rows translated, and a single truncated
-- row cut exactly that instruction off. Past the cap the LAST row truncates.
local BODY_MAX_LINES = math.floor((BAND_FLOOR - BAND_GAP - AUTOSCAN_GAP - AUTOSCAN_ROW
    - BODY_TOP + BODY_SPACING) / (LINE_BOX + BODY_SPACING))
-- The body's cap while the band SHOWS NOTHING: down to the footer rule. The band is
-- empty exactly where the verdict already names why the scan lane is shut, and there
-- the verdict is the panel's longest (the policy sentence plus the app-source line).
-- No sweep can start in that state (the lane is shut until a /reload), so the band
-- never takes its rows back from under the body.
local BODY_OPEN_MAX_LINES = math.floor((SLOT_HEIGHT - FOOTER_RULE_Y - RULE_INSET
    - AUTOSCAN_GAP - AUTOSCAN_ROW - BODY_TOP + BODY_SPACING) / (LINE_BOX + BODY_SPACING))
-- The progress bar: as wide as the line above it and as tall as the dock's scan bar
-- (UI/AHDock.lua's Scan tab), so the two hosts of one scan draw one bar. It was 240 x
-- 10 in Blizzard's status-bar art and gold, beside a dock bar in the theme's accent.
local BAR_WIDTH = COLUMN_WIDTH
local BAR_HEIGHT = 6
-- The TITLE's bound, and the one quantity here derived from the INDICATOR's box
-- rather than from the panel's own well: those two are the only things of ours that
-- share Blizzard's header row. The title is anchored to the AUCTION FRAME's TOP, so
-- it is centred on x=416 — half of 832, not the panes' own x=379 — and a centred
-- FontString grows BOTH ways. The indicator's box starts at x=510 (TOPRIGHT -142 of
-- the same 832-wide frame, 180 wide), so 2 x (510 - 416) = 188 is the width at which
-- the two would meet: 180 keeps 4 px on each side, the same clearance the box itself
-- keeps from the search button's column.
local TITLE_WIDTH = 180
-- The right column's LINE CAP. It runs from under its heading to the footer rule with
-- nothing under it, so it folds into all of that (#164): "characters tracked: 0 ·
-- character sync is off in the desktop app" (STATUS_CHARACTERS_CLOSED joins with
-- " · ") is about 300 units against the column's 248 in English and twice that in
-- Russian, and truncated it lost the half that names the fix.
local HOLDINGS_MAX_LINES = math.floor(
    (SLOT_HEIGHT - FOOTER_RULE_Y - RULE_INSET - BODY_TOP + BODY_SPACING)
    / (LINE_BOX + BODY_SPACING))
-- The state badge's box. Glyph-only (see refreshBadge), so it is one square rather
-- than a pill sized to a word — as wide as the automatic-scan check box under it
-- (UI.CHECK_BOX_SIZE), so the verdict and the check box's words start on one x.
local BADGE_BOX = 20
-- The left column's hanging indent where the badge stands in front of it: the badge's
-- box and one gap of the panel's 4-px scale. The body keeps its column's right edge,
-- so the gutter and the right column do not move.
local BODY_INDENT = BADGE_BOX + 4

-- The badge's box (LINE_BOX + 2 tall, room for its glyph) is CENTRED ON THE VERDICT'S
-- FIRST LINE rather than hung from the body's top. The glyph is centred in the box,
-- and the box used to start at the body's top while that first line is one step of
-- the theme's `small` face tall (11): the mark hung about 2 units below the words it
-- marks. So the box's top, below the status view's, is the line's centre less half the
-- box. The line is the step `Theme.font` answers (a step raised for legibility is the
-- one the body draws in); LINE_BOX where the theme cannot say.
local function badgeTop(shell)
    local line = LINE_BOX
    local theme = type(shell) == "table" and shell.Theme or nil
    if type(theme) == "table" and type(theme.font) == "function" then
        local ok, descriptor = pcall(theme.font, "small")
        if ok and type(descriptor) == "table" and type(descriptor.size) == "number"
            and descriptor.size > 0 then
            line = descriptor.size
        end
    end
    return BODY_TOP + line / 2 - (LINE_BOX + 2) / 2
end

-- One panel cell.
--
-- CREATED ON THE FRAME IT IS HANDED, always the panel or the progress section, and
-- that is load-bearing rather than incidental: UI.Label builds its FontString on its
-- parent argument, so the region lands in the PANEL's own `_regions` — the record
-- both price fences walk (test_auction_tab.lua's ownedRegions and support/ui.lua's
-- walkText), and the one whose required-surface floor names `panel.body`,
-- `panel.holdings`, `panel.idle`, `panel.hint` and `panel.progress.text`. A cell
-- created on the status container instead would still be found by those walks, under
-- a path their floor does not know: a guard that goes quiet without ever failing.
-- Where the cell is CARRIED is a separate question, answered by carry() below.
local function cell(owner, opts, inherits)
    local shell = toolkit()
    if shell and type(shell.Label) == "function" then
        local ok, region = pcall(shell.Label, owner, opts)
        if ok and type(region) == "table" then return region end
    end
    if type(owner.CreateFontString) ~= "function" then return nil end
    local made, region = pcall(owner.CreateFontString, owner, nil,
        opts.layer or "ARTWORK", inherits)
    if not made or type(region) ~= "table" then return nil end
    -- The same four decisions UI.Label takes, spelled out for the client that has no
    -- catalog to take them. The FONT is the one thing not restated: the fallback's
    -- whole point is that it inherits a shipped Blizzard font object.
    if region.SetJustifyH then pcall(region.SetJustifyH, region, opts.justify or "LEFT") end
    if type(opts.width) == "number" and region.SetWidth then
        pcall(region.SetWidth, region, opts.width)
    end
    if region.SetWordWrap then
        pcall(region.SetWordWrap, region, opts.wrap and true or false)
    end
    -- And the line cap a folding cell carries, which UI.Label applies on the path
    -- above: without it the body would fold past the band on exactly the client that
    -- has no catalog to cap it.
    if opts.wrap and type(opts.maxLines) == "number" and region.SetMaxLines then
        pcall(region.SetMaxLines, region, opts.maxLines)
    end
    if type(opts.point) == "table" and region.SetPoint then
        pcall(region.SetPoint, region, opts.point[1], opts.point[2], opts.point[3],
            opts.point[4], opts.point[5])
    end
    return region
end

-- Hand a cell to the status container, so ONE Show/Hide takes the whole view down
-- when the player picks another sub-tab. `SetParent` is a Region method on every
-- client that has one, and a client that refuses it keeps the panel's shipped
-- full-bleed layout instead (the caller latches the refusal and never docks): a
-- status view the sub-tab cannot hide would paint through the surface above it,
-- which is worse than not moving at all.
local function carry(region, host)
    if type(region) ~= "table" or type(host) ~= "table" or region == host then
        return false
    end
    if type(region.SetParent) ~= "function" then return false end
    return (pcall(region.SetParent, region, host))
end

-- A hover tooltip on one of our buttons. HookScript rather than SetScript wherever
-- the client offers it: UIPanelButtonTemplate is Blizzard's, and a template that
-- grows its own OnEnter later must not lose it to us. The whole body is
-- feature-detected and pcall'd — GameTooltip is a shared frame every addon writes
-- to, and a button whose tooltip throws would take its click down with it.
-- `caption` is the button's OWN caption, passed in already resolved rather than
-- looked up again: a tooltip headed by a different string from the button it is
-- attached to is the drift a second lookup invites.
-- `reasonFn` is optional and is the state half: a FUNCTION answering a string or nil
-- — named for what it is, since the value it returns is the reason and this is not
-- it — called INSIDE the pcall on every hover. The bodyKey/bodyText pair is a closure
-- constant — `label()` resolves the same string at call time, which is right for
-- locales and useless for state — so a greyed button could explain the action it
-- cannot perform and nothing else, at precisely the moment the player wants to know
-- why it is greyed. SetMotionScriptsWhileDisabled was already enabled so a disabled
-- button CAN speak; this is what it says.
-- The body, as a named local rather than an anonymous closure built fresh inside the
-- pcall on every OnEnter. Per hover rather than per frame, so the cost was never the
-- point — but the pcall wants a function and this one it can have without allocating.
-- A tooltip line's colour from the window's palette at call time (Constants.lua
-- `BBB.PaletteRGB`), with the numbers this file passed before as the fallback for a
-- file set without it.
local function tipInk(token, r, g, b)
    if type(BBB.PaletteRGB) == "function" then
        local ok, pr, pg, pb = pcall(BBB.PaletteRGB, "token", token, r, g, b)
        if ok and type(pr) == "number" and type(pg) == "number" and type(pb) == "number" then
            return pr, pg, pb
        end
    end
    return r, g, b
end

local function drawTooltip(tip, owner, caption, bodyKey, bodyText, reasonFn)
    tip:SetOwner(owner, "ANCHOR_RIGHT")
    -- The three registers of a tooltip the addon writes itself (Theme.lua `tip.head`,
    -- `tip.body`, `tip.reason`): the head and body are the numbers they always were.
    local hr, hg, hb = tipInk("tip.head", 1, 0.82, 0)
    tip:AddLine(caption, hr, hg, hb)
    -- The trailing true is wrap: these are sentences, not captions.
    local br, bg, bb = tipInk("tip.body", 1, 1, 1)
    tip:AddLine(label(bodyKey, bodyText), br, bg, bb, true)
    -- Last, and only when there is one. The warn hue rather than white for the same
    -- reason the verdict is: this is the line saying why something is not available,
    -- and the two panel surfaces that report a closed state should not need two
    -- vocabularies of colour. Both read the palette now: the verdict its warn state
    -- (`verdictInk`), this line the tooltip's reason register, which Theme.lua keeps
    -- at the warn state's hue in every colour-vision column.
    local why = reasonFn and reasonFn()
    if type(why) == "string" and why ~= "" then
        local rr, rg, rb = tipInk("tip.reason", 1, 0.5, 0)
        tip:AddLine(why, rr, rg, rb, true)
    end
    tip:Show()
end

local function attachTooltip(button, caption, bodyKey, bodyText, reasonFn)
    if not button then return end
    local wire = button.HookScript or button.SetScript
    if not wire then return end
    wire(button, "OnEnter", function(self)
        local tip = _G.GameTooltip
        if type(tip) ~= "table" then return end
        if type(tip.SetOwner) ~= "function" or type(tip.AddLine) ~= "function"
            or type(tip.Show) ~= "function" then
            return
        end
        pcall(drawTooltip, tip, self, caption, bodyKey, bodyText, reasonFn)
    end)
    wire(button, "OnLeave", function(self)
        local tip = _G.GameTooltip
        if type(tip) ~= "table" or type(tip.Hide) ~= "function" then return end
        -- Dismiss only a tooltip that is OURS: the shared GameTooltip may already
        -- be showing another addon's content by the time this OnLeave runs (hook
        -- order is not ours to assume), and hiding theirs is the same clobber this
        -- file refuses everywhere else. GetOwner is feature-detected like every
        -- other client call here; a client without it keeps the old behaviour.
        if type(tip.GetOwner) == "function" then
            local ok, owner = pcall(tip.GetOwner, tip)
            if ok and owner ~= nil and owner ~= self then return end
        end
        pcall(tip.Hide, tip)
    end)
end

-- Size a button to the caption it is already carrying, never below the 120 px both
-- have always occupied. UIPanelButtonTemplate gives its FontString no width, so a
-- caption longer than the art OVERFLOWS past the button's edges rather than
-- truncating: the failure is silent, visual, and reaches every translated client at
-- once. deDE's "Jetzt synchronisieren" is 21 glyphs and already exceeds 120.
--
-- The floor is what keeps enUS pixels byte-identical: "Scan now" measures well under
-- it, so both buttons stay exactly 120 wide and the second one's derived x is the
-- same 128 the literal used to hardcode. The same treatment the tab button has
-- always had from PanelTemplates_TabResize, which is why the tab was never at risk.
--
-- THE WHOLE CAPTION, whatever the region is bounded to now. A modern client answers
-- GetStringWidth with the CUT width of a region already given a width, so a press
-- sized once to a short word would be sized to that word ever after; the kit's one
-- measure (`UI.TextWidth`) reads GetUnboundedStringWidth first where the client has it.
-- Without the kit this file takes the same two reads in the same order itself.
local CAPTION_WIDTH_READS = { "GetUnboundedStringWidth", "GetStringWidth" }

local function captionInk(fs)
    local measure = BBB.UI and BBB.UI.TextWidth
    if type(measure) == "function" then
        local ok, ink = pcall(measure, fs, 0)
        -- `ink ~= ink` is NaN: a client that answers one must not size a button to
        -- it, and math.max would happily carry it through.
        if ok and type(ink) == "number" and ink == ink then return ink end
    end
    for _, method in ipairs(CAPTION_WIDTH_READS) do
        if type(fs[method]) == "function" then
            local ok, ink = pcall(fs[method], fs)
            if ok and type(ink) == "number" and ink == ink and ink >= 0 then return ink end
        end
    end
    return nil
end

local function sizeToCaption(button)
    local width = BUTTON_MIN_WIDTH
    -- GetFontString is the client's own accessor for a templated button's caption
    -- region; both it and the measurement are feature-detected and pcall'd like
    -- every other client call in this file.
    if type(button.GetFontString) == "function" then
        local ok, fs = pcall(button.GetFontString, button)
        if ok and type(fs) == "table" then
            local ink = captionInk(fs)
            if ink then width = math.max(width, math.floor(ink) + BUTTON_PADDING) end
        end
    end
    if button.SetSize then button:SetSize(width, BUTTON_HEIGHT) end
end

-- One of the band's two presses (final review design-6). THE KIT'S PRESS where there
-- is a kit, of the kind the caller names: Scan now the primary, Sync now (Save now) the
-- secondary, as the dock's Scan tab and this panel's own Shopping, Auctioning and
-- Cancel tabs already draw theirs. They were Blizzard's red UIPanelButtonTemplate
-- presses standing under the kit's tabs, two visual languages in one well. Sized to
-- its word over the same floor and padding the template path keeps (`fit`: the
-- caption's ink plus `lg` each side, never under 120), and NAMED as it always was, so
-- a macro, /framestack and the suites still reach it by its global.
--
-- WITHOUT THE KIT, Blizzard's template, as the panel shipped: no helper here may fail
-- the build. A kit build that raised after the client published the name has that
-- half-built frame hidden before the template takes the name over.
local function bandPress(host, shell, name, kind, key, fallback)
    if shell and type(shell.Button) == "function" then
        local ok, made = pcall(shell.Button, host, {
            name = name, kind = kind, fit = true, minWidth = BUTTON_MIN_WIDTH,
            height = BUTTON_HEIGHT, key = key, fallback = fallback,
        })
        if ok and type(made) == "table" then return made end
        local orphan = _G[name]
        if type(orphan) == "table" and type(orphan.Hide) == "function" then
            pcall(orphan.Hide, orphan)
        end
    end
    local button = CreateFrame("Button", name, host, "UIPanelButtonTemplate")
    if button then
        if button.SetText then button:SetText(label(key, fallback)) end
        sizeToCaption(button)
    end
    return button
end

local function buildPanel(af)
    local frame = CreateFrame("Frame", PANEL_NAME, af)
    -- The same cooperate-or-stand-down check buildIndicator applies to its one
    -- global and ensureTab applies to the tab button. Without it the panel root was
    -- the one named frame this file would keep after the client published something
    -- else under our name — a visible orphan the module local could no longer find,
    -- and (since `panel` stayed nil) one nothing could ever hide again.
    if _G[PANEL_NAME] ~= frame then
        if frame and frame.Hide then pcall(frame.Hide, frame) end
        return
    end
    -- The legacy AuctionFrame's content well. The right inset is -74 rather than
    -- -66: Blizzard's own three panes are 758 wide anchored to the frame's TOPLEFT,
    -- so -66 put our right edge at x=766, eight pixels PAST where the client's own
    -- content stops and into the frame's right art. Nothing drew out there, but the
    -- comment that used to call these "the standard legacy panel insets" was
    -- load-bearing documentation a widening would have trusted. Flush with the panes
    -- now, and the well is 736 x 332.
    --
    -- The frame's LOOK in game remains an owner verification step (no WoW client is
    -- reachable from CI); what the suite pins is the ARITHMETIC — every offset below
    -- is asserted as a relationship against Blizzard's published geometry rather
    -- than as a pixel.
    if frame.SetPoint then
        frame:SetPoint("TOPLEFT", af, "TOPLEFT", 22, -75)
        frame:SetPoint("BOTTOMRIGHT", af, "BOTTOMRIGHT", -74, 40)
    end
    if frame.Hide then frame:Hide() end

    -- ── The status view's own surface ───────────────────────────────────────
    -- The owner rejected this panel as unacceptable next to TSM's frames, and the
    -- shortest honest description of why is that it had no surface: bare cells over
    -- the auction house's parchment, with the well's black bottom half showing
    -- through. UI.Panel is the ground and the border under all of it.
    --
    -- FULL-BLEED, with no padding of its own, and that is arithmetic rather than
    -- taste: the two columns below are 440 + 32 + 264 against a 736-px well, so a
    -- container inset from the well would run the right column off its own edge.
    -- The border therefore lands on the well's boundary, which is already inset from
    -- Blizzard's frame art by the panel's own anchors.
    --
    -- Created BEFORE the dock's reserved region at the bottom of this function, so
    -- the dock's tab bar and surfaces draw over this ground rather than under it:
    -- two children of one parent at the same frame level draw in creation order.
    local status = nil
    local shell = toolkit()
    if shell and type(shell.Panel) == "function" then
        local built, made = pcall(shell.Panel, frame, {
            bg = "bg.panel", border = "line.hard",
            point = {
                { "TOPLEFT", frame, "TOPLEFT", 0, 0 },
                { "BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, 0 },
            },
        })
        if built and type(made) == "table" then status = made end
    end
    -- A client with no catalog has no container, no dock and nothing to be carried
    -- by, so the cells anchor to the panel exactly as they always did. `host` is the
    -- one place that difference is expressed; nothing below asks about it again.
    local host = status or frame
    frame.status = status
    -- Whether the sub-tab can take this view down, answered by the BUILD rather than
    -- assumed by the hand-over: `carry` is false on a client whose regions refuse a
    -- new parent, and a view the tab cannot hide must never be docked (see
    -- ensureStatusDocked). Starts true only where there is a container to carry into.
    statusHosted = status ~= nil
    statusDocked = false

    if frame.CreateFontString then
        -- THE TITLE, IN BLIZZARD'S OWN TITLE BAND. All three Blizzard panes put
        -- their title at the FRAME's top, centred on x=379 at y=-18, and all three
        -- are hidden while our tab is up — so on our tab that entire band rendered
        -- EMPTY, and our title sat 57 px lower in a different alignment and a
        -- different face, which is the largest "an addon bolted this on" tell the
        -- surface had. Parented to the panel (so it still hides with it) and
        -- ANCHORED to the auction frame, in Blizzard's own 12-px face.
        --
        -- The clearance is against the INDICATOR's box, which is the only other
        -- thing of ours in this row, and it is a BOUND rather than an assumption
        -- about the shipped English: a FontString with one anchor and no width sizes
        -- itself to its CONTENT and WoW frames do not clip children — the rule this
        -- file already states for the band's two lines and for the indicator's own,
        -- both of which were bounded for it. AH_TAB_TITLE is a shipped,
        -- translator-editable key with a reader, so an unbounded title is a
        -- descriptive translation away from painting through a live scan counter.
        -- TITLE_WIDTH carries the arithmetic; past it the string truncates.
        -- THE TITLE IS NOT CARRIED by the status view, and it is the only cell that
        -- is not: it sits in Blizzard's own header band ABOVE the well the sub-tabs
        -- divide, so a tab that took it down would blank a row of Blizzard's window
        -- rather than a row of ours.
        --
        -- CENTER, and one line truncated rather than wrapped: a second row would
        -- paint into the band Blizzard's own pane content starts in. Both are the
        -- catalog's options now, applied by the same code that applies them
        -- everywhere else rather than by four feature-detected calls here.
        local title = cell(frame, {
            font = "head", color = "accent", layer = "ARTWORK",
            justify = "CENTER", width = TITLE_WIDTH, wrap = false,
            point = { "TOP", af, "TOP", 0, -18 },
        }, "GameFontNormal")
        -- SET ONCE, here. It was being re-set on every refresh with a constant
        -- string, and SetText on a FontString is not free. The call-time locale rule
        -- is satisfied without the repetition: buildPanel runs at the first
        -- auction-house visit, long after Locales/enUS.lua has loaded.
        if title and title.SetText then title:SetText(label("AH_TAB_TITLE", "BootyBayBroker")) end
        -- CARRIED INTO A BAND OF ITS OWN, a transparent frame over exactly the box the
        -- title occupies: a string drawn 57 px above the panel it belongs to was a
        -- string outside its parent, which is how a region that has run off its pane
        -- reads to every layout check this program has. The band is the panel's child,
        -- so the title still hides with the panel; the title keeps its own anchor, and
        -- stays created by the panel, where both price fences walk it. One row of the
        -- panel's own 22-px control rhythm tall, which holds the title's one line.
        local band = CreateFrame("Frame", nil, frame)
        if band and band.SetPoint then
            band:SetPoint("TOP", af, "TOP", 0, -18)
            if band.SetSize then band:SetSize(TITLE_WIDTH, BUTTON_HEIGHT) end
            carry(title, band)
        end
        frame.titleBand = band
        frame.title = title

        -- TWO COLUMNS. The panel is a 736 x 332 well and the content used one
        -- 460-px column of it, so 38% of the width was empty by construction while
        -- six unrelated facts read as one undifferentiated list. The split is by
        -- QUESTION, and each column now SAYS which question it answers: the left is
        -- what this addon is doing at this auction house (the verdict, the last saved
        -- scan, the switches), the right is what it holds for the player's account
        -- (the counters). The diagnostic identity is the footer's (`signOffLine`).
        --
        -- The headings are small and dim, a label over a column rather than a title:
        -- the title of the whole panel is in Blizzard's header band above the well.
        local holdingsX = PANEL_INSET + COLUMN_WIDTH + COLUMN_GUTTER
        local holdingsWidth = PANEL_WIDTH - holdingsX - PANEL_INSET
        local headHouse = cell(frame, {
            font = "small", color = "text.mid", layer = "ARTWORK",
            justify = "LEFT", width = COLUMN_WIDTH, wrap = false,
            point = { "TOPLEFT", host, "TOPLEFT", PANEL_INSET, -PANEL_INSET },
        }, "GameFontDisableSmall")
        if headHouse then
            if headHouse.SetText then
                headHouse:SetText(label("AH_TAB_HEAD_HOUSE", "This auction house"))
            end
            if not carry(headHouse, status) then statusHosted = false end
        end
        frame.headHouse = headHouse
        local headAccount = cell(frame, {
            font = "small", color = "text.mid", layer = "ARTWORK",
            justify = "LEFT", width = holdingsWidth, wrap = false,
            point = { "TOPLEFT", host, "TOPLEFT", holdingsX, -PANEL_INSET },
        }, "GameFontDisableSmall")
        if headAccount then
            if headAccount.SetText then
                headAccount:SetText(label("AH_TAB_HEAD_ACCOUNT", "Your account"))
            end
            if not carry(headAccount, status) then statusHosted = false end
        end
        frame.headAccount = headAccount

        -- FOLDING, up to BODY_MAX_LINES rows (see its comment): a line longer than
        -- the column takes a second row and pushes the blocks under it down, and the
        -- band under the body follows it (`placeBand`).
        --
        -- INDENTED where the state badge stands in front of it (see the badge's
        -- cell below): the badge mirrors the verdict this body's first line carries,
        -- so it sits at the start of that line rather than in a corner of its own.
        local indent = (status and shell and type(shell.Badge) == "function")
            and BODY_INDENT or 0
        local body = cell(frame, {
            font = "small", color = "text.hi", layer = "ARTWORK",
            justify = "LEFT", width = COLUMN_WIDTH - indent, wrap = true,
            maxLines = BODY_MAX_LINES,
            point = { "TOPLEFT", host, "TOPLEFT", PANEL_INSET + indent, -BODY_TOP },
        }, "GameFontHighlightSmall")
        if body then
            if body.SetJustifyV then body:SetJustifyV("TOP") end
            -- The lines are separate facts, not a paragraph, and the default zero
            -- leading runs them together at this font size.
            if body.SetSpacing then body:SetSpacing(BODY_SPACING) end
            if not carry(body, status) then statusHosted = false end
        end
        frame.body = body
        -- Both of the body's caps, for the refresh that picks between them
        -- (fitBodyToBand), which runs above the constants' definitions — and, for the
        -- same reason, the quantities `placeBand` stacks the column with.
        frame._bodyCap, frame._bodyOpenCap = BODY_MAX_LINES, BODY_OPEN_MAX_LINES
        frame._column = {
            inset = PANEL_INSET, bodyTop = BODY_TOP, lineBox = LINE_BOX,
            autoscanGap = AUTOSCAN_GAP, autoscanRow = AUTOSCAN_ROW,
            bandGap = BAND_GAP, bandFloor = BAND_FLOOR,
        }

        local holdings = cell(frame, {
            font = "small", color = "text.hi", layer = "ARTWORK",
            -- FOLDING, up to HOLDINGS_MAX_LINES rows (see its comment).
            justify = "LEFT", wrap = true, maxLines = HOLDINGS_MAX_LINES,
            -- Stops one inset inside the well's right edge.
            width = holdingsWidth,
            point = { "TOPLEFT", host, "TOPLEFT", holdingsX, -BODY_TOP },
        }, "GameFontHighlightSmall")
        if holdings then
            if holdings.SetJustifyV then holdings:SetJustifyV("TOP") end
            if holdings.SetSpacing then holdings:SetSpacing(BODY_SPACING) end
            if not carry(holdings, status) then statusHosted = false end
        end
        frame.holdings = holdings

        -- THE SIGN-OFF, on the button row, right-aligned and dim: the data key, the
        -- game version and the versions a bug report needs, where an identifier
        -- reads as an address rather than as the fourth fact of a column. Bounded to
        -- the room the two buttons leave; past it the line truncates.
        local signOff = cell(frame, {
            font = "small", color = "text.low", layer = "ARTWORK",
            justify = "RIGHT", wrap = false,
            width = PANEL_WIDTH - 2 * PANEL_INSET - 2 * BUTTON_MIN_WIDTH
                - BUTTON_GUTTER - 2 * BUTTON_PADDING,
            point = { "RIGHT", host, "BOTTOMRIGHT", -PANEL_INSET,
                PANEL_INSET + BUTTON_HEIGHT / 2 },
        }, "GameFontDisableSmall")
        if signOff then
            if not carry(signOff, status) then statusHosted = false end
        end
        frame.signOff = signOff
    end

    -- ── The progress section ────────────────────────────────────────────────
    -- UNDER THE BODY, one gap below what it measured (`placeBand`), and above the
    -- buttons, in space nothing else uses: the body is top-anchored and the band's
    -- anchor moves only when the body's own height does — never while a sweep runs —
    -- so a section that appears and disappears down here cannot move a line of it.
    -- Reserved, never inserted: the layout does not jump when a scan starts.
    --
    -- It used to stand at a FIXED offset 200 units down, and the difference is where
    -- the slack goes: under a short verdict that left a 100-130 unit void between the
    -- body and the sentence naming Scan now. Placed here first at its floor, the
    -- lowest it may ever stand, until the first body render measures where it goes.
    local progress = CreateFrame("Frame", nil, host)
    if progress then
        if progress.SetPoint then
            progress:SetPoint("TOPLEFT", host, "TOPLEFT", PANEL_INSET, -BAND_FLOOR)
        end
        -- The band matches the left column: the line in it is a sentence about the
        -- same subject and wrapping the two differently would read as two columns.
        if progress.SetSize then progress:SetSize(COLUMN_WIDTH, BAND_HEIGHT) end
        if progress.Hide then progress:Hide() end

        if progress.CreateFontString then
            -- CREATED ON THE SECTION, like every other cell on its own owner: the
            -- fence walks this one as `panel.progress.text`, through the handle the
            -- panel keeps on the section. The section is already carried, so this
            -- region needs no hand-over of its own.
            local text = cell(progress, {
                font = "small", color = "text.hi", layer = "ARTWORK",
                justify = "LEFT",
                point = { "TOPLEFT", progress, "TOPLEFT", 0, 0 },
                -- BOUNDED TO THE COLUMN, and this was the last unbounded FontString on
                -- the panel. The band's other two rows were bounded when the overhaul
                -- found the shut-lane sentence running across the gutter; this one —
                -- the row those two share — was left sized to its own content, and the
                -- same pair of facts applies to it unchanged: a FontString with one
                -- anchor and no width sizes itself to its TEXT, and WoW frames do not
                -- clip children unless SetClipsChildren is set. So the widest sentence
                -- this row can render simply ran off the 440-px column and painted
                -- across the gutter into the holdings counters.
                --
                -- The shipped English does not reach that today and the copy ceiling
                -- in test_scan_outcome is what keeps it from starting to
                -- (every_outcome_sentence_fits_the_line_it_is_rendered_on pins the
                -- longest at 71 characters against this column's measured 71-character
                -- budget). But a ceiling on OUR copy is not a bound on the row:
                -- OUTCOME_* and every AH_TAB_SCAN_* segment are translator-editable
                -- keys, and a German verdict is a descriptive translation away from
                -- painting over the right column. The ceiling stays and keeps its
                -- meaning — with it held, nothing here ever truncates.
                --
                -- TRUNCATED rather than wrapped, unlike the idle sentence and the hint
                -- beside it, and the geometry is why: those two are the band's LOWER
                -- and only rows in the states that show them, with ~78 px of reserved
                -- panel underneath to fold into, while this row always has a neighbour
                -- directly beneath it — the bar while a scan runs, the hint when one
                -- has settled. A fold here would paint onto whichever of the two is
                -- up. Same trade, and the same call, as the header indicator's line.
                width = COLUMN_WIDTH, wrap = false,
            }, "GameFontHighlightSmall")
            progress.text = text
        end

        -- THE KIT'S BAR where there is a kit (final review design-6, hosts-4): the one
        -- the dock's Scan tab draws, the theme's accent on the flat white over the
        -- kit's track, so one product shows one scan-progress component. It carries its
        -- own track and its own no-StatusBar fallback (a texture fill), and is driven
        -- by its pair (`SetProgress`, see fillBar). A whole text line below the band's
        -- top, as the bar it replaces stood.
        local bar = nil
        if shell and type(shell.ProgressBar) == "function" then
            local okKit, made = pcall(shell.ProgressBar, progress, {
                width = BAR_WIDTH, height = BAR_HEIGHT,
                point = { "TOPLEFT", progress, "TOPLEFT", 0, -(LINE_BOX + 4) },
            })
            if okKit and type(made) == "table" and type(made.SetProgress) == "function" then
                bar = made
                if bar.Hide then bar:Hide() end
            end
        end
        -- WITHOUT THE KIT, the client's own StatusBar in Blizzard's art, as the panel
        -- shipped. CreateFrame RAISES on a frame type the client does not know, so the
        -- call is pcall'd and the result is then probed for the two methods that drive
        -- it. A bar we cannot drive is worse than no bar, and text-only is a complete
        -- surface on its own: progressLine already carries the percentage, so the
        -- degraded path loses decoration, not information.
        local okBar = bar ~= nil
        if not bar then okBar, bar = pcall(_G.CreateFrame, "StatusBar", nil, progress) end
        if not (okBar and type(bar) == "table"
            and (type(bar.SetProgress) == "function"
                or (type(bar.SetMinMaxValues) == "function"
                    and type(bar.SetValue) == "function"))) then
            bar = nil
        end
        if bar and type(bar.SetProgress) ~= "function" then
            -- A whole text line below the band's top, not 14 px into it: the line
            -- above is a 10-px face whose box runs 12-14 px, so the descenders in
            -- "scanning" and "page" were landing 0-2 px off the bar — and the bar
            -- then left 4 px of the band unused underneath itself.
            if bar.SetPoint then
                bar:SetPoint("TOPLEFT", progress, "TOPLEFT", 0, -(LINE_BOX + 4))
            end
            if bar.SetSize then bar:SetSize(BAR_WIDTH, BAR_HEIGHT) end
            if bar.SetStatusBarTexture then
                bar:SetStatusBarTexture("Interface\\TargetingFrame\\UI-StatusBar")
            end
            -- The same gold the percentage is written in: one accent, used twice.
            if bar.SetStatusBarColor then bar:SetStatusBarColor(1, 0.82, 0) end
            -- A fraction, so the bar never has to be re-scaled when a total moves
            -- mid-sweep (recordListingTotal allows exactly that).
            bar:SetMinMaxValues(0, 1)
            bar:SetValue(0)
            if bar.Hide then bar:Hide() end
            if bar.CreateTexture then
                -- ON THE BAR, not on the section. refreshProgress hides the bar
                -- whenever no honest percentage can be claimed, and a texture is
                -- taken off screen by its PARENT's Hide — a sibling parented to
                -- the section would keep painting its dark rail through exactly
                -- the indeterminate states the hide exists for, which reads as a
                -- stalled 0%.
                local track = bar:CreateTexture(nil, "BACKGROUND")
                -- SetColorTexture only. The pre-8.0 SetTexture(r,g,b,a) spelling is
                -- deprecated on every client this addon ships to, and an unpainted
                -- track is a cosmetic loss, not a broken bar.
                if track and track.SetAllPoints and track.SetColorTexture then
                    track:SetAllPoints(bar)
                    track:SetColorTexture(0, 0, 0, 0.45)
                end
                -- The handle exists for the off-client structural pin: parenting
                -- IS the hide mechanism, so the test asserts it rather than pixels.
                bar.track = track
            end
        end
        progress.bar = bar
    end
    frame.progress = progress

    -- The band's other two lines, and they are the PANEL's rather than the section's
    -- on purpose: the section reports a SWEEP and is down whenever there is none,
    -- and these two are what the panel says in that reserved space instead. A child
    -- of the section would go down with the thing it is describing the absence of.
    --
    -- They occupy the section's own two rows, and every state uses at most one of
    -- the three surfaces per row: the idle sentence sits where the progress line
    -- does, the hint where the bar does, and the bar only ever draws while a sweep
    -- runs — which is the one state that shows neither of these.
    --
    -- BOTH ARE BOUNDED TO THE COLUMN and allowed to fold inside it, which is the
    -- half that was missing. A FontString with one anchor and no width sizes itself
    -- to its CONTENT, and WoW frames do not clip children unless SetClipsChildren is
    -- set — the same pair of facts the header indicator's own box comment states.
    -- So the longest sentence either of these renders, the shut-lane one at 81
    -- characters against a column whose measured budget is 71, simply RAN OFF the
    -- 440-px column and across the gutter into the right column's space. That is
    -- the panel's most actionable sentence ("market sharing is off — enable it in
    -- the … app, then /reload"), overflowing on exactly the install that needs to
    -- read it.
    --
    -- WRAPPED rather than truncated, unlike the indicator, and the geometry is why:
    -- the indicator lives in a 12-px band inside Blizzard's header where a second
    -- line would paint over the window's art, while these two sit above ~78 px of
    -- reserved panel (the band's rows at -200 and -218, the 22-px buttons at the
    -- bottom of a 332-px well), so a fold grows downward into space nothing else
    -- uses. Truncating instead would cut "then /reload" off the sentence whose only
    -- job is naming the fix.
    --
    -- The one row with a neighbour directly beneath it is the IDLE row, 18 px above
    -- the hint. enUS keeps that pair to one row each — the two sentences that render
    -- beside a visible hint are 61 and 41 characters — and test_scan_outcome's
    -- every_band_sentence_that_shares_the_row_fits_it pins it. The sentences that DO
    -- exceed the budget are the shut-lane ones, and those render only when hintLine
    -- has already returned nil: both are gated on scanLaneShut(), so the band is
    -- theirs alone. A TRANSLATION long enough to fold the idle row while the hint is
    -- up would overlap it; that is the residual, it is bounded to one row of
    -- overlap, and it is the reason the ceiling is pinned rather than described.
    if frame.CreateFontString and progress then
        -- MORE rows than the catalog's default two (IDLE_MAX_LINES): the policy
        -- sentence ("the desktop app has not written its settings … — /reload after
        -- the app's next sync") is 149 glyphs in English and up to 206 translated,
        -- three rows of the column's 71, and a two-row cap cut its instruction off
        -- (#164). It only renders with the hint down (both are gated on
        -- scanLaneShut), so the fold has the reserved panel under the band to itself,
        -- clear of the buttons.
        local idle = cell(frame, {
            font = "small", color = "text.hi", layer = "ARTWORK",
            justify = "LEFT", width = COLUMN_WIDTH, wrap = true, maxLines = IDLE_MAX_LINES,
            point = { "TOPLEFT", progress, "TOPLEFT", 0, 0 },
        }, "GameFontHighlightSmall")
        if idle then
            if idle.Hide then idle:Hide() end
            if not carry(idle, status) then statusHosted = false end
        end
        frame.idle = idle

        -- Dimmed: it is a pointer to a next action, never the state itself. The
        -- theme's own low-emphasis token where there is one, and GameFontDisableSmall
        -- where there is not — the same distinction, two palettes.
        local hint = cell(frame, {
            font = "small", color = "text.low", layer = "ARTWORK",
            justify = "LEFT", width = COLUMN_WIDTH, wrap = true,
            point = { "TOPLEFT", progress, "TOPLEFT", 0, -(LINE_BOX + 4) },
        }, "GameFontDisableSmall")
        if hint then
            if hint.Hide then hint:Hide() end
            if not carry(hint, status) then statusHosted = false end
        end
        frame.hint = hint
    end

    -- The panel's verb, so the kit's PRIMARY press (`bandPress`).
    local scan = bandPress(host, shell, PANEL_NAME .. "Scan", "primary",
        "AH_TAB_SCAN", "Scan now")
    if scan then
        local caption = label("AH_TAB_SCAN", "Scan now")
        -- FIRST, at the panel's left edge. The progress band is LEFT-anchored to the
        -- same edge, so the sentence describing the scan sits directly above the
        -- button it describes rather than above the button it does not; anchored the
        -- other way round, that sentence reads as orphaned. And the panel's verb
        -- reads first.
        --
        -- Created before Sync now purely so Sync can anchor to it; the two are the
        -- same size, the same template and the same y, and nothing about the visual
        -- order changed.
        if scan.SetPoint then
            scan:SetPoint("BOTTOMLEFT", host, "BOTTOMLEFT", PANEL_INSET, PANEL_INSET)
        end
        if scan.SetScript then
            scan:SetScript("OnClick", function()
                -- The explicit manual boost, exactly as /bbb scan issues it: it
                -- prints its own progress and its own refusal, so a player who
                -- presses it on an ineligible client is told why.
                --
                -- NOT ROUTED THROUGH THE SLASH ARM, and one install tells the two
                -- apart: `/bbb scan` refuses where the scanner preference cannot be
                -- read, because that surface answers by NAMING the unreadable cell
                -- (Core.lua says which rung). This button has no such sentence to
                -- offer and is the escape hatch that install has left, so it starts
                -- the boost regardless — the manual path never consults the switch
                -- anyway. Deliberate asymmetry, pinned on both sides; do not
                -- "unify" it by gating this call.
                if BBB.StartScan then pcall(BBB.StartScan, BBB, true) end
                local p = scanProgress()
                local share = sharePercent(p)
                -- FORCED: the player just acted, so the body answers now rather than
                -- on its own cadence — a refusal they can see is the whole point.
                pcall(refreshPanel, p, share, true)
                -- A manual start is the one moment a sweep begins with no event of
                -- ours behind it: arm the chain here or the progress the player just
                -- asked for would not move until something else woke us.
                pcall(refreshIndicator, p, share)
                scheduleRefresh(p)
            end)
        end
        -- A disabled button does not fire OnEnter unless it is asked to, and the
        -- moment a player most wants to know what this button does is the moment it
        -- is greyed out mid-sweep.
        if scan.SetMotionScriptsWhileDisabled then
            pcall(scan.SetMotionScriptsWhileDisabled, scan, true)
        end
        -- No page-counting copy: the scanner prefers the server's one-shot download
        -- wherever it is allowed (Scanner.lua's getAll path) and only crawls pages
        -- when it is not, so pages would be wrong on the commoner of the two. And
        -- no retention promise on top of it: only the paged crawl banks what it had
        -- when the window closes — OnAuctionHouseClosed settles it — while a getAll
        -- is abandoned whole, so the older wording told the player their partial
        -- work was safe on exactly the path this button most often takes. "From the
        -- top down" rather than "every listing" for the same honesty: SCAN_MAX_ROWS
        -- truncates a large listing, and a getAll past the client's batch cap stops
        -- short of the total by design.
        attachTooltip(scan, caption, "AH_TAB_SCAN_TIP",
            "Reads this auction house's listings from the top down. Leave the"
            .. " window open and let it work: closing the auction house cuts the"
            .. " scan short.", function()
                -- The two states refreshPanel greys this button for, in the order it
                -- greys them. Both sentences are the ones the scanner itself would
                -- print — the refusal in chat, which is behind the auction house
                -- window and is exactly why the panel had to learn to say it.
                if scanProgress().running then
                    return label("AH_TAB_SCAN_TIP_BUSY", "A scan is already running.")
                end
                if scanLaneShut() then return scanStatusText() end
                if neutralHouse() then return neutralText() end
                return nil
            end)
    end
    frame.scanButton = scan

    -- SAVE, not sync, on an install running without the desktop app: nothing syncs
    -- there, and the reload is what keeps the sweep. The word is one for the session,
    -- so it is chosen once here. The kit's SECONDARY press beside the primary.
    local saving = standalone()
    local sync = bandPress(host, shell, PANEL_NAME .. "Sync", "secondary",
        saving and "AH_TAB_SAVE" or "AH_TAB_SYNC", saving and "Save now" or "Sync now")
    if sync then
        local caption = saving and label("AH_TAB_SAVE", "Save now")
            or label("AH_TAB_SYNC", "Sync now")
        -- SECOND, and anchored to the FIRST rather than to a literal x. The kit's two
        -- kinds carry the prominence (Scan now the primary, this the secondary), and
        -- ORDER still says it once more, as Blizzard's own dialogs do (Accept/Decline,
        -- Yes/No): Scan now is this panel's verb, so it goes first. Without the kit both
        -- are Blizzard's own template, where order is the only signal there is.
        --
        -- The literal 128 this replaced was only ever correct while Scan now was
        -- exactly 120 wide: the two buttons could not both grow, and widening the
        -- first ran it UNDER the second. Off the sibling's own edge, the gutter is
        -- the gutter whatever either caption measures.
        if sync.SetPoint then
            sync:SetPoint("BOTTOMLEFT", scan or host, scan and "BOTTOMRIGHT" or "BOTTOMLEFT",
                scan and BUTTON_GUTTER or (PANEL_INSET + BUTTON_MIN_WIDTH + BUTTON_GUTTER),
                scan and 0 or PANEL_INSET)
        end
        if sync.SetScript then
            sync:SetScript("OnClick", function()
                -- THE CLICK RE-CHECKS THE FIGHT, as the dock's Save now does: the band
                -- greys this press on its once-a-second tick (`syncBlocked`), so a press
                -- in the first second of a fight would reach RequestSync, whose refusal
                -- prints to chat behind this window. Greyed now, the hover says why.
                if syncBlocked() then
                    local p = scanProgress()
                    pcall(refreshPanel, p, sharePercent(p), true)
                    return
                end
                -- The live-slot lane first (LiveSlots.lua): a sync press is one of its
                -- triggers, and the reload below never returns.
                if BBB.ConsumeLiveSlot then pcall(BBB.ConsumeLiveSlot, BBB, "sync") end
                if BBB.RequestSync then pcall(BBB.RequestSync, BBB) end
            end)
        end
        -- The same treatment Scan now has always had, and owed here the moment this
        -- button acquired a disabled state at all: a disabled button fires no OnEnter
        -- unless it is asked to, so a greyed Sync now would have gone silent on hover
        -- at precisely the moment it had something to explain.
        if sync.SetMotionScriptsWhileDisabled then
            pcall(sync.SetMotionScriptsWhileDisabled, sync, true)
        end
        -- Names the SAVE first and the reload as the mechanism: saving is what the
        -- player asked for, reloading is what it costs them. The button is called
        -- Sync now and the chat line says "saving your collected data now", so the
        -- tooltip that never said `save` was the odd one out.
        attachTooltip(sync, caption, "AH_TAB_SYNC_TIP",
            "Saves your collected data by reloading your interface.", function()
                -- THE REFUSAL FIRST, and it is the one refreshPanel greys the button
                -- for: Core.lua's RequestSync tests combat before anything else and
                -- returns, so nothing below can be true of a press made now.
                --
                -- The chat refusal's own words, full stop included. Deliberately NOT a
                -- promotion of CMD_SYNC_COMBAT: that string is a whole chat line the
                -- player reads after pressing, this one explains a button they have
                -- not pressed, and the two are free to be translated apart. What they
                -- must not do is describe the state differently, which is why the enUS
                -- values are byte-identical. The full stop is this slot's own rule
                -- (Locales/enUS.lua, above AH_TAB_SCAN_TIP_BUSY): a whole sentence
                -- under a sentence, unlike the panel's cells.
                if syncBlocked() then
                    return label("AH_TAB_SYNC_TIP_COMBAT",
                        "Not while you're in combat. Try again after the fight.")
                end
                -- RequestSync refuses only for combat and deliberately NOT during a
                -- sweep — the player's explicit save outranks a partial one, and
                -- Core's own comment concedes the cost: "A crawl's un-banked rows
                -- are lost to a reload." So the panel says it here rather than
                -- taking the decision away: mid-sweep the GREYED button is the
                -- harmless one and this enabled one beside it ends the scan.
                if not scanProgress().running then return nil end
                return label("AH_TAB_SYNC_TIP_RUNNING",
                    "A scan is running. Reloading now ends it.")
            end)
    end
    frame.syncButton = sync

    -- ── The two rules and the state badge ───────────────────────────────────
    -- The furniture the re-skin adds, and the whole of it: a line down the gutter so
    -- the two columns read as two, a line above the button row so the actions read
    -- as a footer rather than as more content, and a state pill at the far end of
    -- that row. None of them renders a string of the panel's, and none renders a
    -- digit at all — test_ui_panel's the_reskin_itself_renders_no_number_at_all is
    -- what holds that as the surface grows.
    --
    -- EACH RULE GETS A HOST FRAME, and that is UI.Divider's shape rather than a
    -- preference: the widget pins both ends of its line to its parent's edges (TOP
    -- and BOTTOM for a vertical, LEFT and RIGHT for a horizontal), so where the line
    -- LANDS is decided by where the host is put. A divider anchored straight to the
    -- status view would run down its centre, which is inside the left column.
    --
    -- Skipped whole where there is no catalog: these are decoration, and a client
    -- without the toolkit is getting the panel exactly as it shipped anyway.
    if status and shell and type(shell.Frame) == "function"
        and type(shell.Divider) == "function" then
        local gutter = nil
        local built, made = pcall(shell.Frame, status, {
            width = COLUMN_GUTTER,
            point = {
                { "TOPLEFT", status, "TOPLEFT", PANEL_INSET + COLUMN_WIDTH, -PANEL_INSET },
                { "BOTTOMLEFT", status, "BOTTOMLEFT", PANEL_INSET + COLUMN_WIDTH,
                  FOOTER_RULE_Y + RULE_INSET },
            },
        })
        if built and type(made) == "table" then gutter = made end
        if gutter then
            local drawn, rule = pcall(shell.Divider, gutter,
                { orientation = "V", color = "line.soft" })
            if drawn and type(rule) == "table" then gutter.rule = rule end
        end
        frame.statusGutter = gutter

        -- A two-pixel strip whose CENTRE is where the rule goes: a horizontal
        -- divider lands on its host's vertical middle, so the host is the placement.
        local footer = nil
        local madeFooter, footerFrame = pcall(shell.Frame, status, {
            height = 2,
            point = {
                { "BOTTOMLEFT", status, "BOTTOMLEFT", PANEL_INSET, FOOTER_RULE_Y },
                { "BOTTOMRIGHT", status, "BOTTOMRIGHT", -PANEL_INSET, FOOTER_RULE_Y },
            },
        })
        if madeFooter and type(footerFrame) == "table" then footer = footerFrame end
        if footer then
            local drawn, rule = pcall(shell.Divider, footer,
                { orientation = "H", color = "line.soft" })
            if drawn and type(rule) == "table" then footer.rule = rule end
        end
        frame.statusFooter = footer
    end

    -- The state pill, IN FRONT OF THE VERDICT it mirrors: the body's first line, in
    -- the hanging indent the body keeps for it. It used to stand in the panel's
    -- bottom-right corner, opposite the buttons, where a lone red "x" some 700 px
    -- from its sentence read as a close button. Glyph and hue only — see
    -- refreshBadge for why it carries no word — and set to its state by the body's
    -- own refresh rather than here, so it is never a build-time snapshot of a
    -- consent table the player can change.
    if status and shell and type(shell.Badge) == "function" then
        local built, badge = pcall(shell.Badge, status, {
            width = BADGE_BOX, height = LINE_BOX + 2,
            point = { "TOPLEFT", status, "TOPLEFT", PANEL_INSET, -badgeTop(shell) },
        })
        if built and type(badge) == "table" then frame.stateBadge = badge end
    end

    -- THE AUTOMATIC-SCAN SWITCH AS A CONTROL, where `/bbb autoscan` exists: a check
    -- row bound to the command's own arm (`setAutoscan`), so the panel shows the switch
    -- and changes it in one place instead of printing its state with a command to
    -- type beside it. Hung under the body by `placeBand`; shown only where the command
    -- is offered (`autoscanIsAControl`), and the body's own line stands down there.
    -- Built on the status view, so the sub-tab takes it down with the rest.
    if status and shell and type(shell.CheckBox) == "function" then
        local built, box = pcall(shell.CheckBox, status, {
            -- The box in the badge's own column (both UI.CHECK_BOX_SIZE wide), so its
            -- words start on the body's x.
            row = true, width = COLUMN_WIDTH, font = "small", text = autoscanWords,
            checked = scannerEnabled() == true,
            point = { "TOPLEFT", status, "TOPLEFT", PANEL_INSET, -BODY_TOP },
            onToggle = function(on)
                setAutoscan(on)
                -- The command printed its confirmation; the panel answers at once.
                pcall(refreshPanel, nil, nil, true)
            end,
        })
        if built and type(box) == "table" then
            frame.autoscan = box
            pcall(box.Hide, box)
        end
    end

    -- THE RESERVED DOCK REGION, and the only thing this file gives the in-game shell.
    -- An unnamed, transparent child spanning the panel's own well: it draws nothing,
    -- it is not laid out around, and it changes no counter, no button and no line of
    -- the panel's shipped content. UI/AHDock.lua parents its own tab bar and surface
    -- frames into it and hides them behind the Status tab, so a player who never
    -- touches a dock tab sees the panel exactly as it shipped.
    --
    -- ONE child rather than several, on purpose: the dock's geometry is the dock's
    -- business, and a second region here would be this file taking a decision about a
    -- layout it does not own. Unnamed for the reason the panel's own pieces are — a
    -- global per sub-frame is a global another addon can collide with — and reachable
    -- through `frame.dock`, which is the handle the panel's own price fence follows
    -- into everything the dock renders inside it.
    local region = CreateFrame("Frame", nil, frame)
    if region then
        if region.SetPoint then
            region:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, 0)
            region:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, 0)
        end
        -- THE DOCK'S GROUND TAKES ITS OWN CLICKS (in-game UI design section 3.14). A
        -- frame answers the mouse only where it asked to, so a press on the empty
        -- ground between a surface's controls fell through to whatever the auction
        -- frame kept beneath it. Only where the dock can live: a client whose catalog
        -- did not build the status view builds no dock either, and its two buttons are
        -- this region's own siblings at the same level, which a later sibling that
        -- took the mouse would sit over. Where the view did build, every control of
        -- ours is a descendant a level or more above, and the client hands a click to
        -- the topmost frame under it.
        if status and region.EnableMouse then pcall(region.EnableMouse, region, true) end
    end
    frame.dock = region

    panel = frame
end

-- The panel's reserved dock region, or nil where the panel did not build. This is
-- the file's ONE new public function and the whole of its contract with
-- UI/AHDock.lua: it publishes nothing else, and the panel's build order, its
-- stand-down paths and its counters-only contract are untouched by it.
--
-- nil is an ordinary answer, not a fault: Retail and WoW Forever do not load this
-- file at all, and on the other three a player who has not visited an auction house
-- has no panel yet.
function BBB:AuctionPanelDock()
    if type(panel) ~= "table" then return nil end
    return panel.dock
end

-- ── The always-visible scan indicator ───────────────────────────────────────
-- Our frame, Blizzard's window. Geometry verified against Blizzard's shipped source
-- (Gethe/wow-ui-source, Blizzard_AuctionUI/Classic/Blizzard_AuctionUI.xml, which is
-- byte-identical on classic_era, classic and classic_anniversary — i.e. on all
-- three flavors whose TOC carries this file):
--
--  * AuctionFrame is 832 x 447 (:4).
--  * AuctionFrameCloseButton (:96-104) anchors TOPRIGHT at (3, -8) and
--    UIPanelCloseButton is 32 x 32 (Blizzard_SharedXML/Classic
--    /SharedUIPanelTemplates.xml:172-175), so it owns x 803..835, y -8..-40.
--  * The three panes are 758 wide, anchored to the frame's TOPLEFT (:106-112), and
--    each puts its title at its own TOP, y=-18 — BrowseTitle (:115-119), BidTitle
--    (:1424-1428), AuctionsTitle (:1800-1802) — i.e. centred on x=379.
--  * The highest thing on the right of any pane is BrowseSearchButton (:1190-1197):
--    80 x 22, anchored TOPRIGHT (25, -39), so x 703..783, y -39..-61.
--
-- The band y -18..-30 is free on every tab, and the question is where in it. This
-- line used to be right-aligned to x=780, which put its ~70 px of ink at x 710..780
-- — inside BrowseSearchButton's own 703..783 COLUMN, 9 px above it. The 9 px was
-- computed and recorded as a clearance; what it actually produces is attachment,
-- because the two elements share the other axis. A small right-aligned white line
-- directly over a bordered Blizzard button reads as that button's caption, and
-- Browse is the tab the auction house opens on.
--
-- So: right-aligned to x=690 instead (TOPRIGHT -142), which paints the line in the
-- free band between the pane title's right edge (499) and the search button's left
-- edge (703) — clear of BOTH columns, still growing leftward as the percentage
-- climbs, still sharing the pane title's row. Anchored to AuctionFrameCloseButton
-- where the client publishes one: every number above is derived from ONE hardcoded
-- 832 x 447, quoted from classic_anniversary only, and MoP Classic's legacy AH is
-- the flavor that citation itemises least. Hanging off a Blizzard widget is
-- byte-identical on the frame it was measured against and self-correcting on one
-- that differs (close button TOPLEFT is (803, -8), so (-113, -10) reproduces
-- (690, -18) exactly).
--
-- Pixel-exact placement is an owner verification step in game (no WoW client is
-- reachable from CI). What IS pinned off-client is the arithmetic:
-- the_indicator_keeps_out_of_the_search_buttons_column resolves this frame's
-- rectangle against the box above and asserts the clearances as relationships.
local function buildIndicator(af)
    if indicator or indicatorAttempted then return end
    if type(_G.CreateFrame) ~= "function" then return end
    local ok, frame = pcall(_G.CreateFrame, "Frame", INDICATOR_NAME, af)
    if not ok or type(frame) ~= "table" then return end
    -- LATCHED THE MOMENT A FRAME EXISTS, ahead of every call that could raise out of
    -- this function. `indicator` is assigned only on the success path at the bottom,
    -- so it is not the flag that bounds the retry; without this one a placement that
    -- raises — or the stand-down below — re-entered on every visit and re-published
    -- our global over a frame nothing can destroy. Set AFTER the CreateFrame guard,
    -- deliberately: a client that made no frame leaked nothing and is welcome to try
    -- again, which is the only case where a later visit can plausibly differ.
    indicatorAttempted = true
    -- Published under our name or not at all: an unnamed leftover would be a frame
    -- nothing can find and nothing can clean up. Hidden before standing down —
    -- frames are born shown, and this one is already parented to Blizzard's
    -- window, so returning without the Hide would leave a visible orphan in the
    -- header on the one client shape that ever reaches this branch.
    if _G[INDICATOR_NAME] ~= frame then
        if frame.Hide then pcall(frame.Hide, frame) end
        return
    end
    if frame.SetPoint then
        local close = _G.AuctionFrameCloseButton
        if type(close) == "table" and type(close.GetObjectType) == "function" then
            frame:SetPoint("TOPRIGHT", close, "TOPLEFT", -113, -10)
        else
            frame:SetPoint("TOPRIGHT", af, "TOPRIGHT", -142, -18)
        end
    end
    if frame.SetSize then frame:SetSize(180, 12) end
    -- Above the pane that happens to be up. A child frame defaults to its parent's
    -- level plus one, which is also what Blizzard's three panes get, and sibling
    -- draw order at equal levels is not a thing to rely on.
    if frame.SetFrameLevel and af.GetFrameLevel then
        local base = tonumber(af:GetFrameLevel())
        if base then pcall(frame.SetFrameLevel, frame, base + 10) end
    end
    if frame.CreateFontString then
        local text = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        if text then
            -- BOTH sides of the box. A FontString with one anchor and no width sizes
            -- itself to its CONTENT, and WoW frames do not clip children unless
            -- SetClipsChildren is set — so the 180-px frame bounded nothing at all
            -- and the line grew leftward without limit. That made the geometry
            -- comment above a property of the ENGLISH strings only, on the two keys
            -- the locale file invites translators to rewrite. Bound on both sides
            -- the box becomes a real bound (and SetJustifyH, a no-op on an
            -- unsized FontString, becomes what right-aligns it).
            if text.SetPoint then
                text:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, 0)
                text:SetPoint("TOPRIGHT", frame, "TOPRIGHT", 0, 0)
            end
            if text.SetJustifyH then text:SetJustifyH("RIGHT") end
            -- One line, truncated rather than wrapped: this sits in a 12-px band
            -- inside Blizzard's header, where a second line would paint over the
            -- window's art. Feature-detected like every other client call here.
            if text.SetWordWrap then pcall(text.SetWordWrap, text, false) end
        end
        frame.text = text
    end
    if frame.Hide then frame:Hide() end
    indicator = frame
end

-- Blizzard's post-hook. Our arm shows the panel; every other tab's arm hides it.
-- One mechanism for both directions, and Blizzard keeps ownership of
-- PanelTemplates_SetTab, the click sound and hiding its own panes — which is also
-- why this is a hooksecurefunc rather than a SetScript on our own button: a
-- post-hook cannot block or alter the call, and cannot drift from Blizzard's tab
-- list. Same shape as the scanner's only cross-addon hook (Scanner.lua).
local function onTabClicked(clicked)
    if not (panel and tabIndex) then return end
    if type(clicked) ~= "table" or type(clicked.GetID) ~= "function" then return end
    if clicked:GetID() ~= tabIndex then
        panel:Hide()
        return
    end
    -- BEFORE the Show, so the view the player is about to see is already under the
    -- sub-tab that carries it rather than moving once it is on screen. refreshPanel
    -- asks again a line below — this is the timely call, that one is the one that
    -- catches a dock which mounted after the player opened our tab.
    pcall(ensureStatusDocked)
    panel:Show()
    -- Blizzard's index-4 fall-through never reaches its own
    -- SetAuctionsTabShowing(false), so the flag keeps whatever tab 3 set and the
    -- client goes on pumping owner-list traffic behind a panel that shows none of
    -- it. Feature-detected and pcall'd like every other client call here.
    if type(_G.SetAuctionsTabShowing) == "function" then
        pcall(_G.SetAuctionsTabShowing, false)
    end
    local p = scanProgress()
    -- pcall, like the file's other two refreshPanel call sites. refreshPanel reaches
    -- statusLines' five accessors and a pairs() over a disk-loaded table, and a
    -- raise HERE cost more than a stale panel: the outer pcall on this handler makes
    -- it silent, and scheduleRefresh below is never reached, so no chain is armed
    -- and BOTH surfaces stay frozen for the rest of the visit.
    local share = sharePercent(p)
    -- FORCED: the panel just came up, so nothing on it may be a cadence behind.
    pcall(refreshPanel, p, share, true)
    pcall(refreshIndicator, p, share)
    scheduleRefresh(p)
end

-- The hook's body runs under a pcall because it is a cross-addon boundary: a raise
-- must not reach Blizzard's AuctionFrameTab_OnClick call frame. But a pcall whose
-- answer is dropped is a tab that stopped working with nothing anywhere to say so,
-- so a raise is NAMED, once per session, with the line and the budget every other
-- contained fault in this addon uses: Collectors.lua's DispatchEvent and Mail.lua's
-- mailbox frame print `CMD_FAULT_LISTENER` under `BBB._eventListenerFaults`, keyed by
-- what was hooked and which handler ran. A body that raises on every click is still
-- one line in the chat frame.
local TAB_CLICK_HOOK = "AuctionFrameTab_OnClick"
local TAB_CLICK_HANDLER = "onTabClicked"
-- The budget for a session whose Collectors.lua never published its own.
local tabClickFaults = {}

local function reportTabClickFault(err)
    local faults = type(BBB._eventListenerFaults) == "table" and BBB._eventListenerFaults
        or tabClickFaults
    local key = TAB_CLICK_HOOK .. "/" .. TAB_CLICK_HANDLER
    if faults[key] then return end
    faults[key] = true
    if type(BBB.Print) ~= "function" or type(BBB.FormatLabel) ~= "function" then return end
    -- pcall'd as well: this runs inside the hook, and a report that raised would undo
    -- the containment it exists to explain.
    pcall(function()
        BBB:Print(BBB.FormatLabel("CMD_FAULT_LISTENER", "%s listener %s failed: %s",
            TAB_CLICK_HOOK, TAB_CLICK_HANDLER, tostring(err))
            .. label("CMD_FAULT_REPORT", " — please report it at bootybaybroker.com."))
    end)
end

local function runTabClick(clicked)
    local ok, err = pcall(onTabClicked, clicked)
    if not ok then reportTabClickFault(err) end
end

-- The x offset our tab takes off the previous tab's right edge: the rhythm the row is
-- ACTUALLY drawn at, read off the two tabs before ours (the same reading
-- UI/AHDock.lua's `tabRowGap` takes of the modern row). Blizzard anchors each of its
-- own legacy tabs 15 px back over the one before (Blizzard_AuctionUI.xml, Tab2 and
-- Tab3 at x=-15), so the caps overlap; a tab at -8 sat 7 px right of that rhythm and
-- left a gap in the row's art. A reading wider than a tab is a row that is not laid
-- out yet (or wrapped) and is refused, so Blizzard's own -15 stands.
local TAB_ROW_OVERLAP = 15

local function edge(frame, method)
    if type(frame) ~= "table" or type(frame[method]) ~= "function" then return nil end
    local ok, value = pcall(frame[method], frame)
    if not ok or type(value) ~= "number" or value ~= value then return nil end
    return value
end

local function tabRowGap(index)
    local before = _G["AuctionFrameTab" .. (index - 2)]
    local previous = _G["AuctionFrameTab" .. (index - 1)]
    local right, left = edge(before, "GetRight"), edge(previous, "GetLeft")
    local width = edge(previous, "GetWidth")
    if right and left and width and width > 0 then
        local gap = left - right
        if gap >= -width and gap <= width then return gap end
    end
    return -TAB_ROW_OVERLAP
end

-- Build once per session, lazily, on the first auction-house visit that can carry
-- a tab. `deferred` marks the single retry so a missing AuctionFrame cannot arm an
-- unbounded chain.
local function ensureTab(deferred)
    if tabButton then return end
    -- Share the scanner's predicate rather than re-deriving it: on a realm running
    -- the modern auction house there is no AuctionFrame to attach to, the scanner
    -- has no lane, and a tab must not appear. Never attach to the modern
    -- AuctionHouseFrame — that is a taint-sensitive problem and a separate feature.
    if not grants(BBB.IsAuctionHouseScannable, false) then return end

    -- The LOAD-ON-DEMAND check comes FIRST, ahead of the client-capability check
    -- below, and it asks about BOTH symbols. Blizzard_AuctionUI ships AuctionFrame
    -- and AuctionFrameTab_OnClick together, so they are absent together: ordering
    -- the capability check first would make a not-yet-loaded auction UI look like a
    -- client that cannot carry a tab at all, and the retry this arms — the one
    -- recovery the lazy build has — would never be armed in the exact case it
    -- exists for.
    --
    -- UIParent loads that addon from the same AUCTION_HOUSE_SHOW we are handling,
    -- and its frame registered at client start long before AceEvent's, so it has
    -- run by now; retry once on a zero-delay timer rather than assert engine
    -- dispatch order. `deferred` bounds it to exactly one attempt.
    local af = auctionFrame()
    if not af or type(_G.AuctionFrameTab_OnClick) ~= "function" then
        if deferred or retryScheduled then return end
        -- Through the shared arm, the same shape and the same reason as
        -- scheduleRefresh: it contains the namespace read as well as the call, and
        -- the truthiness test this replaced raised on any non-nil non-false value
        -- another addon left in `C_Timer` — taking the build down before the retry
        -- it was guarding could be armed.
        --
        -- The flag is set only once the arm has RETURNED true. Set before it, a
        -- refused arm would latch it and the session's ONE build retry would be
        -- lost. Nothing to clear when it refuses, for retryScheduled's own reason:
        -- its two readers are ensureTab's early return and the retry closure that
        -- clears it, so a false flag IS "the retry is still owed".
        local armed = BBB.ClientAfter(0, function()
            retryScheduled = false
            pcall(ensureTab, true)
            -- The visit's sweep started before this retry ran, so the surfaces the
            -- retry just built are a second behind unless they are told now.
            local p = scanProgress()
            pcall(refreshIndicator, p, sharePercent(p))
            -- Same rule as the refresh chain's own closure: a bare timer body's
            -- last statement gets a pcall too, or a throw there costs the chain.
            pcall(scheduleRefresh)
        end)
        if armed then retryScheduled = true end
        return
    end

    -- THE INDICATOR FIRST, and outside every branch below. It is our own named child
    -- of the auction frame, it needs no tab index and no tab machinery, and building
    -- it inside the tab-acquisition branch meant an addon that had published
    -- AuctionFrameTab4 without raising numTabs — or a client missing hooksecurefunc
    -- — cost us BOTH surfaces, including the one this file argues is the only
    -- surface of ours most players ever meet. Its own preconditions are checked
    -- where they belong, inside buildIndicator.
    --
    -- PROTECTED, the same treatment buildPanel gets below and for the same reason.
    -- buildIndicator pcalls the calls that can fail on a client we know about and
    -- existence-checks the rest, but every one of those rest is a bare method call on
    -- a frame handed to us by the client — including a SetPoint against
    -- AuctionFrameCloseButton, a global this addon does not own. A raise there used
    -- to unwind out of ensureTab before the tab branch ran at all, so a decoration
    -- cost the player the tab, the panel and the indicator together, for the whole
    -- session; the Collectors fan-out pcalls each listener, so what they got instead
    -- was one fault line in chat and no surface.
    if not pcall(buildIndicator, af) then
        -- And whatever came up under OUR name before the raise. CreateFrame publishes
        -- a named frame as a global and buildIndicator has already verified this one
        -- is ours, so there is exactly one thing to take back off screen — the same
        -- belt-and-braces the panel-failure path applies to PANEL_NAME.
        local orphan = _G[INDICATOR_NAME]
        if type(orphan) == "table" and orphan.Hide then pcall(orphan.Hide, orphan) end
    end

    -- Now a genuine client-capability question: a client missing CreateFrame, the
    -- PanelTemplates family or hooksecurefunc cannot carry this tab at all, and a
    -- fourth tab with no post-hook would swallow the player's click and show
    -- nothing. Build nothing rather than half of it.
    if not tabMachineryAvailable() then return end

    -- Derive the index from the frame's OWN tab count, so a second AH-tab addon
    -- that already added one lands us after it instead of on top of it.
    local index = (tonumber(af.numTabs) or 3) + 1
    local name = "AuctionFrameTab" .. index
    -- Someone already owns that global. Cooperate: take no tab this session rather
    -- than clobber another addon's button and break both.
    if _G[name] ~= nil then return end

    local ok, button = pcall(_G.CreateFrame, "Button", name, af, "AuctionTabTemplate")
    if not ok or type(button) ~= "table" then return end
    -- PanelTemplates resolves tabs BY GLOBAL NAME (AuctionFrame has no .Tabs
    -- array), so a button the client did not publish under that name would make
    -- Blizzard's next tab click index a nil. Stand down rather than raise numTabs
    -- over a name that resolves to nothing.
    --
    -- Hidden first, the way buildIndicator's identical branch and the panel-failure
    -- path below both do. This return precedes every SetPoint on the button, so it
    -- has no anchor, no resolved rect and paints nothing whatever its flag says —
    -- the Hide is symmetry rather than a defect fixed, and it costs one
    -- feature-detected call to stop leaving a frame parented to Blizzard's window in
    -- a state we would not accept from either sibling path.
    if _G[name] ~= button then
        if button.Hide then pcall(button.Hide, button) end
        return
    end

    if button.SetID then button:SetID(index) end
    local caption = label("AH_TAB_LABEL", "BootyBayBroker")
    if button.SetText then button:SetText(caption) end
    local previous = _G["AuctionFrameTab" .. (index - 1)]
    if previous and button.SetPoint then
        button:SetPoint("TOPLEFT", previous, "TOPRIGHT", tabRowGap(index), 0)
    end
    -- Sizes the button to its caption, which is what keeps a fourth tab inside the
    -- legacy frame's three-tab art. Short caption, deliberately.
    if type(_G.PanelTemplates_TabResize) == "function" then
        pcall(_G.PanelTemplates_TabResize, button, 0)
    end
    -- The entry point to the whole surface was the one control here with nothing to
    -- say on hover, and "BootyBay" alone does not name what is behind it. HookScript
    -- inside attachTooltip, since AuctionTabTemplate is Blizzard's.
    attachTooltip(button, caption, "AH_TAB_TAB_TIP",
        "This addon's collection status and auction scan controls")

    -- THE PANEL BEFORE THE COUNT. The MANDATORY ORDER above requires the named
    -- BUTTON to exist before numTabs is raised — not the panel — so building here
    -- keeps that invariant and closes the one this file cared about more: a raise
    -- inside buildPanel (four CreateFrame calls against templates a client may not
    -- know) used to leave the tab published, counted and enabled with no panel
    -- behind it, no click hook, and `if tabButton then return end` blocking every
    -- retry. Blizzard's index-4 fall-through hides all three of its own panes, so
    -- that state does not merely show nothing: it BLANKS the auction house.
    if not pcall(buildPanel, af) or not panel then
        -- Take the button off screen rather than leave a dead fourth tab in
        -- Blizzard's strip. Its global stays SET deliberately: nothing here can
        -- destroy a WoW frame, a client that cannot build the panel now cannot
        -- build it on the next visit either, and the cooperation check above then
        -- bounds us to exactly one leaked frame instead of one per visit.
        if button.Hide then pcall(button.Hide, button) end
        -- And whatever came up under the PANEL's name before the raise: buildPanel
        -- hides the root as its second statement, so this is belt and braces rather
        -- than the only cover — but a partially built panel is exactly the orphan
        -- nothing else in this file can reach once `panel` stayed nil.
        local orphan = _G[PANEL_NAME]
        if type(orphan) == "table" and orphan.Hide then pcall(orphan.Hide, orphan) end
        return
    end

    if not clickHookInstalled then
        -- BEFORE the count is raised: a counted, enabled tab whose click nothing
        -- observes is the dead tab again, one build step later. pcall the body —
        -- this is a cross-addon boundary, and an error raised here would propagate
        -- into Blizzard's own AuctionFrameTab_OnClick call frame. The scanner's
        -- QueryAuctionItems hook is pcall'd for the same reason. `runTabClick` is
        -- that pcall, and it names a raise once per session rather than dropping it.
        --
        -- And pcall the INSTALL, which is a separate protection: the body's pcall
        -- covers a click, this covers hooksecurefunc itself refusing the call. The
        -- button is already published by this point, so an escaping raise unwinds
        -- through OnAuctionTabShow into the fan-out's per-listener pcall and leaves a
        -- visible, click-live fourth tab with no hook behind it — Blizzard's index-4
        -- fall-through then blanks the auction house, permanently, because the
        -- cooperation check above returns on every later visit.
        local hooked = pcall(_G.hooksecurefunc, "AuctionFrameTab_OnClick", runTabClick)
        if not hooked then
            -- The panel-failure path's stand-down verbatim, for the same reasons: the
            -- button off screen, the panel's global hidden if it came up, and the
            -- globals left set so the cooperation check bounds us to one leaked frame.
            if button.Hide then pcall(button.Hide, button) end
            local orphan = _G[PANEL_NAME]
            if type(orphan) == "table" and orphan.Hide then pcall(orphan.Hide, orphan) end
            return
        end
        clickHookInstalled = true
    end

    _G.PanelTemplates_SetNumTabs(af, index)
    if type(_G.PanelTemplates_EnableTab) == "function" then
        pcall(_G.PanelTemplates_EnableTab, af, index)
    end
    -- EnableTab only clears the disabled flag and SetNumTabs is a bare assignment,
    -- so Blizzard's art pass (PanelTemplates_UpdateTabs, run from
    -- PanelTemplates_SetTab) had not touched our button by the time the player saw
    -- it: between the build and their next tab click it carried whatever
    -- AuctionTabTemplate defaults to. One feature-detected, pcall'd pass makes it
    -- deterministic; AuctionFrame_OnLoad has already set selectedTab, so the pass
    -- has a valid selection to compare against and leaves Blizzard's own alone.
    if type(_G.PanelTemplates_UpdateTabs) == "function" then
        pcall(_G.PanelTemplates_UpdateTabs, af)
    end

    -- PUBLISHED LAST. `tabButton` is this file's "we have a working tab" flag —
    -- ensureTab returns on it and onTabClicked keys off it — so it must not be set
    -- until the panel, the hook and the count all are.
    tabButton, tabIndex = button, index
end

function BBB:OnAuctionTabShow()
    ensureTab(false)
    -- The scanner listens to this same event at a lower priority number, so a sweep
    -- it started on this visit is already running by the time we get here: render it
    -- and arm the chain now rather than leave the indicator a second behind the
    -- window it sits in.
    local p = scanProgress()
    pcall(refreshIndicator, p, sharePercent(p))
    scheduleRefresh(p)
end

-- The scanner's one-directional notification, and the reason it exists: a sweep that
-- starts at any moment other than "during the AUCTION_HOUSE_SHOW dispatch" or "from
-- our own button" used to be observed by nothing at all. Two reachable triggers, both
-- ordinary — the scanner's own automatic-start RETRY (the query throttle was busy at
-- the open instant, which its own comment calls routine) and a /bbb scan typed at the
-- auctioneer with our tab closed — and in both the header indicator stayed dark for
-- the entire crawl, which on a large realm is thirteen to twenty minutes
-- indistinguishable from the addon doing nothing.
--
-- Feature-detected by the PRODUCER, never by this file: Scanner.lua calls this
-- pcall'd if it exists, so a TOC without the scanner is unaffected and a surface bug
-- can never abort a sweep. It flows one way only — nothing here pushes state back.
function BBB:OnScanStateChanged()
    local p = scanProgress()
    local share = sharePercent(p)
    pcall(refreshIndicator, p, share)
    -- The panel's Scan-now button and its progress band change with the same event,
    -- so a panel that is up is brought current rather than left a tick behind.
    if panelIsShown() then pcall(refreshPanel, p, share, true) end
    scheduleRefresh(p)
end

function BBB:InitAuctionTab()
    -- Through the Collectors fan-out, NEVER a bare RegisterEvent: AceEvent stores
    -- exactly one callback per (addon, event) and the scanner and OwnedAuctions
    -- already share AUCTION_HOUSE_SHOW. Priority 20 puts us behind both, so
    -- building a frame can never delay the scanner's claim on the visit's first
    -- query slot (the reason OwnedAuctions sits at 10 — Collectors.lua).
    self:AddEventListener("AUCTION_HOUSE_SHOW", "OnAuctionTabShow", 20)
end
