-- AuctionTab.lua — Classic legacy auction house only (Vanilla, TBC and Mists TOCs): a
-- fourth tab on Blizzard's AuctionFrame and the scan indicator in the house's header.
--
-- The panel reads consent, capability, identity and counters, never a price: no
-- GetPriceRow or price-index read, whatever window is open.
-- Its reserved region (`BBB:AuctionPanelDock`) hosts the task surfaces under
-- docs/workflow-plans-design.md section 4.2: only the current validated task's own
-- numbers, never a market browser.

local _, BBB = ...

if BBB.IS_RETAIL then return end -- defence in depth; Retail has no legacy AH

-- Resolved at CALL time, never captured at load (a captured caption freezes the
-- English value). Plain strings only: anything with a conversion goes through
-- BBB.FormatLabel, which survives a translator's arity error.
local function label(key, fallback)
    local resolve = BBB.LocaleLabel
    if not resolve then return fallback end
    return resolve(key, fallback)
end

-- ── The in-game shell's widget catalog ──────────────────────────────────────
--
-- Asked for at call time, never assumed: without UI/Widgets.lua every helper falls
-- back to the plain Blizzard look.
local function toolkit()
    local shell = BBB.UI
    if type(shell) ~= "table" then return nil end
    return shell
end

-- Our tab button, panel, scan indicator and tab index: nil until the first visit
-- builds them, then kept for the session (WoW frames cannot be destroyed).
local tabButton = nil
local panel = nil
local indicator = nil
local tabIndex = nil
local clickHookInstalled = false
-- Set on the first build attempt whatever its outcome: a client that cannot build the
-- indicator now cannot on a later visit either, and every attempt leaks a frame.
local indicatorAttempted = false
-- One deferred build retry per session (see ensureTab): the AH frame is load-on-demand.
local retryScheduled = false
-- A refresh tick is pending. One chain drives both surfaces, once a second, and only
-- while the panel is shown or a sweep runs with the house open (tickWanted).
local refreshScheduled = false

-- ── Blizzard's legacy tab machinery ─────────────────────────────────────────
-- AuctionFrameTab_OnClick hides Browse/Bid/Auctions and falls through for an index of
-- 4, the extension point third-party AH tabs use. PanelTemplates_UpdateTabs resolves
-- each tab BY GLOBAL NAME (AuctionFrame has no .Tabs) and indexes it unguarded, so the
-- named button is published BEFORE numTabs is raised.

local function auctionFrame()
    local af = _G.AuctionFrame
    if type(af) ~= "table" or type(af.GetName) ~= "function" then return nil end
    return af
end

-- Is the auction house still shown? This file's own end-of-visit read, beside the
-- scanner's `IsAuctionHouseOpen`: it registers no AUCTION_HOUSE_CLOSED of its own.
-- Unknown counts as open.
local function auctionHouseShown()
    local af = auctionFrame()
    if not (af and af.IsShown) then return true end
    local ok, shown = pcall(af.IsShown, af)
    if not ok then return true end
    return shown and true or false
end

-- Everything the build needs from the client, checked for CALLABILITY in one place so
-- a client missing any of it gets no half-built tab; without hooksecurefunc the panel
-- could never be shown or hidden.
local function tabMachineryAvailable()
    return type(_G.CreateFrame) == "function"
        and type(_G.PanelTemplates_SetNumTabs) == "function"
        and type(_G.hooksecurefunc) == "function"
        and type(_G.AuctionFrameTab_OnClick) == "function"
end

-- ── Sweep progress ──────────────────────────────────────────────────────────
-- Renders BBB:GetScanProgress: counts of rows walked, never money.

-- The idle answer, shared rather than rebuilt: every caller below only reads it.
local IDLE = { running = false }

-- The scanner's read-only accessor, feature-detected and pcall'd: every caller runs in
-- a timer closure or inside Blizzard's own click frame.
local function scanProgress()
    if not BBB.GetScanProgress then return IDLE end
    local ok, progress = pcall(BBB.GetScanProgress, BBB)
    if not ok or type(progress) ~= "table" then return IDLE end
    return progress
end

-- A count this surface will render: whole, non-negative and under
-- BBB.SCAN_SHARE_MAX_COUNT (the ceiling BBB:ScanSharePercent reads, so a count and a
-- percentage cannot disagree); else nil, and its segment is dropped.
local function renderableCount(v)
    v = tonumber(v)
    local cap = BBB.StoredBound(BBB.SCAN_SHARE_MAX_COUNT, 1e9)
    if not v or v ~= v or v < 0 or v > cap then return nil end
    return math.floor(v)
end

-- Digit grouping with the CLIENT's separator, through Constants.lua's grouping rule
-- (BreakUpLargeNumbers is not verified on every Classic flavor).
local function groupDigits(n)
    return BBB.GroupDigits(tostring(n))
end

-- Call one of Core's promoted formatters and accept only the type this file renders.
-- Each read is an argument to setTextIfChanged, so a raise (or a table that raises at
-- `..`) would blank the whole panel: one bad answer must cost one line.
local function formatterAnswer(method, kind, ...)
    if type(method) ~= "function" then return nil end
    local ok, answer = pcall(method, BBB, ...)
    if not ok or type(answer) ~= kind then return nil end
    return answer
end

-- A capability predicate that is present but cannot answer grants nothing. What an
-- ABSENT predicate means differs per call site, so `whenAbsent` stays the caller's.
local function grants(method, whenAbsent)
    if type(method) ~= "function" then return whenAbsent end
    local ok, allowed = pcall(method, BBB)
    if not ok then return false end
    return allowed and true or false
end

-- The identity readers (data key, upload realm, faction): feature-detected, pcall'd
-- and type-checked like formatterAnswer. Where identityLine's memo is refused they run
-- on every refresh, so a raise would freeze the panel.
local function clientAnswer(method, kind)
    if type(method) ~= "function" then return nil end
    local ok, answer = pcall(method, BBB)
    if not ok or type(answer) ~= kind then return nil end
    return answer
end

-- The sweep's share from Core's BBB:ScanSharePercent, the call /bbb status makes, so
-- the two cannot disagree. A NUMBER or nil: it reaches `%d`, and two call sites
-- evaluate it as an argument outside their pcall.
local function sharePercent(p)
    return formatterAnswer(BBB.ScanSharePercent, "number", p)
end

-- The sentence for the sweep that just ENDED, or nil: ScanStore.lua's GetLastScanOutcome
-- record through Core's ScanOutcomeText (the sentence /bbb status prints). The record
-- comes back too, for outcomeCaptured.
local function outcomeText()
    if not (BBB.GetLastScanOutcome and BBB.ScanOutcomeText) then return nil end
    local ok, outcome = pcall(BBB.GetLastScanOutcome, BBB)
    if not ok then return nil end
    local rendered, text = pcall(BBB.ScanOutcomeText, BBB, outcome)
    if not rendered or type(text) ~= "string" then return nil end
    return text, outcome
end

-- Did the settled sweep store something a reload can bank? The RECORD's `stored`
-- answers, never the existence of a sentence: ScanOutcomeText also words refused
-- writes. The row count is not re-checked: a stored export always carries rows, and
-- its field name is a price token on this severed surface.
local function outcomeCaptured(outcome)
    return (type(outcome) == "table" and outcome.stored) and true or false
end

-- The panel's progress line: the segments that are knowable, under one of four
-- wrappers taken from the scanner's own fields, most urgent first: another search
-- holding the query slot (`yielded`), the client's query gate (`waiting == "gate"`), a
-- resumed crawl carrying an earlier visit's pages (`resumed`), else plain scanning.
-- The segment rules are the same under every wrapper.
--
-- The gate shuts after every query and reopens a moment later, so it is named only once
-- it has refused CONTINUOUSLY this long (two page cycles); the scanner keeps
-- publishing the raw state.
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
    -- Opening a large house, the percentage is a true 0% for the whole sprint and the
    -- whole-market wait, which reads as broken: say what this visit has read instead.
    local visit = renderableCount(p.visitSeen)
    if p.waiting == "download" then
        -- One segment and no count: this row is 440 px with word wrap off, and the
        -- header indicator carries the count.
        segments[#segments + 1] = label("AH_TAB_SCAN_DOWNLOAD",
            "asking for the whole listing at once")
        return wrapProgress(p, table.concat(segments, " · "))
    end
    if p.sprinting then
        if pages and pages > 0 then
            segments[#segments + 1] = BBB.FormatLabel("AH_TAB_SCAN_PAGE", "page %d", pages)
        end
        -- Zero is not worth saying: the ladder below names the cause instead.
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
    -- The accent the bar fills in (Blizzard's NORMAL_FONT_COLOR without the palette),
    -- around a NEW substring: the body's lines are pinned verbatim.
    if percent then
        local digits = ("%d%%"):format(percent)
        local painted = nil
        if type(BBB.PaletteText) == "function" then
            local ok, text = pcall(BBB.PaletteText, "token", "accent", "ffd100", digits)
            if ok and type(text) == "string" then painted = text end
        end
        segments[#segments + 1] = painted or ("|cffffd100" .. digits .. "|r")
    end
    -- The page number only where the total is unreadable, its one proof of movement;
    -- never beside a percentage or on an empty house.
    if not percent and total ~= 0 and pages and pages > 0 then
        segments[#segments + 1] = BBB.FormatLabel("AH_TAB_SCAN_PAGE", "page %d", pages)
    end
    -- An OVERRUN (seen > total) takes the "so far" phrasing: "3,100 of 2,900" beside a
    -- percentage clamped to 100 contradicts itself. Singular at one (Core's ListingPhrase).
    if seen and total and total > 0 and seen <= total then
        segments[#segments + 1] = total == 1
            and BBB.FormatLabel("AH_TAB_SCAN_OF_ONE", "%s of %s listing",
                groupDigits(seen), groupDigits(total))
            or BBB.FormatLabel("AH_TAB_SCAN_OF", "%s of %s listings",
                groupDigits(seen), groupDigits(total))
    elseif total == 0 and (seen or 0) == 0 then
        -- A READ total of zero is an empty house (the bar hides: refreshProgress).
        -- Guarded on `seen` too, so a count beside a zero total takes "so far".
        segments[#segments + 1] = label("AH_TAB_SCAN_EMPTY", "no listings to read")
    elseif seen and seen > 0 then
        segments[#segments + 1] = seen == 1
            and BBB.FormatLabel("AH_TAB_SCAN_SEEN_ONE", "%s listing so far",
                groupDigits(seen))
            or BBB.FormatLabel("AH_TAB_SCAN_SEEN", "%s listings so far",
                groupDigits(seen))
    end
    if #segments == 0 then
        -- Nothing readable yet: a ladder, most specific first. READING is the getAll
        -- download being resolved row by row (seen and total wait for the extract
        -- phase); RESTARTED explains counts a restart zeroed; otherwise the crawl
        -- stepped aside (nothing to do) or waits on the auction house.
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
-- The line's percentage is a claim about the market; the bar shows the visit moving.
-- It fills by phase: a small fill while the query is out, BAR_ANSWERED once the house
-- answers, then row progress against SCAN_SPRINT_ROWS inside the sprint and the line's
-- own percentage of min(SCAN_MAX_ROWS, listingsTotal) after it. Its inputs are
-- visit-scoped (`visitSeen`), so a restart does not blank it. Presentation only.
local BAR_ASKED = 0.06
local BAR_ANSWERED = 0.20

-- `percent` is the share the LINE prints, computed once by the caller.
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
        -- The scanner's own allowance (GetScanProgress().sprintRows), never a copy of
        -- its default; absent, the fill stays at the answered anchor below.
        local allowance = tonumber(p.sprintRows) or 0
        if allowance > 0 then share = visit / allowance end
    else
        -- Core's share, never a second copy of the arithmetic (retained rows against
        -- the raw listing total), and this severed surface may not name the
        -- retained-row field. nil leaves the answered anchor; a share Core did speak
        -- IS the fill, unanchored, so the bar and the line show one number.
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
    -- Rounded to a thousandth, so binary floating-point noise never reaches the fill.
    return math.floor((BAR_ANSWERED + (1 - BAR_ANSWERED) * share) * 1000 + 0.5) / 1000
end

-- The indicator's line: the percentage or nothing, never a page or a count, and both
-- forms NAME THE ADDON (this frame sits in Blizzard's window, where an unattributed
-- counter is anyone's). A yielded crawl reads "paused", naming no culprit
-- (Scanner.lua's OnForeignAuctionQuery says why none may be named).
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
    -- A COUNT where the percentage is a true and useless zero (the opening sprint and
    -- the whole-market download wait): the same figure the panel's line carries.
    if p.sprinting or p.waiting == "download" then
        local visit = renderableCount(p.visitSeen)
        if visit and visit > 0 then
            return BBB.FormatLabel("AH_TAB_SCAN_SHORT_COUNT",
                "bbb scan: |cffffd100%s|r", groupDigits(visit))
        end
    end
    return label("AH_TAB_SCAN_BUSY", "bbb scanning...")
end

-- SetText only when the RENDERED string (colour escapes included) moved: the body
-- re-renders once a second for the length of a crawl. Kept in a weak-keyed table
-- rather than as a field on a Blizzard region.
local lastRendered = setmetatable({}, { __mode = "k" })

-- The WRITE first, the memo after: a raising region must not leave `lastRendered`
-- claiming a string that was never drawn, which would freeze the panel on its old text.
local function setTextIfChanged(region, text)
    text = text or ""
    if lastRendered[region] == text then return end
    region:SetText(text)
    lastRendered[region] = text
end

-- ── Panel content ───────────────────────────────────────────────────────────

-- The automatic scan in force (Bridge.lua AutoscanEnabled: the player's choice, else
-- the install's default), nil for an unreadable preference. Under pcall: this cell is
-- evaluated inside statusLines(), where a raise would freeze the panel.
local function scannerEnabled()
    if type(BBB.AutoscanEnabled) ~= "function" then return nil end
    local ok, enabled = pcall(BBB.AutoscanEnabled, BBB)
    if not ok or enabled == nil then return nil end
    return enabled == true
end

-- The characters-tracked cell, through Core's promoted CharacterSummaryText (shared
-- with /bbb status and /bbb characters, which names a withheld character consent). A
-- line of its own here, so the lower-case copy opens on a capital (`UI.OpenOnCapital`).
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

-- Pcall the CALL, not the result (Bridge:GlobalTable's rule): AceDB's copyDefaults
-- raises while `self.db.global` is evaluated when the section is a scalar, and both
-- readers below run inside the argument to setTextIfChanged.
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

-- How many of the player's OWN auction rows this install holds, or nil without a
-- ledger: a COUNT, never a value out of one (the rows carry the player's buyout and
-- bid). The completeness rungs are Collectors.lua's BBB:AuctionCompletenessText,
-- shared with /bbb characters; without it the cell falls back to AH_TAB_AUCTIONS.
local function ownedAuctionLine(me)
    local ledger = me and me.auctions
    if type(ledger) ~= "table" or type(ledger.entries) ~= "table" then return nil end
    -- pcall'd and type-checked: a raise here would take the progress band and the
    -- buttons with it, and a table would print as an address. Either falls back to
    -- the count-only rung.
    local held = formatterAnswer(BBB.AuctionCompletenessText, "string", ledger)
    if held then
        return BBB.FormatLabel and BBB.FormatLabel("AH_TAB_AUCTIONS_HELD", "Your auctions: %s", held)
            or nil
    end
    local stored = #ledger.entries
    return BBB.FormatLabel and BBB.FormatLabel("AH_TAB_AUCTIONS", "Your auctions: %d stored", stored)
        or nil
end

-- How many realms' Black Market snapshots are held. Gated on BlackMarket.lua being
-- loaded, never on a consent flag: the count describes what is stored.
local function blackMarketLine()
    if not BBB.InitBlackMarket then return nil end
    local bmah = globalSection("bmah")
    if not bmah then return nil end
    local n = 0
    for _ in pairs(bmah) do n = n + 1 end
    if n == 0 then return nil end
    if not BBB.FormatLabel then return nil end
    -- Singular at one, the rule /bbb status follows over the same table.
    return n == 1 and BBB.FormatLabel("AH_TAB_BMAH_ONE", "Black Market: %d market", n)
        or BBB.FormatLabel("AH_TAB_BMAH", "Black Market: %d markets", n)
end

-- The desktop helper's version, dimmed, beside the diagnostic identity: the answer to
-- "is the app talking to this install". Never `lastSync`, which is price freshness and
-- is carried forward through a policy-only rewrite. The value is desktop-written and
-- UNTRUSTED (AppData.lua runs as addon Lua), so it goes through BBB.SafeEcho; a version
-- that strips to empty drops the cell.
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
    return BBB.FormatLabel("AH_TAB_APP_VERSION", "desktop app v%s", version)
end

-- Has NOTHING been consented (a fresh install)? One condition over the three predicates
-- Core's first consent rung ORs, not a copy of the ladder. Each call goes through
-- `grants`: they read AppData.lua's table, and a raise here would freeze the verdict.
local function nothingConsented()
    if not (BBB.MarketCollectionConsented and BBB.CharacterCollectionAllowed
        and BBB.LocalGoldCaptureAllowed) then
        return false
    end
    return not (grants(BBB.MarketCollectionConsented, false)
        or grants(BBB.CharacterCollectionAllowed, false)
        or grants(BBB.LocalGoldCaptureAllowed, false))
end

-- Is the SCAN lane shut, i.e. would StartScan refuse this client outright? Scanner.lua's
-- own refusal gates in its own order, so the button cannot offer a scan the scanner
-- would decline. Not the whole of BBB:ScanStatusText: its last rung, the automatic
-- crawl's switch, is a preference and a manual scan still runs with it off.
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

-- Is a sweep here kept rather than synced? Core.lua SyncHintText's rule: a standalone
-- install, or a market whose sweeps stay on this computer (LocalSweepOnlyMarket).
local function keptLocally()
    return standalone() or grants(BBB.LocalSweepOnlyMarket, false)
end

-- A NEUTRAL auction house the scan lane does not key as its own market
-- (`BBB:NeutralHouseKeyed`) is one the scanner stands down at; the panel says so instead
-- of offering a press. The scanner's own fail-safe reading: true only on a positive
-- neutral reading, false for an absent or raising one.
local function neutralKeyed()
    return grants(BBB.NeutralHouseKeyed, false)
end

local function neutralHouse()
    return grants(BBB.IsNeutralAuctionHouse, false) and not neutralKeyed()
end

local function neutralText()
    return label("SCANMSG_NEUTRAL_HOUSE", "Neutral auction houses are not scanned: use your faction's.")
end

-- Would Sync now be refused right now? Only in combat (RequestSync prints the refusal
-- to chat, behind this window), so the button greys and says why on hover. The edge
-- first, then the lockdown, read at every repaint and at the click, never captured:
-- `panel._fighting` is the edge BBB:OnAuctionTabCombat heard, since
-- PLAYER_REGEN_DISABLED fires BEFORE InCombatLockdown answers true.
local function syncBlocked()
    if panel and panel._fighting then return true end
    return BBB.ActionKit.inCombat("open")
end

-- The scan lane's closed axis in one sentence, or nil: Core's ScanStatusText, shared
-- with the button tooltips and /bbb status.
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
    -- A modern-house realm has no legacy scan lane, so "never" there would imply a scan
    -- that found nothing: the cell drops (the same rung as /bbb status).
    if not grants(BBB.IsAuctionHouseScannable, true) then
        return formatterAnswer(BBB.NotScannableText, "string")
    end
    local ok, at = pcall(BBB.GetLastScanAt, BBB)
    -- Core's ScanAgeText ladder ("never", "unknown", "just now"), shared with /bbb
    -- status. A formatter that cannot answer renders "unknown", as an unreadable stamp does.
    local age = ok and formatterAnswer(BBB.ScanAgeText, "string", at)
    --
    -- Through `label()`, so a file set without Locales/enUS.lua cannot raise here.
    return BBB.FormatLabel("AH_TAB_LAST_SCAN", "Last saved scan: %s",
        age or label("STATUS_AGE_UNKNOWN", "unknown"))
end

-- The panel's verdict, one of its two coloured lines, KEYED ON THE RUNG Core's ladder
-- names, never on its sentence. A limit of the game is muted, a lane the player can
-- reopen is a warning, and a capture the game or client refused is danger. The escape
-- wraps the WHOLE line from outside, so every substring stays byte-identical to /bbb
-- status's.
--
-- The scan lane is asked first: the general ladder clears on ANY granted axis, so a
-- character consent alone would read green over a scan lane that scans nothing. Only
-- the SHUT-LANE rung is shown, never the autoscan preference rung.
--
-- The state badge reads `verdictBadgeState`, recorded on the way through so there is
-- one ladder per tick; `muted` on every path that returns no line (refreshBadge).
local verdictBadgeState = "muted"

-- Whether this cadence's verdict was the scan lane's own refusal, so the band below
-- does not state that cause twice.
local verdictNamesScanLane = false

-- The verdict's sentence in the window's state register (`BBB.PaletteText`, under the
-- player's colour-vision palette), the colour /bbb status prints it in; the literal is
-- the fallback without the palette.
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
    -- pcall'd and type-checked: the answer is concatenated into the colour escape. An
    -- unreadable answer is not "nothing is closed", so it renders no green verdict.
    local ok, closed, rung = pcall(BBB.CollectionStatusText, BBB)
    if not ok or (closed ~= nil and type(closed) ~= "string") then return nil end
    -- With nothing consented at all, naming the scan lane would answer a narrower
    -- question than the player's. A STANDALONE install with no scan lane at all (plain
    -- Era, Hardcore, a lane-less region) takes Core's StandaloneStatusText instead.
    local standaloneWithoutLane = standalone()
        and not grants(BBB.IsScanUploadSupported, false)
    local shutLane = (not closed) and not standaloneWithoutLane and scanLaneShut()
    verdictBadgeState = closed and "danger" or (shutLane and "warn" or "ok")
    if shutLane then
        closed = scanStatusText()
        -- A lane known to be shut but not nameable is still shut: lose the line (and
        -- the badge with it) rather than render the green verdict over it.
        if not closed then
            verdictBadgeState = "muted"
            return nil
        end
        -- The verdict IS the scan lane's own sentence here, so the band under it has
        -- nothing to add (idleLine).
        verdictNamesScanLane = true
    end
    -- A LIMIT OF THE GAME (no upload lane for this version or region, a WoW Forever
    -- hardcore realm) is a permanent fact, stated in the muted register.
    if closed and LIMIT_RUNGS[rung] then
        verdictBadgeState = "muted"
        return closed
    end
    -- A lane the player can reopen (sharing off, AppData.lua awaiting the app's
    -- settings) is a warning, as the dock's scan section titles the same two states.
    if closed and REOPENABLE_RUNGS[rung] then verdictBadgeState = "warn" end
    -- A refusal keeps the danger badge and its sentence takes the same register.
    if closed and verdictBadgeState == "danger" then
        return verdictInk("danger", "e0605c", closed)
    end
    if closed then return verdictInk("warn", "ff8000", closed) end
    -- A NEUTRAL HOUSE: the lane is open but nothing is scanned here, said in the muted
    -- register; the band stands down (`idleLine`).
    if neutralHouse() then
        verdictBadgeState = "muted"
        return label("AH_TAB_NEUTRAL", "Neutral auction house: its market is its own,"
            .. " so it is not scanned. Scan at your faction's auction house.")
    end
    if neutralKeyed() then
        verdictBadgeState = "muted"
        return label("SCANMSG_NEUTRAL_HOUSE_KEYED", "This is a neutral auction house. Its scan is"
            .. " saved separately from your faction's.")
    end
    -- On a standalone install the green arm names what runs there (the player's scans
    -- and their guild's, nothing uploaded): Core's StandaloneStatusText.
    local own = standalone() and formatterAnswer(BBB.StandaloneStatusText, "string")
    if own then return verdictInk("ok", "20ff20", own) end
    -- The scan lane was asked above and stands open: the panel is about scans.
    if not standaloneWithoutLane then
        return verdictInk("ok", "20ff20",
            label("AH_TAB_STATE_SCANS_ON", "Auction scan sharing: on for this realm"))
    end
    return verdictInk("ok", "20ff20",
        label("AH_TAB_STATE_OK", "Collection is on for this realm"))
end

-- The panel's one pointer at the site when nothing is consented: the plain address on
-- every install, never a line advertising what the app adds. A standalone Mac, which runs
-- no desktop app, is told which computer one runs on instead; an install an app writes
-- keeps the address.
local function appSourceLine()
    if not nothingConsented() then return nil end
    if grants(BBB.IsStandalone, false) and grants(BBB.GameRunsOnMac, false) then
        return label("AH_TAB_APP_SOURCE_MAC", "The desktop app runs on Windows")
    end
    return label("AH_TAB_APP_SOURCE", "The desktop app is at bootybaybroker.com")
end

-- The diagnostic identity, the panel's last line, unlabelled and dimmed: data key,
-- addon version and game version, the three strings a bug report wants. Identity
-- tokens, not prices.
--
-- MEMOIZED under Bridge.lua's prime rules: the fill is refused until the client names
-- its realm and, on Classic, the character has a side, so neither GetRealmName's
-- "UnknownRealm" placeholder nor a "<Realm>-Neutral" key is frozen for the session.
local identityMemo = nil

-- All three reads go through clientAnswer: where the memo is refused they run on every
-- refresh inside setTextIfChanged's argument. An unreadable key renders "nil" and
-- leaves the memo refused, so the next refresh retries.
local function identityLine()
    if identityMemo then return identityMemo end
    -- A local, so the refusal below tests the ANSWER rather than its input.
    local versionToken = clientAnswer(BBB.GameVersionToken, "string")
    local line = BBB.FormatLabel("AH_TAB_IDENTITY", "%s · %s · v%s",
        tostring(clientAnswer(BBB.GetDataKey, "string")),
        tostring(versionToken),
        tostring(BBB.version))
    if not clientAnswer(BBB.GetUploadRealmName, "string") then return line end
    if BBB.IS_CLASSIC then
        local faction = clientAnswer(BBB.GetFactionKey, "string")
        if faction ~= "Alliance" and faction ~= "Horde" then return line end
        -- Classic only: GetGameVersion falls back to classic-era until the client
        -- names its interface, and a memo taken then would pin the wrong flavor.
        if BBB.INTERFACE == nil then return line end
    end
    -- A failed version read is refused on every flavor: a raise inside
    -- GameVersionToken can happen on a settled client and must not freeze "nil".
    if versionToken == nil then return line end
    identityMemo = line
    return line
end

-- The automatic crawl's switch: the state sentence is Core's AutoscanStateText, and
-- the command pointer and qualifier are this panel's. The caller reads the profile
-- (a corrupt `scanner` section raises), and an unreadable preference renders no line.
--
-- Where /bbb autoscan exists (HasSweepLane) the panel draws a check box bound to the
-- command and this line stands down; elsewhere no sweep can run, so no switch is named.
local function autoscanIsAControl()
    return grants(BBB.HasSweepLane, false)
end

local function autoscanLine()
    if not autoscanIsAControl() then return nil end
    -- The box carries the state where it was built; this line is the fallback.
    if panel and panel.autoscan then return nil end
    local enabled = scannerEnabled()
    if enabled == nil then return nil end
    -- The hand-written pair below is the fallback for a formatter that is absent or
    -- cannot answer: the state is known here, only its sentence is missing.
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

-- The check box's words. A ticked box would promise a scan the shut lane never runs,
-- so while the sweep is not allowed the words say so, in /bbb autoscan's own token.
local function autoscanWords()
    local words = label("AH_TAB_AUTOSCAN_BOX", "Scan automatically when the auction house"
        .. " opens")
    if scannerEnabled() and not grants(BBB.ScanSweepAllowed, true) then
        words = words .. label("AH_TAB_AUTOSCAN_IDLE", " (nothing is scanned yet)")
    end
    return words
end

-- The box's press: the slash command's own arm, `/bbb autoscan on|off`, so the box and
-- the command cannot come to disagree about who may flip the switch or what it prints
-- when they do.
local function setAutoscan(on)
    if type(BBB.OnSlashCommand) ~= "function" then return false end
    return (pcall(BBB.OnSlashCommand, BBB, on and "autoscan on" or "autoscan off"))
end

-- The player's own switch, read through Bridge:ProfileTable as /bbb status reads it;
-- unreadable is nil, which renders no line.
local function tooltipPreference()
    local pref = BBB.ProfileTable and BBB:ProfileTable("tooltip")
    if not pref then return nil end
    return pref.enabled and true or false
end

-- Whether the item tooltip's price line is showing and the command that flips it, or
-- nil where this client has no such line. The band's reward sentence promises tooltip
-- prices, and a player who switched the line off needs to see why they get none.
-- Gated as the command is (Core.lua priceLinesReachable): CanReceivePriceDelivery (the
-- kill switch and a price pool for this game version and region), or the kill switch, a
-- scanner and a market the player's own sweep prices (LocalSweepOnlyMarket). No price
-- state is consulted: the value is a profile boolean.
local function tooltipLine()
    if not (grants(BBB.CanReceivePriceDelivery, false)
        or (BBB.IN_GAME_PRICE_DELIVERY_ENABLED and type(BBB.StartScan) == "function"
            and grants(BBB.LocalSweepOnlyMarket, false))) then
        return nil
    end
    local showing = tooltipPreference()
    if showing == nil then return nil end
    local line = showing and label("AH_TAB_TOOLTIP_ON", "Tooltip prices: on")
        or label("AH_TAB_TOOLTIP_OFF", "Tooltip prices: off")
    -- Unconditional: the gate above is `/bbb tooltip`'s own arm condition.
    return line .. label("AH_TAB_TOOLTIP_CMD", " (/bbb tooltip)")
end

-- BLOCKS, not a flat list: an empty block leaves no double blank. select("#", ...)
-- rather than an array literal, because a nil FIRST element would leave a hole that
-- stops ipairs and drops the lines after it.
local function block(...)
    local lines = {}
    for i = 1, select("#", ...) do
        local line = select(i, ...)
        if line then lines[#lines + 1] = line end
    end
    if #lines == 0 then return nil end
    return table.concat(lines, "\n")
end

-- The verdict; what the scanner has done and whether it is armed. What the account
-- HOLDS is the other column's. Nothing here reads a price.
local function statusLines()
    local blocks = {}
    local function add(entry) if entry then blocks[#blocks + 1] = entry end end

    -- The verdict, with the panel's one pointer at the site in the states that name
    -- the desktop app (nothing consented); it names no price.
    add(block(verdictLine(), appSourceLine()))
    -- The scanner's record and the two switches the player holds (automatic scan,
    -- tooltip line); an absent cell costs only its own line (block()).
    add(block(lastScanLine(), autoscanLine(), tooltipLine()))
    -- The sign-off is the button row's dim footer (`signOffLine`).
    return table.concat(blocks, "\n\n")
end

-- The sign-off: the data key, the addon and game versions and the desktop app's
-- version, as ONE dim line (the cell's own ink dims it). No price, no market value, no
-- "loaded" count, and no line saying where prices are viewed or where a scan goes.
local function signOffLine()
    local identity, app = identityLine(), appVersionLine()
    if identity and app then return identity .. " · " .. app end
    return identity or app
end

-- The right column: what this addon HOLDS for the player, as counters only (the
-- owned-auction ledger's buyout and bid never render here).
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

-- The band's idle sentence when nothing runs and nothing settled this visit, in the
-- order the player can act on: (1) the lane is shut, in Core's shared sentence; (2) an
-- automatic start is pending, read off the SCANNER's record (`waiting == "starting"`)
-- rather than the preference, which stays on after the retry budget is spent; (3)
-- otherwise the press beside the band starts one, said with the automatic scan's being
-- off where it is. No `waiting` falls to rung 3.
--
-- VERDICT_COVERS_SCAN: the verdict rungs whose sentence already states why the scan
-- lane is shut, so the band does not say one cause twice. `sharing_off` and
-- `unsupported` stand down when the lane's own sentence names the same cause;
-- `policy_unwritten` only when the two strings match (plain Era's version-shut lane
-- keeps its band). The greyed Scan now still names the cause on hover.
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
    -- At a neutral house the verdict already says it (verdictLine).
    if neutralHouse() then return nil end
    if p and p.waiting == "starting" then
        return label("AH_TAB_IDLE_AUTO",
            "No scan yet this visit. The automatic scan starts on its own.")
    end
    -- No automatic scan comes (the install's default or the player's off), so the
    -- sentence says the press is the way this house is read.
    if scannerEnabled() == false then
        return label("AH_TAB_IDLE_MANUAL",
            "The automatic scan is off. Press Scan now to read this auction house.")
    end
    return label("AH_TAB_IDLE_PRESS", "Press Scan now to read this auction house.")
end

-- The dim second line under the band; its two states never both hold.
--   settled → the next action (Sync now), asked only when the record says the export
--     was stored (outcomeCaptured). Panel-owned, not part of ScanOutcomeText.
--   idle → what a scan does: its own prices on the realm it read, at once. Static,
--     gated on the kill switch alone: no window read, no price accessor, no realm or
--     deadline named, so the panel's price sever holds.
local function hintLine(state)
    if state == "settled" then
        -- Where nothing of a sweep syncs (keptLocally) the press is Save now: the reload
        -- keeps the sweep (`buildPanel` captions it).
        if keptLocally() then
            return label("AH_TAB_SAVE_HINT", "Press Save now to write it to disk.")
        end
        return label("AH_TAB_SYNC_HINT", "Press Sync now to write it to disk.")
    end
    -- Anything else — a sweep in flight above all — has no next action to name.
    if state ~= "idle" then return nil end
    if not BBB.IN_GAME_PRICE_DELIVERY_ENABLED then return nil end
    -- Not beside a refusal (a shut lane runs no scan) nor at a neutral house.
    if scanLaneShut() or neutralHouse() then return nil end
    return label("AH_TAB_SCAN_REWARD",
        "When a scan finishes, your item tooltips and bags show this realm's prices right away.")
end

-- The PANEL's regions, not the progress section's: the section is down whenever there
-- is no sweep, and these are what the band says then.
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

-- The hint's place under the band's first sentence: a line box and 4 px under the
-- band's top while that sentence stands on one row, and under the sentence's own foot
-- where a translation folds it, keeping the rows the sentence left of the band's four.
-- Latched on the sentence's rows.
local function placeHint()
    local hint, idle = panel and panel.hint, panel and panel.idle
    local progress, layout = panel and panel.progress, panel and panel._column
    if type(hint) ~= "table" or type(progress) ~= "table" or type(layout) ~= "table"
        or type(hint.SetPoint) ~= "function" then
        return
    end
    local rows = 1
    if type(idle) == "table" and idle.IsShown and idle:IsShown() then
        local height = 0
        local shell = toolkit()
        if shell and type(shell.TextHeight) == "function" then
            local ok, measured = pcall(shell.TextHeight, idle, layout.lineBox)
            if ok and type(measured) == "number" then height = measured end
        elseif type(idle.GetStringHeight) == "function" then
            local ok, measured = pcall(idle.GetStringHeight, idle)
            if ok and type(measured) == "number" then height = measured end
        end
        rows = math.max(1, math.floor(height / layout.lineBox + 0.5))
    end
    if panel._hintRows == rows then return end
    panel._hintRows = rows
    if hint.ClearAllPoints then hint:ClearAllPoints() end
    if rows > 1 then
        hint:SetPoint("TOPLEFT", idle, "BOTTOMLEFT", 0, -4)
    else
        hint:SetPoint("TOPLEFT", progress, "TOPLEFT", 0, -(layout.lineBox + 4))
    end
    if type(hint.SetMaxLines) == "function" and type(layout.idleLines) == "number" then
        pcall(hint.SetMaxLines, hint, math.max(1, layout.idleLines - rows))
    end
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

-- The band's second press in its resting words (Sync now, or Save now on a standalone
-- install), or while a sweep runs in words that say the reload ends it. Rewritten only
-- when the sweep starts or stops.
local sizeToCaption

local function captionSync(button, running)
    if button._bbbRunningCaption == running then return end
    button._bbbRunningCaption = running
    local words
    if running then
        words = function() return label("AH_TAB_SYNC_RUNNING", "Reload (ends scan)") end
    elseif button._bbbSaving then
        words = function() return label("AH_TAB_SAVE", "Save now") end
    else
        words = function() return label("AH_TAB_SYNC", "Sync now") end
    end
    if type(button.SetWords) == "function" then
        pcall(button.SetWords, button, words)
    elseif button.SetText then
        button:SetText(words())
        sizeToCaption(button)
    end
end

-- Whether the band's first press is the player's Pause: a crawl the scanner can pause for
-- this visit (GetScanProgress's `pausable`), or one whose pause waits on the page in
-- hand (`pausing`), where the build has the call. Otherwise it is Scan now.
local function pauseShown(p)
    return p.running == true and (p.pausable == true or p.pausing == true)
        and type(BBB.PauseScanForVisit) == "function"
end

-- The first press in the words of what it does now. Rewritten only when that changes.
local function captionScan(button, pause)
    if button._bbbPauseCaption == pause then return end
    button._bbbPauseCaption = pause
    local words
    if pause then
        words = function() return label("AH_TAB_PAUSE", "Pause scan") end
    else
        words = function() return label("AH_TAB_SCAN", "Scan now") end
    end
    if type(button.SetWords) == "function" then
        pcall(button.SetWords, button, words)
    elseif button.SetText then
        button:SetText(words())
        sizeToCaption(button)
    end
end

local function refreshProgress(p, percent)
    local section = panel and panel.progress
    if not section then return end
    local bar = section.bar
    if not p.running then
        -- The verdict of the sweep that just ended, through Core's shared formatter
        -- (byte-identical to /bbb status); without it the idle sentence stands.
        local text, outcome = outcomeText()
        -- Three hint states: a settled record whose export was refused has a verdict
        -- and nothing to sync, so its row stays empty (outcomeCaptured).
        local hint = "idle"
        if text then hint = outcomeCaptured(outcome) and "settled" or nil end
        refreshHint(hint)
        refreshIdle(p, text == nil)
        pcall(placeHint)
        if not text then
            -- No sweep to report: the SECTION goes down and the idle sentence has the
            -- band, so a stale verdict never passes for a fresh one. The bar is
            -- cleared and hidden explicitly: hiding the parent leaves its shown flag.
            if bar then
                fillBar(bar, 0)
                if bar.Hide then bar:Hide() end
            end
            if section.Hide then section:Hide() end
            return
        end
        if section.text and section.text.SetText then setTextIfChanged(section.text, text) end
        -- A settled sweep has no fill to claim; the clear must not wait for the Hide
        -- (buildPanel probes a bar for its fill, not for Hide).
        if bar then
            fillBar(bar, 0)
            if bar.Hide then bar:Hide() end
        end
        if section.Show then section:Show() end
        return
    end
    -- A sweep in flight owns the whole band; the bar draws in the hint's row.
    refreshIdle(p, false)
    refreshHint(nil)
    pcall(placeHint)
    if section.text and section.text.SetText then
        setTextIfChanged(section.text, progressLine(p, percent))
    end
    if bar then
        -- The fill needs no guard: buildPanel keeps no bar it could not probe for one.
        -- THE BAR'S OWN NUMBER (barFill's phase model), not the line's percentage:
        -- the share withholds itself exactly when an instrument most needs to show.
        local fill = barFill(p, percent)
        if fill then
            -- A fraction 0..1, on whichever body the bar has (fillBar).
            fillBar(bar, fill)
            if bar.Show then bar:Show() end
        else
            -- An empty auction house: hide the bar (an empty bar would read "0% done")
            -- and clear its fill on the way down, since a bar may not be hideable.
            fillBar(bar, 0)
            if bar.Hide then bar:Hide() end
        end
    end
    if section.Show then section:Show() end
end

-- ── The state badge ─────────────────────────────────────────────────────────
--
-- A glyph and a hue for the verdict the left column's first line states, read off
-- verdictLine's own record (`verdictBadgeState`), never a second ladder. No key: the
-- sentence beside it carries the words, so the badge adds no translator string.
local function refreshBadge()
    local badge = panel and panel.stateBadge
    if type(badge) ~= "table" or type(badge.SetState) ~= "function" then return end
    pcall(badge.SetState, badge, verdictBadgeState, nil, nil)
end

-- ── The hand-over to the dock's first sub-tab ───────────────────────────────
--
-- The dock mounts into BBB:AuctionPanelDock with a tab bar whose FIRST tab is this
-- view, so the status container is re-parented into the dock's status frame (spec 01
-- section 9.6): nothing is re-laid-out. Read-only (UI.AHDock, Dock:Mode, Dock:Content)
-- and latched: `statusDocked` bounds it to one hand-over per mount, `statusHosted` says
-- whether the cells could be carried (carry() needs SetParent). Two-way: a companion
-- mount on a later visit hides the dock's status slot, so the view is handed back to
-- the panel, anchored as buildPanel anchored it.
local statusDocked = false
local statusHosted = false

-- The view's own ground, up while it stands alone in the well and down while the dock
-- carries it (the dock's well is one ground under every pane), through the theme's
-- repaint so nothing new is drawn.
local function showStatusGround(host, shown)
    if type(host) ~= "table" then return end
    if type(host.SetGroundShown) == "function" then
        pcall(host.SetGroundShown, host, shown)
        return
    end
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
    -- Only the embedded mount carries this panel; the companion mount has nothing of
    -- ours in the auction frame to host.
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

-- TWO SPEEDS: the progress line, bar and indicator refresh every second, the BODY
-- every BODY_REFRESH_TICKS ticks (its cells are session-invariant or move by the
-- minute). Counted in ticks so a client with no server time still refreshes, and
-- anything that opens the panel passes `force`. Safe because a consent change lands
-- only through a desktop write plus a /reload, never mid-tick. The scanner's
-- notification and the fight's edges repaint at once besides (OnScanStateChanged,
-- OnAuctionTabCombat).
local BODY_REFRESH_TICKS = 5
local bodyCooldown = 0

-- The body's row cap for what the band shows right now: the rows above the band while
-- any of its occupants is up, the band's rows too while none is (BODY_OPEN_MAX_LINES).
-- Read off the band's regions, never re-derived. Latched.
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

-- The automatic-scan check box: shown only where the command exists and the
-- preference reads, ticked as it is, its words re-resolved (the "nothing is scanned
-- yet" qualifier).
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

-- The left column, stacked from what it measured: body, check box, then the band,
-- never under its floor. Re-anchored only when the measured height changes, and FROZEN
-- while a sweep runs, so the band never moves under the player mid-scan.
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
    progress:SetPoint("TOPLEFT", host, "TOPLEFT", layout.bandInset or layout.inset, -top)
end

-- `p` is optional so a caller that already read the scanner (the ticker) does not
-- read it twice; every other call site just wants the panel brought up to date.
local function refreshPanel(p, percent, force)
    if not panel then return end
    -- FIRST: the dock mounts at fan-out priority 40 after this handler's 20, so the
    -- sub-tab does not exist on the visit that builds the panel. Latched, and pcall'd so
    -- a presentation step can never cost the panel its cells.
    pcall(ensureStatusDocked)
    p = p or scanProgress()
    if force or bodyCooldown <= 0 then
        -- Minus the tick doing the rebuilding, so the body refreshes every
        -- BODY_REFRESH_TICKS ticks rather than one more.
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
        -- THE HEARTBEAT: counted only once both columns were assembled. They are built
        -- inside setTextIfChanged's argument, so a raise freezes the region on its last
        -- string, and a frozen panel and an unchanged one render alike: this count is
        -- the only tell. Last statement of the branch, so it speaks for the body and
        -- nothing after it. tonumber, not `or 0`: the field hangs off a globally named
        -- frame. Nothing in the addon reads it; it is the off-client handle.
        --
        -- The badge rides the body's cadence (it mirrors the verdict), above the
        -- heartbeat: a badge that could not be set is a refresh that did not complete.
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
        -- Pause scan while a crawl the player can pause runs, so the house's listing is
        -- theirs again this visit; greyed once the pause waits on the page in hand.
        -- Otherwise Scan now, greyed while another sweep is live (StartScan would
        -- refuse), wherever the lane is SHUT (StartScan's refusal goes to chat, behind
        -- this window), and at a neutral house; the hover and the band say why.
        local pause = pauseShown(p)
        captionScan(panel.scanButton, pause)
        offerPress(panel.scanButton, (pause and p.pausable == true)
            or not (p.running or scanLaneShut() or neutralHouse()))
    end
    if panel.syncButton then
        -- Greyed in combat alone, where RequestSync refuses into chat. Never for a
        -- running scan: the player's explicit save outranks a partial sweep, so the
        -- caption says what pressing it then costs.
        offerPress(panel.syncButton, not syncBlocked())
        captionSync(panel.syncButton, p.running == true)
    end
end

-- The indicator answers to the sweep, not to our tab, and is a CHILD of the auction
-- frame; auctionHouseShown() takes it down before the next visit re-shows the frame.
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

-- IsShown is the frame's OWN flag: Blizzard's AuctionFrame_OnShow clicks tab 1 on every
-- open, so a panel left flagged shown is reset before the player sees it.
local function panelIsShown()
    return (panel and panel.IsShown and panel:IsShown()) and true or false
end

-- Does anything still need a tick? The panel is shown or a sweep runs, and neither
-- outlives the house closing. The frame probe fails open, so the scanner's `ahOpen`
-- (kept from the real SHOW/CLOSED pair) is the end-of-visit signal, read without
-- registering AUCTION_HOUSE_CLOSED. `open == false`: nil means not told yet.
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

-- The chain's one callback, made once rather than a closure per tick.
local refreshTick

-- One second, and ONLY while tickWanted: the chain re-arms from its own callback and
-- otherwise stops, so an untouched tab costs nothing.
-- What it alone moves has no event: a crawl's page counts, the gate and yield clocks,
-- and the body's ages.
local function scheduleRefresh(p)
    if refreshScheduled then return end
    -- `p` is the caller's progress read, threaded so the tick does not ask twice.
    if not tickWanted(p) then return end
    -- Through BBB.ClientAfter, which contains the C_Timer namespace read too (a
    -- foreign value in that global would otherwise raise before any pcall). The flag
    -- is set only once the arm RETURNED true: set before, a refused arm would leave it
    -- true and stop every later refresh.
    local armed = BBB.ClientAfter(1, refreshTick)
    if armed then refreshScheduled = true end
end

refreshTick = function()
    refreshScheduled = false
    -- pcall'd, the re-arm included: a raise in a bare timer callback is swallowed and
    -- would stop the chain silently. One scanner read and one percentage per tick,
    -- threaded into both surfaces.
    local ticked = scanProgress()
    local share = sharePercent(ticked)
    if panelIsShown() then pcall(refreshPanel, ticked, share) end
    pcall(refreshIndicator, ticked, share)
    pcall(scheduleRefresh, ticked)
end

-- Our two ROOTS carry global names, the only handle an off-client test has (and
-- reachable from /framestack); the pieces inside them do not, so no other addon can
-- collide with them.
local PANEL_NAME = "BootyBayBrokerAuctionPanel"
local INDICATOR_NAME = "BootyBayBrokerScanIndicator"

-- ── The panel's layout, as named quantities ─────────────────────────────────
-- Derived from the well: the panel is anchored TOPLEFT (22, -75) / BOTTOMRIGHT
-- (-74, 40) inside Blizzard's 832 x 447 AuctionFrame, a 736 x 332 well on a 4-px
-- scale, inset by PANEL_INSET (12 + 496 + 24 + 192 + 12 = 736). The account column is
-- as narrow as its counters; the house column takes the rest. The suite asserts the
-- relationships, not the numbers.
local PANEL_WIDTH = 736
local PANEL_INSET = 12
local COLUMN_GUTTER = 24
local COLUMN_WIDTH = 496
-- One text line of the body face (1.2 x its 12 units), which the bar clears (the band's
-- strings are full of descenders).
local LINE_BOX = 15
-- The body's leading: the lines are separate facts, not a paragraph.
local BODY_SPACING = 4
-- The column headings ("This auction house", "Your account") in the dock's section-head
-- step: one line of that face, the gap within a group, then the column's first line.
-- The body and the holdings start under them at BODY_TOP. This gap and the two under the
-- body (AUTOSCAN_GAP, BAND_GAP) are the well's smallest step, which is what leaves the
-- body seven rows over a speaking band (BODY_MAX_LINES): a translated verdict's three
-- and the four lines under it.
local HEAD_BOX = 17
local HEADING_GAP = 4
local BODY_TOP = PANEL_INSET + HEAD_BOX + HEADING_GAP
-- The automatic-scan check box (where /bbb autoscan exists): one control row, a gap
-- under the body.
local AUTOSCAN_ROW = 22
local AUTOSCAN_GAP = 4
-- The buttons: a floor, the padding a caption gets past it, and the gutter between
-- them. 120 is what "Scan now" and "Sync now" have always occupied, so enUS pixels
-- do not move.
local BUTTON_MIN_WIDTH = 120
local BUTTON_PADDING = 24
local BUTTON_HEIGHT = 22
local BUTTON_GUTTER = 8
-- The re-skin's own two quantities, both derived from the button row rather than
-- chosen: the footer rule sits one comfortable gap above the buttons, and what stands
-- above it keeps the same gap off it.
local FOOTER_RULE_Y = PANEL_INSET + BUTTON_HEIGHT + 10
local RULE_INSET = 4
-- The well's height where it is SHORTEST: under the dock's tab row (UI/AHDock.lua's
-- UI.DOCK_WELL_INSET neighbours, 8 + 22), so every cap below holds in both mounts.
local PANEL_HEIGHT = 332
local SLOT_HEIGHT = PANEL_HEIGHT - 30
-- The idle sentence's line cap (see its cell): the longest sentence it carries takes
-- three rows of the column translated or not, and a fourth is the margin for a face
-- whose glyphs run wider than the column's 71-glyph budget assumes — Cyrillic's do.
local IDLE_MAX_LINES = 4
-- THE BAND FOLLOWS THE BODY, one BAND_GAP under it (and the check box), measured; it
-- moves only on the body's own cadence and never mid-sweep. BAND_FLOOR is the lowest
-- it may start: the idle row's four lines still end a rule inset above the footer rule
-- of the shortest slot; the hint under it, one line shorter and anchored a line box
-- and 4 px lower, ends on that rule there and clears it wherever the body is at its cap.
local BAND_GAP = 6
local BAND_HEIGHT = 30
local BAND_FLOOR = SLOT_HEIGHT - FOOTER_RULE_Y - RULE_INSET - IDLE_MAX_LINES * LINE_BOX
-- The body's LINE CAP: every row it may occupy above the lowest band, with the check
-- box under it. The body folds (a translated verdict takes up to three rows); past the
-- cap the LAST row truncates.
local BODY_MAX_LINES = math.floor((BAND_FLOOR - BAND_GAP - AUTOSCAN_GAP - AUTOSCAN_ROW
    - BODY_TOP + BODY_SPACING) / (LINE_BOX + BODY_SPACING))
-- The body's cap while the band SHOWS NOTHING: down to the footer rule. That is exactly
-- where the verdict names a shut scan lane, and no sweep can start until a /reload, so
-- the band never takes its rows back.
local BODY_OPEN_MAX_LINES = math.floor((SLOT_HEIGHT - FOOTER_RULE_Y - RULE_INSET
    - AUTOSCAN_GAP - AUTOSCAN_ROW - BODY_TOP + BODY_SPACING) / (LINE_BOX + BODY_SPACING))
-- The progress bar: as wide as the line above it and as tall as the dock's Scan tab
-- bar, so the two hosts of one scan draw one bar.
local BAR_HEIGHT = 6
-- The TITLE's bound, from the INDICATOR's box, the only other thing of ours in
-- Blizzard's header row. The title centres on the auction frame (x=416) and grows both
-- ways; the indicator's box starts at x=510, so 2 x (510 - 416) = 188 is where they
-- meet, and 180 keeps 4 px each side.
local TITLE_WIDTH = 180
-- The right column's LINE CAP: it folds into everything from under its heading to the
-- footer rule, since a joined sentence ("characters tracked: 0 · character sync is
-- off…") runs past the column's width, and truncated it loses the fix.
local HOLDINGS_MAX_LINES = math.floor(
    (SLOT_HEIGHT - FOOTER_RULE_Y - RULE_INSET - BODY_TOP + BODY_SPACING)
    / (LINE_BOX + BODY_SPACING))
-- The state badge's box: glyph-only, one square as wide as the check box under it
-- (UI.CHECK_BOX_SIZE), so the verdict and the check box's words start on one x.
local BADGE_BOX = 20
-- The left column's hanging indent where the badge stands in front of it: the badge's
-- box and one gap of the panel's 4-px scale. The body keeps its column's right edge,
-- so the gutter and the right column do not move.
local BODY_INDENT = BADGE_BOX + 4

-- The badge's box (LINE_BOX + 2 tall) is CENTRED ON THE VERDICT'S FIRST LINE, whose
-- height is the step `Theme.font` answers for `body` (LINE_BOX where the theme
-- cannot say).
local function badgeTop(shell)
    local line = LINE_BOX
    local theme = type(shell) == "table" and shell.Theme or nil
    if type(theme) == "table" and type(theme.font) == "function" then
        local ok, descriptor = pcall(theme.font, "body")
        if ok and type(descriptor) == "table" and type(descriptor.size) == "number"
            and descriptor.size > 0 then
            line = descriptor.size
        end
    end
    return BODY_TOP + line / 2 - (LINE_BOX + 2) / 2
end

-- One panel cell, CREATED ON THE FRAME IT IS HANDED (the panel or the progress
-- section): UI.Label builds on its parent, so the region lands in the panel's own
-- `_regions`, the record both price fences walk under known paths (`panel.body`,
-- `panel.holdings`, `panel.idle`, `panel.hint`, `panel.progress.text`). Where it is
-- CARRIED is carry()'s question.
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
    -- UI.Label's four decisions for a client with no catalog; the font is inherited
    -- from the shipped Blizzard font object.
    if region.SetJustifyH then pcall(region.SetJustifyH, region, opts.justify or "LEFT") end
    if type(opts.width) == "number" and region.SetWidth then
        pcall(region.SetWidth, region, opts.width)
    end
    if region.SetWordWrap then
        pcall(region.SetWordWrap, region, opts.wrap and true or false)
    end
    -- The line cap UI.Label applies, so the body cannot fold past the band without the
    -- catalog.
    if opts.wrap and type(opts.maxLines) == "number" and region.SetMaxLines then
        pcall(region.SetMaxLines, region, opts.maxLines)
    end
    if type(opts.point) == "table" and region.SetPoint then
        pcall(region.SetPoint, region, opts.point[1], opts.point[2], opts.point[3],
            opts.point[4], opts.point[5])
    end
    return region
end

-- Hand a cell to the status container, so ONE Show/Hide takes the view down. A client
-- that refuses SetParent keeps the full-bleed layout (the caller latches the refusal
-- and never docks): a view the sub-tab cannot hide would paint through its sibling.
local function carry(region, host)
    if type(region) ~= "table" or type(host) ~= "table" or region == host then
        return false
    end
    if type(region.SetParent) ~= "function" then return false end
    return (pcall(region.SetParent, region, host))
end

-- A hover tooltip on one of our buttons: HookScript where the client offers it (the
-- template is Blizzard's), feature-detected and pcall'd (GameTooltip is shared, and a
-- raising tooltip would take the click down). `caption` is the button's own resolved
-- caption; `reasonFn` answers the state half (why a greyed button is greyed) on every
-- hover. Tooltip inks come from the window's palette (`BBB.PaletteRGB`), with the old
-- numbers as the fallback.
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
    -- A nil key is a body the caller already resolved.
    local body = bodyKey and label(bodyKey, bodyText) or bodyText
    -- Last, and only when there is one: a greyed press says why in the client's red, as
    -- its own disabled tooltips do; a live press's line is a warning and keeps that hue.
    local why = reasonFn and reasonFn()
    if type(why) ~= "string" or why == "" then why = nil end
    local read, enabled = pcall(function() return owner:IsEnabled() end)
    local refused = read and enabled == false
    -- The client's convention, through the kit's one writer where it loaded: the caption
    -- the white title, the body the gold line.
    local line = BBB.UI and BBB.UI.TooltipLine
    if type(line) == "function" then
        line(tip, "title", caption)
        line(tip, "line", body)
        if why then line(tip, refused and "refusal" or "reason", why) end
    else
        -- The palette's own registers (Theme.lua `tip.body`, `tip.head`, `tip.reason`,
        -- `tip.refusal`); the trailing true is wrap: these are sentences, not captions.
        local tr, tg, tb = tipInk("tip.body", 1, 1, 1)
        tip:AddLine(caption, tr, tg, tb)
        local lr, lg, lb = tipInk("tip.head", 1, 0.82, 0)
        tip:AddLine(body, lr, lg, lb, true)
        if why then
            local rr, rg, rb
            if refused then
                rr, rg, rb = tipInk("tip.refusal", 1, 0.125, 0.125)
            else
                rr, rg, rb = tipInk("tip.reason", 1, 0.5, 0)
            end
            tip:AddLine(why, rr, rg, rb, true)
        end
    end
    tip:Show()
end

-- `caption` may be a function answering (caption, bodyKey, bodyText) at hover time, for
-- a press whose words follow its state.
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
        if type(caption) == "function" then
            local ok, said, key, text = pcall(caption)
            if not ok then return end
            pcall(drawTooltip, tip, self, said, key, text, reasonFn)
            return
        end
        pcall(drawTooltip, tip, self, caption, bodyKey, bodyText, reasonFn)
    end)
    wire(button, "OnLeave", function(self)
        local tip = _G.GameTooltip
        if type(tip) ~= "table" or type(tip.Hide) ~= "function" then return end
        -- Dismiss only a tooltip that is OURS: the shared GameTooltip may already be
        -- showing another addon's content when this OnLeave runs.
        if type(tip.GetOwner) == "function" then
            local ok, owner = pcall(tip.GetOwner, tip)
            if ok and owner ~= nil then
                owner = BBB.PlainValue(owner)
                if owner == nil or owner ~= self then return end
            end
        end
        pcall(tip.Hide, tip)
    end)
end

-- Size a button to its caption, never under 120 px (enUS stays byte-identical):
-- UIPanelButtonTemplate gives its FontString no width, so a longer translated caption
-- overflows the art silently. The WHOLE caption: a modern client answers
-- GetStringWidth with the cut width of a bounded region, so GetUnboundedStringWidth
-- is read first (as UI.TextWidth does).
local CAPTION_WIDTH_READS = { "GetUnboundedStringWidth", "GetStringWidth" }

local function captionInk(fs)
    local measure = BBB.UI and BBB.UI.TextWidth
    if type(measure) == "function" then
        local ok, ink = pcall(measure, fs, 0)
        -- `ink ~= ink` is NaN, which math.max would carry through.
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

sizeToCaption = function(button)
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

-- One of the band's two presses: the kit's press where there is a kit (Scan now the
-- primary, Sync now or Save now the secondary), sized to its word over the template
-- path's floor and padding and NAMED, so macros, /framestack and the suites reach it.
-- Without the kit, Blizzard's template; a kit build that raised after the client
-- published the name has that frame hidden before the template takes the name.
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
    -- Cooperate or stand down, as buildIndicator and ensureTab do with their globals:
    -- a root we cannot find again is one nothing could ever hide.
    if _G[PANEL_NAME] ~= frame then
        if frame and frame.Hide then pcall(frame.Hide, frame) end
        return
    end
    -- The legacy AuctionFrame's content well, flush with Blizzard's own 758-wide panes
    -- (right inset -74): 736 x 332. The suite pins the arithmetic against Blizzard's
    -- geometry; the look in game is the owner's in-client check.
    if frame.SetPoint then
        frame:SetPoint("TOPLEFT", af, "TOPLEFT", 22, -75)
        frame:SetPoint("BOTTOMRIGHT", af, "BOTTOMRIGHT", -74, 40)
    end
    if frame.Hide then frame:Hide() end

    -- ── The status view's own surface ───────────────────────────────────────
    -- The ground under the whole view: the one the dock's well wears (UI.DockGround),
    -- so the view looks the same standing alone as carried, else the kit's flat panel.
    -- FULL-BLEED, no padding of its own: every cell keeps PANEL_INSET from its edge.
    -- Created BEFORE the dock's reserved region, so the dock draws over it (same parent,
    -- same level: creation order).
    local status = nil
    local shell = toolkit()
    local span = {
        { "TOPLEFT", frame, "TOPLEFT", 0, 0 },
        { "BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, 0 },
    }
    if shell and type(shell.DockGround) == "function" then
        local built, made = pcall(shell.DockGround, frame, { foot = true, point = span })
        if built and type(made) == "table" then status = made end
    end
    if status == nil and shell and type(shell.Panel) == "function" then
        local built, made = pcall(shell.Panel, frame, {
            bg = "bg.panel", border = "line.hard", point = span,
        })
        if built and type(made) == "table" then status = made end
    end
    -- Without a catalog the cells anchor to the panel; `host` is the one place that
    -- difference is expressed.
    local host = status or frame
    frame.status = status
    -- Whether the sub-tab can take this view down, answered by the BUILD (`carry` is
    -- false where regions refuse a new parent): a view the tab cannot hide is never
    -- docked (ensureStatusDocked).
    statusHosted = status ~= nil
    statusDocked = false
    -- The left column's hanging indent, where the state badge and the check box stand
    -- in front of its words: the body and the band start on one x behind them, as the
    -- dock's Scan tab hangs its rows under the state title.
    local indent = (status and shell and type(shell.Badge) == "function")
        and BODY_INDENT or 0
    local bandWidth = COLUMN_WIDTH - indent

    if frame.CreateFontString then
        -- THE TITLE, IN BLIZZARD'S OWN TITLE BAND: the frame's top, centred, in
        -- Blizzard's 12-px face, where the hidden Blizzard panes put theirs. Parented to
        -- the panel so it hides with it, anchored to the auction frame. Bounded to
        -- TITLE_WIDTH and truncated, never wrapped (a translation must not paint over
        -- the scan indicator, and a second row would land in Blizzard's pane content).
        -- The one cell the status view does not carry: it sits above the well.
        local title = cell(frame, {
            font = "head", color = "accent", layer = "ARTWORK",
            justify = "CENTER", width = TITLE_WIDTH, wrap = false,
            point = { "TOP", af, "TOP", 0, -18 },
        }, "GameFontNormal")
        -- Set once: buildPanel runs at the first auction-house visit, after the
        -- locale has loaded.
        if title and title.SetText then title:SetText(label("AH_TAB_TITLE", "BootyBayBroker")) end
        -- Carried into a band of its own, a transparent frame over the title's box, so
        -- the title is inside its parent for every layout check; it is still created
        -- by the panel, where both price fences walk it.
        local band = CreateFrame("Frame", nil, frame)
        if band and band.SetPoint then
            band:SetPoint("TOP", af, "TOP", 0, -18)
            if band.SetSize then band:SetSize(TITLE_WIDTH, BUTTON_HEIGHT) end
            carry(title, band)
        end
        frame.titleBand = band
        frame.title = title

        -- TWO COLUMNS, split by QUESTION and each headed: the left is what this addon
        -- does at this auction house, the right what it holds for the account, parted
        -- by the gutter's space alone. The headings take the dock's section-head step
        -- (the Scan tab's), in the heading ink; the panel's title is in Blizzard's
        -- header band.
        local holdingsX = PANEL_INSET + COLUMN_WIDTH + COLUMN_GUTTER
        local holdingsWidth = PANEL_WIDTH - holdingsX - PANEL_INSET
        local headHouse = cell(frame, {
            font = "head", color = "text.head", layer = "ARTWORK",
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
            font = "head", color = "text.head", layer = "ARTWORK",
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

        -- FOLDING up to BODY_MAX_LINES rows, with the band following it (`placeBand`),
        -- on the hanging indent: the badge and the verdict's first line are the view's
        -- state row, the dock's mark and title.
        local body = cell(frame, {
            font = "body", color = "text.hi", layer = "ARTWORK",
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
        -- Both caps and the stack's quantities, for fitBodyToBand and `placeBand`,
        -- which run above the constants' definitions.
        frame._bodyCap, frame._bodyOpenCap = BODY_MAX_LINES, BODY_OPEN_MAX_LINES
        frame._column = {
            inset = PANEL_INSET, bandInset = PANEL_INSET + indent, bodyTop = BODY_TOP,
            lineBox = LINE_BOX, idleLines = IDLE_MAX_LINES,
            autoscanGap = AUTOSCAN_GAP, autoscanRow = AUTOSCAN_ROW,
            bandGap = BAND_GAP, bandFloor = BAND_FLOOR,
        }

        local holdings = cell(frame, {
            font = "body", color = "text.hi", layer = "ARTWORK",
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

        -- THE SIGN-OFF on the button row, right-aligned and dim, bounded to the room
        -- the two buttons leave; past it the line truncates.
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
    -- Under the body, one gap below what it measured (`placeBand`), above the buttons,
    -- in reserved space: it moves only when the body's height does, never mid-sweep.
    -- Placed at its floor until the first body render measures it.
    local progress = CreateFrame("Frame", nil, host)
    if progress then
        if progress.SetPoint then
            progress:SetPoint("TOPLEFT", host, "TOPLEFT", PANEL_INSET + indent, -BAND_FLOOR)
        end
        -- The band matches the body's column: the line in it is a sentence about the
        -- same subject and wrapping the two differently would read as two columns.
        if progress.SetSize then progress:SetSize(bandWidth, BAND_HEIGHT) end
        if progress.Hide then progress:Hide() end

        if progress.CreateFontString then
            -- Created on the section, where the fence walks it as
            -- `panel.progress.text`; the section is already carried.
            local text = cell(progress, {
                font = "body", color = "text.hi", layer = "ARTWORK",
                justify = "LEFT",
                point = { "TOPLEFT", progress, "TOPLEFT", 0, 0 },
                -- BOUNDED TO THE COLUMN (a FontString with one anchor sizes to its
                -- text, and frames do not clip children), and TRUNCATED rather than
                -- wrapped: this row always has a neighbour beneath it (the bar while
                -- scanning, the hint once settled). The outcome copy is held under the
                -- column's 71-glyph budget, but translations are bounded only here.
                width = bandWidth, wrap = false,
            }, "GameFontHighlightSmall")
            progress.text = text
        end

        -- THE KIT'S BAR where there is a kit, the one the dock's Scan tab draws, driven
        -- by its pair (`SetProgress`, see fillBar), a text line below the band's top.
        local bar = nil
        if shell and type(shell.ProgressBar) == "function" then
            local okKit, made = pcall(shell.ProgressBar, progress, {
                width = bandWidth, height = BAR_HEIGHT,
                point = { "TOPLEFT", progress, "TOPLEFT", 0, -(LINE_BOX + 4) },
            })
            if okKit and type(made) == "table" and type(made.SetProgress) == "function" then
                bar = made
                if bar.Hide then bar:Hide() end
            end
        end
        -- Without the kit, the client's own StatusBar in Blizzard's art. CreateFrame
        -- raises on an unknown frame type, so it is pcall'd and probed for the two
        -- methods that drive it; a bar we cannot drive is worse than none.
        local okBar = bar ~= nil
        if not bar then okBar, bar = pcall(_G.CreateFrame, "StatusBar", nil, progress) end
        if not (okBar and type(bar) == "table"
            and (type(bar.SetProgress) == "function"
                or (type(bar.SetMinMaxValues) == "function"
                    and type(bar.SetValue) == "function"))) then
            bar = nil
        end
        if bar and type(bar.SetProgress) ~= "function" then
            -- A whole text line below the band's top, clear of the descenders above.
            if bar.SetPoint then
                bar:SetPoint("TOPLEFT", progress, "TOPLEFT", 0, -(LINE_BOX + 4))
            end
            if bar.SetSize then bar:SetSize(bandWidth, BAR_HEIGHT) end
            if bar.SetStatusBarTexture then
                bar:SetStatusBarTexture("Interface\\TargetingFrame\\UI-StatusBar")
            end
            -- The same gold the percentage is written in: one accent, used twice.
            if bar.SetStatusBarColor then bar:SetStatusBarColor(1, 0.82, 0) end
            -- A fraction, so a total that moves mid-sweep needs no re-scale.
            bar:SetMinMaxValues(0, 1)
            bar:SetValue(0)
            if bar.Hide then bar:Hide() end
            if bar.CreateTexture then
                -- ON THE BAR, not the section: the bar's Hide must take its track off
                -- screen with it, or a hidden bar would leave a stalled-looking rail.
                local track = bar:CreateTexture(nil, "BACKGROUND")
                -- SetColorTexture only (the pre-8.0 SetTexture colour spelling is
                -- deprecated); an unpainted track is cosmetic.
                if track and track.SetAllPoints and track.SetColorTexture then
                    track:SetAllPoints(bar)
                    track:SetColorTexture(0, 0, 0, 0.45)
                end
                -- The handle for the off-client structural pin: parenting IS the hide.
                bar.track = track
            end
        end
        progress.bar = bar
    end
    frame.progress = progress

    -- The band's other two lines, the PANEL's rather than the section's: they say what
    -- the panel says when there is no sweep, so they cannot go down with the section.
    -- The idle sentence sits on the progress line's row and the hint on the bar's.
    --
    -- Both are BOUNDED TO THE COLUMN and WRAP (the shut-lane sentence runs past the
    -- 71-glyph budget, and truncating would cut off the fix); the reserved panel below
    -- takes the fold. The idle row has the hint beneath it, so the sentences that show
    -- beside a hint are held to one row; the long shut-lane ones render only with the
    -- hint down (both gated on scanLaneShut()).
    if frame.CreateFontString and progress then
        -- More rows than the catalog's default two (IDLE_MAX_LINES): the policy
        -- sentence takes three translated. It renders only with the hint down, so the
        -- fold has the reserved panel to itself.
        local idle = cell(frame, {
            font = "body", color = "text.hi", layer = "ARTWORK",
            justify = "LEFT", width = bandWidth, wrap = true, maxLines = IDLE_MAX_LINES,
            point = { "TOPLEFT", progress, "TOPLEFT", 0, 0 },
        }, "GameFontHighlightSmall")
        if idle then
            if idle.Hide then idle:Hide() end
            if not carry(idle, status) then statusHosted = false end
        end
        frame.idle = idle

        -- Dimmed: a pointer to a next action, never the state itself. One row under the
        -- idle line, so the band's other rows are its own: a window note appended to a
        -- translated hint takes three of them.
        local hint = cell(frame, {
            font = "body", color = "text.low", layer = "ARTWORK",
            justify = "LEFT", width = bandWidth, wrap = true, maxLines = IDLE_MAX_LINES - 1,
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
        -- FIRST, at the panel's left edge, under the band that describes the scan;
        -- created before Sync now so Sync can anchor to it.
        if scan.SetPoint then
            scan:SetPoint("BOTTOMLEFT", host, "BOTTOMLEFT", PANEL_INSET, PANEL_INSET)
        end
        if scan.SetScript then
            scan:SetScript("OnClick", function()
                -- The kit sounds no press whose click it does not bind.
                if type(scan.Sound) == "function" then pcall(scan.Sound, scan) end
                -- Re-read at the click: a crawl's pages move the band only on its tick.
                local live = scanProgress()
                if pauseShown(live) then
                    -- The player's pause, for this visit only (PauseScanForVisit).
                    if live.pausable then pcall(BBB.PauseScanForVisit, BBB) end
                elseif BBB.StartScan then
                    -- The manual boost, as /bbb scan issues it (it prints its own
                    -- progress and refusal). Deliberately NOT gated on a readable
                    -- scanner preference, unlike the slash arm: this button is the
                    -- escape hatch an install with an unreadable preference has left.
                    -- Pinned both ways.
                    pcall(BBB.StartScan, BBB, true)
                end
                local p = scanProgress()
                local share = sharePercent(p)
                -- Forced: the player just acted, so a refusal shows now.
                pcall(refreshPanel, p, share, true)
                -- A manual start has no event of ours behind it: arm the chain here.
                pcall(refreshIndicator, p, share)
                scheduleRefresh(p)
            end)
        end
        -- A disabled button fires OnEnter only when asked to, and a greyed button is
        -- when the player most wants its reason.
        if scan.SetMotionScriptsWhileDisabled then
            pcall(scan.SetMotionScriptsWhileDisabled, scan, true)
        end
        -- No page-counting copy (the scanner prefers the getAll download) and no
        -- retention promise (a getAll is abandoned whole when the window closes); "from
        -- the top down" because SCAN_MAX_ROWS and the batch cap can stop short. As
        -- Pause scan, what the pause costs and how the scan comes back.
        attachTooltip(scan, function()
            if pauseShown(scanProgress()) then
                return label("AH_TAB_PAUSE", "Pause scan"), nil,
                    label("AH_TAB_PAUSE_TIP", "Stops the market scan for this visit so"
                        .. " your own searches can run. Press Scan now to carry on.")
            end
            return caption, nil, label("AH_TAB_SCAN_TIP",
                "Reads this auction house's listings from the top down. Leave the"
                .. " window open and let it work: closing the auction house cuts the"
                .. " scan short.")
        end, nil, nil, function()
                -- The states refreshPanel greys this button for, in its order, in the
                -- scanner's own words (its refusal goes to chat, behind the window).
                local p = scanProgress()
                if p.pausing and pauseShown(p) then
                    return label("AH_TAB_PAUSE_PENDING",
                        "Pausing once the page in hand is read.")
                end
                if pauseShown(p) then return nil end
                if p.running then
                    return label("AH_TAB_SCAN_TIP_BUSY", "A scan is already running.")
                end
                if scanLaneShut() then return scanStatusText() end
                if neutralHouse() then return neutralText() end
                return nil
            end)
    end
    frame.scanButton = scan

    -- SAVE, not sync, where nothing of a sweep syncs (keptLocally: the reload keeps it);
    -- chosen once for the session. The kit's secondary press.
    local saving = keptLocally()
    local sync = bandPress(host, shell, PANEL_NAME .. "Sync", "secondary",
        saving and "AH_TAB_SAVE" or "AH_TAB_SYNC", saving and "Save now" or "Sync now")
    if sync then
        sync._bbbSaving = saving
        local caption = saving and label("AH_TAB_SAVE", "Save now")
            or label("AH_TAB_SYNC", "Sync now")
        -- SECOND, anchored to the first's own edge so either caption may grow; Scan now
        -- is the panel's verb and goes first (without the kit, order is the only signal).
        if sync.SetPoint then
            sync:SetPoint("BOTTOMLEFT", scan or host, scan and "BOTTOMRIGHT" or "BOTTOMLEFT",
                scan and BUTTON_GUTTER or (PANEL_INSET + BUTTON_MIN_WIDTH + BUTTON_GUTTER),
                scan and 0 or PANEL_INSET)
        end
        if sync.SetScript then
            sync:SetScript("OnClick", function()
        -- The click re-checks the fight: a lockdown with no edge heard greys this
        -- press only on the tick, and RequestSync's refusal would go to chat behind
        -- this window.
                if syncBlocked() then
                    local p = scanProgress()
                    pcall(refreshPanel, p, sharePercent(p), true)
                    return
                end
                if type(sync.Sound) == "function" then pcall(sync.Sound, sync) end
                -- The live-slot lane first (LiveSlots.lua): a sync press is one of its
                -- triggers, and the reload below never returns.
                if BBB.ConsumeLiveSlot then pcall(BBB.ConsumeLiveSlot, BBB, "sync") end
                if BBB.RequestSync then pcall(BBB.RequestSync, BBB) end
            end)
        end
        -- A disabled button fires no OnEnter unless asked to, and a greyed Sync now
        -- has its reason to give.
        if sync.SetMotionScriptsWhileDisabled then
            pcall(sync.SetMotionScriptsWhileDisabled, sync, true)
        end
        -- Names the SAVE first and the reload as what it costs.
        attachTooltip(sync, caption, "AH_TAB_SYNC_TIP",
            "Saves your collected data by reloading your interface.", function()
                -- THE REFUSAL FIRST: RequestSync tests combat before anything else.
                -- The chat refusal's own words with its full stop, under its own key
                -- (a sentence explaining an unpressed button, translated apart from
                -- CMD_SYNC_COMBAT; the enUS values stay byte-identical).
                if syncBlocked() then
                    return label("AH_TAB_SYNC_TIP_COMBAT", "Not while you're in combat.")
                end
                -- RequestSync deliberately does not refuse mid-sweep (the player's save
                -- outranks a partial one, and a crawl's unbanked rows are lost to a
                -- reload), so the hover says so.
                if scanProgress().running then
                    return label("AH_TAB_SYNC_TIP_RUNNING",
                        "A scan is running. Reloading now ends it.")
                end
                -- A strip pass still drawing (ScreenExport.lua): RequestSync's first
                -- press only says so, so the press stays offered and the hover warns.
                if type(BBB.ScreenExportSending) ~= "function" then return nil end
                local okPass, pass = pcall(BBB.ScreenExportSending, BBB)
                if not okPass or type(pass) ~= "table" then return nil end
                return BBB.FormatLabel("AH_TAB_SYNC_TIP_SENDING",
                    "Sending this scan from the game window, about %d s left. Reloading now"
                        .. " cuts it short; press twice to reload anyway.",
                    tonumber(pass.secondsLeft) or 1)
            end)
    end
    frame.syncButton = sync

    -- ── The footer rule and the state badge ─────────────────────────────────
    -- A line above the button row and the state pill: no string of the panel's and no
    -- digit. The columns are parted by the gutter's space, never a line. The rule gets
    -- a HOST frame and is pinned through its middle at both ends, so the host decides
    -- where it lands. One physical pixel thick through the theme's hairline where it
    -- has one, else the catalog's divider. Skipped whole without a catalog (decoration
    -- only).
    local theme = shell and type(shell.Theme) == "table" and shell.Theme or nil
    local hairline = theme and type(theme.hairline) == "function" and theme.hairline or nil
    local function rule(strip)
        if hairline ~= nil then
            local drawn, line = pcall(hairline, strip, {
                layer = "OVERLAY", token = "line.soft", axis = "h",
                points = { { "LEFT" }, { "RIGHT" } },
            })
            if drawn and type(line) == "table" then return line end
        end
        if type(shell.Divider) ~= "function" then return nil end
        local drawn, line = pcall(shell.Divider, strip,
            { orientation = "H", color = "line.soft" })
        if drawn and type(line) == "table" then return line end
        return nil
    end
    if status and shell and type(shell.Frame) == "function"
        and (hairline ~= nil or type(shell.Divider) == "function") then
        -- A two-pixel strip whose CENTRE is the rule: a horizontal divider lands on
        -- its host's vertical middle.
        local footer = nil
        local madeFooter, footerFrame = pcall(shell.Frame, status, {
            height = 2,
            point = {
                { "BOTTOMLEFT", status, "BOTTOMLEFT", PANEL_INSET, FOOTER_RULE_Y },
                { "BOTTOMRIGHT", status, "BOTTOMRIGHT", -PANEL_INSET, FOOTER_RULE_Y },
            },
        })
        if madeFooter and type(footerFrame) == "table" then footer = footerFrame end
        if footer then footer.rule = rule(footer) end
        frame.statusFooter = footer
    end

    -- The state pill, IN FRONT OF THE VERDICT it mirrors, in the body's hanging
    -- indent. Glyph and hue only (refreshBadge), set by the body's own refresh rather
    -- than at build, so it is never a snapshot of a consent table.
    if status and shell and type(shell.Badge) == "function" then
        local built, badge = pcall(shell.Badge, status, {
            width = BADGE_BOX, height = LINE_BOX + 2,
            point = { "TOPLEFT", status, "TOPLEFT", PANEL_INSET, -badgeTop(shell) },
        })
        if built and type(badge) == "table" then frame.stateBadge = badge end
    end

    -- THE AUTOMATIC-SCAN SWITCH AS A CONTROL where `/bbb autoscan` exists: a check row
    -- bound to the command's own arm (`setAutoscan`), hung under the body by
    -- `placeBand` and built on the status view so the sub-tab takes it down too.
    if status and shell and type(shell.CheckBox) == "function" then
        local built, box = pcall(shell.CheckBox, status, {
            -- In the badge's own column (both UI.CHECK_BOX_SIZE wide), so its words
            -- start on the body's x.
            row = true, width = COLUMN_WIDTH, font = "body", text = autoscanWords,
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

    -- THE RESERVED DOCK REGION, the only thing this file gives the in-game shell: an
    -- unnamed, transparent child spanning the well that draws nothing. UI/AHDock.lua
    -- parents its tab bar and surfaces into it; `frame.dock` is the handle the panel's
    -- price fence follows into everything the dock renders.
    local region = CreateFrame("Frame", nil, frame)
    if region then
        if region.SetPoint then
            region:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, 0)
            region:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, 0)
        end
        -- The dock's ground takes its own clicks (in-game UI design section 3.14), so a
        -- press between a surface's controls does not fall through to the auction frame.
        -- Only where the status view built: otherwise the panel's buttons are this
        -- region's siblings at the same level, and it would sit over them.
        if status and region.EnableMouse then pcall(region.EnableMouse, region, true) end
    end
    frame.dock = region

    panel = frame
end

-- The panel's reserved dock region, or nil where the panel did not build (Retail and
-- WoW Forever never load this file; elsewhere before the first visit). The file's one
-- contract with UI/AHDock.lua.
function BBB:AuctionPanelDock()
    if type(panel) ~= "table" then return nil end
    return panel.dock
end

-- ── The always-visible scan indicator ───────────────────────────────────────
-- Our frame in Blizzard's window (Blizzard_AuctionUI.xml, identical on every Classic
-- flavor): AuctionFrame is 832 x 447; each pane's title sits at its TOP, y=-18,
-- centred on x=379; BrowseSearchButton spans x 703..783, y -39..-61. The line is
-- right-aligned to x=690 (TOPRIGHT -142), in the free band between the pane title and
-- the search button's column, so it never reads as that button's caption. Anchored to
-- AuctionFrameCloseButton where the client has one ((-113, -10) reproduces (690, -18)),
-- so a frame of another size self-corrects. The suite pins the clearances as
-- relationships; pixel placement is the owner's in-client check.
local function buildIndicator(af)
    if indicator or indicatorAttempted then return end
    if type(_G.CreateFrame) ~= "function" then return end
    local ok, frame = pcall(_G.CreateFrame, "Frame", INDICATOR_NAME, af)
    if not ok or type(frame) ~= "table" then return end
    -- Latched once a frame exists, before anything that could raise: `indicator` is
    -- set only on success, and without this a raising placement would publish our
    -- global over a fresh undestroyable frame every visit.
    indicatorAttempted = true
    -- Published under our name or not at all, and hidden before standing down: frames
    -- are born shown, and this one is already parented to Blizzard's window.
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
    -- Above whichever pane is up: sibling draw order at equal levels is not reliable.
    if frame.SetFrameLevel and af.GetFrameLevel then
        local base = tonumber(af:GetFrameLevel())
        if base then pcall(frame.SetFrameLevel, frame, base + 10) end
    end
    if frame.CreateFontString then
        local text = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        if text then
            -- BOTH sides of the box: a FontString with one anchor sizes to its content
            -- and frames do not clip children, so only this bounds a translated line
            -- (and makes SetJustifyH right-align it).
            if text.SetPoint then
                text:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, 0)
                text:SetPoint("TOPRIGHT", frame, "TOPRIGHT", 0, 0)
            end
            if text.SetJustifyH then text:SetJustifyH("RIGHT") end
            -- One line, truncated: a second would paint over the header art.
            if text.SetWordWrap then pcall(text.SetWordWrap, text, false) end
        end
        frame.text = text
    end
    if frame.Hide then frame:Hide() end
    indicator = frame
end

-- Blizzard's post-hook: our arm shows the panel, every other tab's arm hides it.
-- hooksecurefunc rather than a SetScript on our button, so Blizzard keeps
-- PanelTemplates_SetTab, the click sound and its own panes.
local function onTabClicked(clicked)
    if not (panel and tabIndex) then return end
    if type(clicked) ~= "table" or type(clicked.GetID) ~= "function" then return end
    if clicked:GetID() ~= tabIndex then
        panel:Hide()
        return
    end
    -- BEFORE the Show, so the view is already under the sub-tab that carries it;
    -- refreshPanel asks again for a dock that mounted later.
    pcall(ensureStatusDocked)
    panel:Show()
    -- Blizzard's index-4 fall-through never calls SetAuctionsTabShowing(false), so the
    -- client would keep pumping owner-list traffic behind our panel.
    if type(_G.SetAuctionsTabShowing) == "function" then
        pcall(_G.SetAuctionsTabShowing, false)
    end
    local p = scanProgress()
    -- pcall: a raise here would skip scheduleRefresh and freeze both surfaces for the
    -- visit.
    local share = sharePercent(p)
    -- FORCED: the panel just came up, so nothing on it may be a cadence behind.
    pcall(refreshPanel, p, share, true)
    pcall(refreshIndicator, p, share)
    scheduleRefresh(p)
end

-- The hook's body runs under a pcall (a raise must not reach Blizzard's
-- AuctionFrameTab_OnClick frame) and a raise is NAMED once per session with
-- `CMD_FAULT_LISTENER` under `BBB._eventListenerFaults`, the budget Collectors.lua's
-- DispatchEvent uses.
local TAB_CLICK_HOOK = "AuctionFrameTab_OnClick"
local TAB_CLICK_HANDLER = "onTabClicked"
-- The budget for a session whose Collectors.lua never published its own.
local tabClickFaults = {}

local function reportTabClickFault(err)
    local faults = type(BBB._eventListenerFaults) == "table" and BBB._eventListenerFaults
        or tabClickFaults
    local key = TAB_CLICK_HOOK .. "/" .. TAB_CLICK_HANDLER
    if type(BBB.NoteFault) == "function" then BBB.NoteFault("event", err, key) end
    if faults[key] then return end
    faults[key] = true
    if type(BBB.Print) ~= "function" or type(BBB.FormatLabel) ~= "function" then return end
    -- pcall'd too: a report that raised would undo the containment.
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

-- The x offset our tab takes off the previous tab's right edge, read off the two tabs
-- before ours (as UI/AHDock.lua's `tabRowGap` reads the modern row). Blizzard's own
-- legacy tabs overlap by 15; a reading wider than a tab is refused, so -15 stands.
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
    -- The scanner's predicate: a modern-house realm has no AuctionFrame and gets no
    -- tab. Never attach to the modern AuctionHouseFrame (taint-sensitive).
    if not grants(BBB.IsAuctionHouseScannable, false) then return end

    -- The LOAD-ON-DEMAND check comes FIRST, for BOTH symbols (Blizzard_AuctionUI ships
    -- them together): checking capability first would mistake an unloaded auction UI
    -- for a client that cannot carry a tab, and never arm the retry. UIParent loads it
    -- from this same AUCTION_HOUSE_SHOW; retry once on a zero-delay timer rather than
    -- assume dispatch order.
    local af = auctionFrame()
    if not af or type(_G.AuctionFrameTab_OnClick) ~= "function" then
        if deferred or retryScheduled then return end
        -- Through BBB.ClientAfter, as scheduleRefresh. The flag is set only once the
        -- arm returned true: a refused arm must not latch away the session's one retry.
        local armed = BBB.ClientAfter(0, function()
            retryScheduled = false
            pcall(ensureTab, true)
            -- A sweep started before this retry ran: bring the new surfaces current.
            local p = scanProgress()
            pcall(refreshIndicator, p, sharePercent(p))
            -- A bare timer body's last statement gets a pcall too.
            pcall(scheduleRefresh)
        end)
        if armed then retryScheduled = true end
        return
    end

    -- THE INDICATOR FIRST, outside every branch below: it needs no tab machinery, so a
    -- client or addon that blocks the tab must not cost it. PROTECTED like buildPanel:
    -- its bare calls on Blizzard frames (a SetPoint on AuctionFrameCloseButton) could
    -- otherwise unwind out of ensureTab and cost the tab, panel and indicator together.
    if not pcall(buildIndicator, af) then
        -- And take whatever came up under OUR name back off screen.
        local orphan = _G[INDICATOR_NAME]
        if type(orphan) == "table" and orphan.Hide then pcall(orphan.Hide, orphan) end
    end

    -- A client missing CreateFrame, the PanelTemplates family or hooksecurefunc gets
    -- no tab at all: a fourth tab with no post-hook would swallow the click.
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
    -- PanelTemplates resolves tabs BY GLOBAL NAME, so a button not published under it
    -- would make Blizzard's next tab click index a nil: stand down, hidden first like
    -- the sibling stand-down paths.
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
    -- HookScript inside attachTooltip, since AuctionTabTemplate is Blizzard's.
    attachTooltip(button, caption, "AH_TAB_TAB_TIP",
        "This addon's collection status and auction scan controls")

    -- THE PANEL BEFORE THE COUNT: a raise inside buildPanel must not leave a published,
    -- counted, enabled tab with no panel and no hook, because Blizzard's index-4
    -- fall-through then BLANKS the auction house.
    if not pcall(buildPanel, af) or not panel then
        -- Take the button off screen; its global stays SET, so the cooperation check
        -- bounds the session to one leaked frame.
        if button.Hide then pcall(button.Hide, button) end
        -- And whatever came up under the PANEL's name before the raise.
        local orphan = _G[PANEL_NAME]
        if type(orphan) == "table" and orphan.Hide then pcall(orphan.Hide, orphan) end
        return
    end

    if not clickHookInstalled then
        -- The hook BEFORE the count, both pcall'd: `runTabClick` contains a click's
        -- raise (a cross-addon boundary), and this pcall contains hooksecurefunc
        -- refusing the install, which would otherwise leave a click-live fourth tab with
        -- no hook and a blanked auction house for the session.
        local hooked = pcall(_G.hooksecurefunc, "AuctionFrameTab_OnClick", runTabClick)
        if not hooked then
            -- The panel-failure stand-down, verbatim.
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
    -- One art pass now (PanelTemplates_UpdateTabs): EnableTab and SetNumTabs touch no
    -- art, so until the next tab click our button would wear the template's default.
    if type(_G.PanelTemplates_UpdateTabs) == "function" then
        pcall(_G.PanelTemplates_UpdateTabs, af)
    end

    -- PUBLISHED LAST: `tabButton` is the "we have a working tab" flag ensureTab and
    -- onTabClicked key off.
    tabButton, tabIndex = button, index
end

function BBB:OnAuctionTabShow()
    ensureTab(false)
    -- The scanner handles this event first, so a sweep it started this visit is
    -- already running: render it and arm the chain now.
    local p = scanProgress()
    pcall(refreshIndicator, p, sharePercent(p))
    scheduleRefresh(p)
end

-- The scanner's one-way notification, so a sweep started outside this visit's
-- AUCTION_HOUSE_SHOW and our own button (an automatic-start retry, a typed /bbb scan)
-- still lights the indicator. ScanStore.lua and ReplicateScan.lua call it pcall'd if it
-- exists.
function BBB:OnScanStateChanged()
    local p = scanProgress()
    local share = sharePercent(p)
    pcall(refreshIndicator, p, share)
    -- The panel's Scan-now button and its progress band change with the same event,
    -- so a panel that is up is brought current rather than left a tick behind.
    if panelIsShown() then pcall(refreshPanel, p, share, true) end
    scheduleRefresh(p)
end

-- The fight's two edges grey and hand back the band's presses on the frame they fire.
-- The edge is recorded before the repaint reads it, and only a panel on screen is
-- repainted (every way onto it repaints it); no tick is armed here. Before the first
-- build there is nothing to grey, and the lockdown answers by the time one is built.
function BBB:OnAuctionTabCombat(event)
    if not panel then return end
    panel._fighting = event == "PLAYER_REGEN_DISABLED"
    if not panelIsShown() then return end
    local p = scanProgress()
    pcall(refreshPanel, p, sharePercent(p))
end

function BBB:InitAuctionTab()
    -- Through the Collectors fan-out, never a bare RegisterEvent (AceEvent keeps one
    -- callback per event). Priority 20, behind the scanner and OwnedAuctions (10), so
    -- building a frame never delays the scanner's first query of the visit.
    self:AddEventListener("AUCTION_HOUSE_SHOW", "OnAuctionTabShow", 20)
    -- Each edge in its own pcall: a client that does not publish one keeps the other.
    pcall(self.AddEventListener, self, "PLAYER_REGEN_DISABLED", "OnAuctionTabCombat")
    pcall(self.AddEventListener, self, "PLAYER_REGEN_ENABLED", "OnAuctionTabCombat")
end
