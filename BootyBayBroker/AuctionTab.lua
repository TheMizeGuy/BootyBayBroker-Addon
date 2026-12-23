-- The addon's own tab on the Classic auction house (Vanilla, TBC and Mists), and the scan indicator
-- in that window's header. It shows permissions, capability, identity and counts, and never reads a
-- price: no `GetPriceRow` and no price index. The shell mounts its surfaces into
-- `BBB:AuctionPanelDock`.

local _, BBB = ...

if BBB.IS_RETAIL then return end -- defence in depth; Retail has no legacy AH

-- Resolved per call: a caption captured at load would keep the English value. Text with a `%`
-- conversion goes through `BBB.FormatLabel`, which survives a translation with the wrong
-- placeholders.
local function label(key, fallback)
    local resolve = BBB.LocaleLabel
    if not resolve then return fallback end
    return resolve(key, fallback)
end

-- Without UI/Widgets.lua every helper falls back to the plain Blizzard look.
local function toolkit()
    local shell = BBB.UI
    if type(shell) ~= "table" then return nil end
    return shell
end

-- Built on the first visit that can carry them, then kept: the client cannot destroy a frame.
local tabButton = nil
local panel = nil
local indicator = nil
local tabIndex = nil
local clickHookInstalled = false
local indicatorAttempted = false
-- One deferred build retry per session: the auction house window loads on demand.
local retryScheduled = false
local refreshScheduled = false

-- ── Blizzard's legacy tab machinery ─────────────────────────────────────────
--
-- `AuctionFrameTab_OnClick` hides Blizzard's own panes and does nothing else for an index of 4,
-- which is where an added tab fits. `PanelTemplates_UpdateTabs` finds each tab by its global name
-- and indexes it unguarded, so publish the named button before raising `numTabs`.

local function auctionFrame()
    local af = _G.AuctionFrame
    if type(af) ~= "table" or type(af.GetName) ~= "function" then return nil end
    return af
end

-- This file registers no AUCTION_HOUSE_CLOSED, so this is its own end-of-visit read. Unknown counts
-- as open.
local function auctionHouseShown()
    local af = auctionFrame()
    if not (af and af.IsShown) then return true end
    local ok, shown = pcall(af.IsShown, af)
    if not ok then return true end
    return shown and true or false
end

-- Checked together, so a client that lacks one of them gets no half-built tab. Without
-- `hooksecurefunc` the panel could never be shown or hidden.
local function tabMachineryAvailable()
    return type(_G.CreateFrame) == "function"
        and type(_G.PanelTemplates_SetNumTabs) == "function"
        and type(_G.hooksecurefunc) == "function"
        and type(_G.AuctionFrameTab_OnClick) == "function"
end

-- ── Sweep progress ──────────────────────────────────────────────────────────

-- Shared: callers only read it.
local IDLE = { running = false }

-- Guarded because callers run in timer callbacks or inside Blizzard's click handler.
local function scanProgress()
    if not BBB.GetScanProgress then return IDLE end
    local ok, progress = pcall(BBB.GetScanProgress, BBB)
    if not ok or type(progress) ~= "table" then return IDLE end
    return progress
end

-- A whole, non-negative count up to `BBB.SCAN_SHARE_MAX_COUNT`, the ceiling `BBB:ScanSharePercent`
-- uses too; nil drops that segment.
local function renderableCount(v)
    v = tonumber(v)
    local cap = BBB.StoredBound(BBB.SCAN_SHARE_MAX_COUNT, 1e9)
    if not v or v ~= v or v < 0 or v > cap then return nil end
    return math.floor(v)
end

-- `BreakUpLargeNumbers` is not known to exist on every Classic client.
local function groupDigits(n)
    return BBB.GroupDigits(tostring(n))
end

-- These calls run as arguments to `setTextIfChanged`, so one raise would blank the whole panel. A
-- bad answer costs only its own line.
local function formatterAnswer(method, kind, ...)
    if type(method) ~= "function" then return nil end
    local ok, answer = pcall(method, BBB, ...)
    if not ok or type(answer) ~= kind then return nil end
    return answer
end

-- A predicate that raises grants nothing. `whenAbsent` is the answer where it does not exist.
local function grants(method, whenAbsent)
    if type(method) ~= "function" then return whenAbsent end
    local ok, allowed = pcall(method, BBB)
    if not ok then return false end
    return allowed and true or false
end

local function clientAnswer(method, kind)
    if type(method) ~= "function" then return nil end
    local ok, answer = pcall(method, BBB)
    if not ok or type(answer) ~= kind then return nil end
    return answer
end

-- The same call `/bbb status` makes, so the two percentages cannot disagree.
local function sharePercent(p)
    return formatterAnswer(BBB.ScanSharePercent, "number", p)
end

-- The sentence for the sweep that just ended, as `/bbb status` prints it, and its record; nil for
-- none.
local function outcomeText()
    if not (BBB.GetLastScanOutcome and BBB.ScanOutcomeText) then return nil end
    local ok, outcome = pcall(BBB.GetLastScanOutcome, BBB)
    if not ok then return nil end
    local rendered, text = pcall(BBB.ScanOutcomeText, BBB, outcome)
    if not rendered or type(text) ~= "string" then return nil end
    return text, outcome
end

-- Read the record's `stored`, never the sentence: a refused write gets a sentence too.
local function outcomeCaptured(outcome)
    return (type(outcome) == "table" and outcome.stored) and true or false
end

-- The client's query gate shuts after every query and reopens a moment later, so it is named only
-- after refusing for this long without a break.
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
    -- Early in a large house the percentage is a true 0% for a long time, which reads as broken, so
    -- say what this visit has read instead.
    local visit = renderableCount(p.visitSeen)
    if p.waiting == "download" then
        -- One segment and no count: this row is one line without wrap, and the header indicator
        -- shows the count.
        segments[#segments + 1] = label("AH_TAB_SCAN_DOWNLOAD",
            "asking for the whole listing at once")
        return wrapProgress(p, table.concat(segments, BBB.JoinSeparator()))
    end
    if p.sprinting then
        if pages and pages > 0 then
            segments[#segments + 1] = BBB.FormatLabel("AH_TAB_SCAN_PAGE", "page %d", pages)
        end
        if visit and visit > 0 then
            segments[#segments + 1] = visit == 1
                and BBB.FormatLabel("AH_TAB_SCAN_VISIT_ONE", "%s listing this visit",
                    groupDigits(visit))
                or BBB.FormatLabel("AH_TAB_SCAN_VISIT", "%s listings this visit",
                    groupDigits(visit))
        end
        if #segments > 0 then
            return wrapProgress(p, table.concat(segments, BBB.JoinSeparator()))
        end
    end
    if percent then
        local digits = ("%d%%"):format(percent)
        local painted = nil
        if type(BBB.PaletteText) == "function" then
            local ok, text = pcall(BBB.PaletteText, "token", "accent", "ffd100", digits)
            if ok and type(text) == "string" then painted = text end
        end
        segments[#segments + 1] = painted or ("|cffffd100" .. digits .. "|r")
    end
    -- The page number is the one proof of movement while the total is unreadable.
    if not percent and total ~= 0 and pages and pages > 0 then
        segments[#segments + 1] = BBB.FormatLabel("AH_TAB_SCAN_PAGE", "page %d", pages)
    end
    -- More seen than the total takes the "so far" words: "3,100 of 2,900" beside a percentage held
    -- at 100 contradicts itself.
    if seen and total and total > 0 and seen <= total then
        segments[#segments + 1] = total == 1
            and BBB.FormatLabel("AH_TAB_SCAN_OF_ONE", "%s of %s listing",
                groupDigits(seen), groupDigits(total))
            or BBB.FormatLabel("AH_TAB_SCAN_OF", "%s of %s listings",
                groupDigits(seen), groupDigits(total))
    elseif total == 0 and (seen or 0) == 0 then
        -- A total that was read as zero is an empty house. With rows seen, "so far" below applies.
        segments[#segments + 1] = label("AH_TAB_SCAN_EMPTY", "no listings to read")
    elseif seen and seen > 0 then
        segments[#segments + 1] = seen == 1
            and BBB.FormatLabel("AH_TAB_SCAN_SEEN_ONE", "%s listing so far",
                groupDigits(seen))
            or BBB.FormatLabel("AH_TAB_SCAN_SEEN", "%s listings so far",
                groupDigits(seen))
    end
    if #segments == 0 then
        -- Nothing readable yet: the most specific cause first. `reading` is a whole-listing
        -- download resolved row by row, whose counts come later.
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
    return wrapProgress(p, table.concat(segments, BBB.JoinSeparator()))
end

-- ── The bar's own fill ──────────────────────────────────────────────────────
--
-- The bar shows that the visit is moving: a little while the query is out, `BAR_ANSWERED` once the
-- house answers, then the rows read in the opening sprint, and after it the percentage the line
-- prints. It reads `visitSeen`, so a restart does not empty it.
local BAR_ASKED = 0.06
local BAR_ANSWERED = 0.20

local function barFill(p, percent)
    if not p.running then return nil end
    local seen = tonumber(p.seen) or 0
    local visit = tonumber(p.visitSeen) or 0
    local pages = tonumber(p.pages) or 0
    local total = tonumber(p.total)
    -- An empty auction house: the line says so in words, and the bar hides.
    if total == 0 and seen == 0 then return nil end
    if not (total or pages > 0 or visit > 0) then return BAR_ASKED end
    local share = 0
    if p.sprinting then
        -- The scanner's own figure. Without it the fill stays at `BAR_ANSWERED`.
        local allowance = tonumber(p.sprintRows) or 0
        if allowance > 0 then share = visit / allowance end
    else
        -- The line's own share, so the bar and the text show one number.
        local known = tonumber(percent)
        if known ~= nil and known == known then
            share = known / 100
            if share < 0 then share = 0 end
            if share > 1 then share = 1 end
            return math.floor(share * 1000 + 0.5) / 1000
        end
    end
    -- `share ~= share` catches NaN.
    if share ~= share or share < 0 then share = 0 end
    if share > 1 then share = 1 end
    return math.floor((BAR_ANSWERED + (1 - BAR_ANSWERED) * share) * 1000 + 0.5) / 1000
end

-- Names the addon, because this line sits in Blizzard's window. A scan that stepped aside reads
-- "paused" and names no cause: the scanner cannot tell whose search it was.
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
    -- Show a count while the percentage would still be a useless 0%.
    if p.sprinting or p.waiting == "download" then
        local visit = renderableCount(p.visitSeen)
        if visit and visit > 0 then
            return BBB.FormatLabel("AH_TAB_SCAN_SHORT_COUNT",
                "bbb scan: |cffffd100%s|r", groupDigits(visit))
        end
    end
    return label("AH_TAB_SCAN_BUSY", "bbb scanning...")
end

-- The text last set on each region, weak-keyed so nothing is written onto a Blizzard region.
local lastRendered = setmetatable({}, { __mode = "k" })

-- Write before remembering: if `SetText` raises, a remembered string would freeze the region on its
-- old text.
local function setTextIfChanged(region, text)
    text = text or ""
    if lastRendered[region] == text then return end
    region:SetText(text)
    lastRendered[region] = text
end

-- ── Panel content ───────────────────────────────────────────────────────────

-- The automatic scan's setting, or nil where it cannot be read.
local function scannerEnabled()
    if type(BBB.AutoscanEnabled) ~= "function" then return nil end
    local ok, enabled = pcall(BBB.AutoscanEnabled, BBB)
    if not ok or enabled == nil then return nil end
    return enabled == true
end

-- Core's text opens in lower case, and here it stands on a line of its own.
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

-- Guard the call, not just its result: AceDB raises while `self.db.global` is evaluated if a saved
-- section is a scalar.
local function globalSection(name)
    if not BBB.GlobalTable then return nil end
    local ok, section = pcall(BBB.GlobalTable, BBB, name)
    if ok and type(section) == "table" then return section end
    return nil
end

local function myCharacter()
    local chars = globalSection("characters")
    if not chars then return nil end
    local key = BBB.GetCharacterKey and BBB:GetCharacterKey()
    return key and type(chars[key]) == "table" and chars[key] or nil
end

-- Counts only: the rows hold the player's buyout and bid, which this panel never shows.
local function ownedAuctionLine(me)
    local ledger = me and me.auctions
    if type(ledger) ~= "table" or type(ledger.entries) ~= "table" then return nil end
    local held = formatterAnswer(BBB.AuctionCompletenessText, "string", ledger)
    if held then
        return BBB.FormatLabel and BBB.FormatLabel("AH_TAB_AUCTIONS_HELD", "Your auctions: %s", held)
            or nil
    end
    local stored = #ledger.entries
    return BBB.FormatLabel and BBB.FormatLabel("AH_TAB_AUCTIONS", "Your auctions: %d stored", stored)
        or nil
end

local function blackMarketLine()
    if not BBB.InitBlackMarket then return nil end
    local bmah = globalSection("bmah")
    if not bmah then return nil end
    local n = 0
    for _ in pairs(bmah) do n = n + 1 end
    if n == 0 then return nil end
    if not BBB.FormatLabel then return nil end
    return n == 1 and BBB.FormatLabel("AH_TAB_BMAH_ONE", "Black Market: %d market", n)
        or BBB.FormatLabel("AH_TAB_BMAH", "Black Market: %d markets", n)
end

-- The desktop app writes this value into AppData.lua, so it is untrusted and goes through
-- `BBB.SafeEcho`. Never show `lastSync` here: it is price freshness, and it survives a rewrite that
-- brings no prices.
local function appVersionLine()
    local info = BBB.appInfo
    if type(info) ~= "table" then return nil end
    local version = info.appVersion
    if type(version) ~= "string" or version == "" then return nil end
    -- Fail closed: without the sanitizer an untrusted string must not reach our frame.
    if type(BBB.SafeEcho) ~= "function" then return nil end
    version = BBB.SafeEcho(version)
    if version == "" then return nil end
    return BBB.FormatLabel("AH_TAB_APP_VERSION", "desktop app v%s", version)
end

-- A fresh install: none of the three permissions is granted.
local function nothingConsented()
    if not (BBB.MarketCollectionConsented and BBB.CharacterCollectionAllowed
        and BBB.LocalGoldCaptureAllowed) then
        return false
    end
    return not (grants(BBB.MarketCollectionConsented, false)
        or grants(BBB.CharacterCollectionAllowed, false)
        or grants(BBB.LocalGoldCaptureAllowed, false))
end

-- The scanner's own refusals in its own order, so the button never offers a scan `StartScan` would
-- refuse. The automatic scan's switch is left out: a manual scan still runs with it off.
local function scanLaneShut()
    if not grants(BBB.IsAuctionHouseScannable, true) then return true end
    if not grants(BBB.ScanSweepAllowed, true) then return true end
    return false
end

-- Running without the desktop app.
local function standalone()
    return grants(BBB.IsStandalone, false)
end

-- True where a scan stays on this computer and never syncs.
local function keptLocally()
    return standalone() or grants(BBB.LocalSweepOnlyMarket, false)
end

-- The scanner stands down at a neutral auction house that it does not keep as a market of its own,
-- so the panel offers no scan there.
local function neutralKeyed()
    return grants(BBB.NeutralHouseKeyed, false)
end

local function neutralHouse()
    return grants(BBB.IsNeutralAuctionHouse, false) and not neutralKeyed()
end

local function neutralText()
    return label("SCANMSG_NEUTRAL_HOUSE", "Neutral auction houses are not scanned: use your faction's.")
end

-- Sync is refused only in combat, and `RequestSync` says so in chat, behind this window.
-- PLAYER_REGEN_DISABLED fires before `InCombatLockdown` answers true, so the event's own flag is
-- read first.
local function syncBlocked()
    if panel and panel._fighting then return true end
    return BBB.ActionKit.inCombat("open")
end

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
    -- A realm with the modern auction house has no scan here, and "never" would read as a scan that
    -- found nothing.
    if not grants(BBB.IsAuctionHouseScannable, true) then
        return formatterAnswer(BBB.NotScannableText, "string")
    end
    local ok, at = pcall(BBB.GetLastScanAt, BBB)
    local age = ok and formatterAnswer(BBB.ScanAgeText, "string", at)
    return BBB.FormatLabel("AH_TAB_LAST_SCAN", "Last saved scan: %s",
        age or label("STATUS_AGE_UNKNOWN", "unknown"))
end

-- The panel's verdict is coloured by the rung Core's ladder names. The scan lane is asked
-- separately: the general ladder clears as soon as any permission is granted, so a character
-- permission alone would show green over a lane that scans nothing. `verdictBadgeState` keeps the
-- result for the badge.
local verdictBadgeState = "muted"

-- The verdict already gives the scan lane's refusal, so the band below must not repeat it.
local verdictNamesScanLane = false

-- The literal colour is the fallback without a palette.
local function verdictInk(state, literal, text)
    if type(BBB.PaletteText) == "function" then
        local ok, painted = pcall(BBB.PaletteText, "state", state, literal, text)
        if ok and type(painted) == "string" then return painted end
    end
    return "|cff" .. literal .. text .. "|r"
end

-- Limits of the game version, region or realm, which the player cannot change.
local LIMIT_RUNGS = { unsupported = true, forever_hardcore = true }
-- Closed lanes the player can reopen from the desktop app.
local REOPENABLE_RUNGS = { sharing_off = true, policy_unwritten = true }

local function verdictLine()
    -- Reset first, so an early return cannot leave the badge showing an old state.
    verdictBadgeState = "muted"
    verdictNamesScanLane = false
    if not BBB.CollectionStatusText then return nil end
    -- An unreadable answer is not "nothing is closed", so it must not show the green verdict.
    local ok, closed, rung = pcall(BBB.CollectionStatusText, BBB)
    if not ok or (closed ~= nil and type(closed) ~= "string") then return nil end
    -- A standalone install with no scan lane at all gets `StandaloneStatusText` below, not a
    -- shut-lane sentence.
    local standaloneWithoutLane = standalone()
        and not grants(BBB.IsScanUploadSupported, false)
    local shutLane = (not closed) and not standaloneWithoutLane and scanLaneShut()
    verdictBadgeState = closed and "danger" or (shutLane and "warn" or "ok")
    if shutLane then
        closed = scanStatusText()
        -- Shut, but without words for it: show nothing rather than the green verdict.
        if not closed then
            verdictBadgeState = "muted"
            return nil
        end
        verdictNamesScanLane = true
    end
    if closed and LIMIT_RUNGS[rung] then
        verdictBadgeState = "muted"
        return closed
    end
    if closed and REOPENABLE_RUNGS[rung] then verdictBadgeState = "warn" end
    if closed and verdictBadgeState == "danger" then
        return verdictInk("danger", "e0605c", closed)
    end
    if closed then return verdictInk("warn", "ff8000", closed) end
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
    local own = standalone() and formatterAnswer(BBB.StandaloneStatusText, "string")
    if own then return verdictInk("ok", "20ff20", own) end
    if not standaloneWithoutLane then
        return verdictInk("ok", "20ff20",
            label("AH_TAB_STATE_SCANS_ON", "Auction scan sharing: on for this realm"))
    end
    return verdictInk("ok", "20ff20",
        label("AH_TAB_STATE_OK", "Collection is on for this realm"))
end

-- The desktop app does not run on a Mac, so a standalone Mac is told that instead of the address.
local function appSourceLine()
    if not nothingConsented() then return nil end
    if grants(BBB.IsStandalone, false) and grants(BBB.GameRunsOnMac, false) then
        return label("AH_TAB_APP_SOURCE_MAC", "The desktop app runs on Windows")
    end
    return label("AH_TAB_APP_SOURCE", "The desktop app is at bootybaybroker.com")
end

-- The data key, game version and addon version a bug report needs. Kept only once the client names
-- its realm and, on Classic, a faction: before that the answers are placeholders such as
-- "UnknownRealm" or "<Realm>-Neutral".
local identityMemo = nil

local function identityLine()
    if identityMemo then return identityMemo end
    local versionToken = clientAnswer(BBB.GameVersionToken, "string")
    local line = BBB.FormatLabel("AH_TAB_IDENTITY", "%s · %s · v%s",
        tostring(clientAnswer(BBB.GetDataKey, "string")),
        tostring(versionToken),
        tostring(BBB.version))
    if not clientAnswer(BBB.GetUploadRealmName, "string") then return line end
    if BBB.IS_CLASSIC then
        local faction = clientAnswer(BBB.GetFactionKey, "string")
        if faction ~= "Alliance" and faction ~= "Horde" then return line end
        -- Until the client reports its interface, the game version falls back to classic-era, and
        -- keeping it now would pin the wrong one.
        if BBB.INTERFACE == nil then return line end
    end
    -- A failed read must not be kept as "nil" for the session.
    if versionToken == nil then return line end
    identityMemo = line
    return line
end

-- Where no scan can run, no switch is shown.
local function autoscanIsAControl()
    return grants(BBB.HasSweepLane, false)
end

local function autoscanLine()
    if not autoscanIsAControl() then return nil end
    -- The box carries the state where it was built; this line is the fallback.
    if panel and panel.autoscan then return nil end
    local enabled = scannerEnabled()
    if enabled == nil then return nil end
    local line = formatterAnswer(BBB.AutoscanStateText, "string", enabled)
        or (enabled and label("AH_TAB_AUTOSCAN_ON", "automatic auction scanning: on")
        or label("AH_TAB_AUTOSCAN_OFF", "automatic auction scanning: off"))
    if enabled and not grants(BBB.ScanSweepAllowed, true) then
        line = line .. label("AH_TAB_AUTOSCAN_IDLE", " (nothing is scanned yet)")
    end
    return line
end

-- While scanning is not allowed, a ticked box would promise a scan that never comes, so the words
-- say so.
local function autoscanWords()
    local words = label("AH_TAB_AUTOSCAN_BOX", "Scan automatically when the auction house"
        .. " opens")
    if scannerEnabled() and not grants(BBB.ScanSweepAllowed, true) then
        words = words .. label("AH_TAB_AUTOSCAN_IDLE", " (nothing is scanned yet)")
    end
    return words
end

-- Runs the slash command itself, so the box and the command share one rule and one confirmation.
local function setAutoscan(on)
    if type(BBB.OnSlashCommand) ~= "function" then return false end
    return (pcall(BBB.OnSlashCommand, BBB, on and "autoscan on" or "autoscan off"))
end

local function tooltipPreference()
    local pref = BBB.ProfileTable and BBB:ProfileTable("tooltip")
    if not pref then return nil end
    return pref.enabled and true or false
end

-- A player who switched the tooltip line off needs to see why no prices show. The condition is the
-- one `/bbb tooltip` has (`priceLinesReachable` in Core.lua).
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
    return line .. label("AH_TAB_TOOLTIP_CMD", " (/bbb tooltip)")
end

-- `select` rather than a table: a nil first line would stop `ipairs` early and drop the rest.
local function block(...)
    local lines = {}
    for i = 1, select("#", ...) do
        local line = select(i, ...)
        if line then lines[#lines + 1] = line end
    end
    if #lines == 0 then return nil end
    return table.concat(lines, "\n")
end

local function statusLines()
    local blocks = {}
    local function add(entry) if entry then blocks[#blocks + 1] = entry end end

    add(block(verdictLine(), appSourceLine()))
    add(block(lastScanLine(), autoscanLine(), tooltipLine()))
    return table.concat(blocks, "\n\n")
end

local function signOffLine()
    local identity, app = identityLine(), appVersionLine()
    if identity and app then return identity .. BBB.JoinSeparator() .. app end
    return identity or app
end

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

-- Verdict rungs whose sentence already says why scanning is shut, so the band does not repeat it.
-- `policy_unwritten` counts only where the two sentences match.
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
    if neutralHouse() then return nil end
    if p and p.waiting == "starting" then
        return label("AH_TAB_IDLE_AUTO",
            "No scan yet this visit. The automatic scan starts on its own.")
    end
    if scannerEnabled() == false then
        return label("AH_TAB_IDLE_MANUAL",
            "The automatic scan is off. Press Scan now to read this auction house.")
    end
    return label("AH_TAB_IDLE_PRESS", "Press Scan now to read this auction house.")
end

-- Settled: the next action, offered only when the scan was stored. Idle: what a scan will do for
-- the player.
local function hintLine(state)
    if state == "settled" then
        -- Where scans never sync, the reload still writes them to disk.
        if keptLocally() then
            return label("AH_TAB_SAVE_HINT", "Press Save now to write it to disk.")
        end
        return label("AH_TAB_SYNC_HINT", "Press Sync now to write it to disk.")
    end
    if state ~= "idle" then return nil end
    if not BBB.IN_GAME_PRICE_DELIVERY_ENABLED then return nil end
    if scanLaneShut() or neutralHouse() then return nil end
    return label("AH_TAB_SCAN_REWARD",
        "When a scan finishes, your item tooltips and bags show this realm's prices right away.")
end

-- These lines belong to the panel, because the progress section is hidden while no sweep runs.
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

-- One line under the band's top, or under the idle sentence where a translation folds it.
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

local function fillBar(bar, fill)
    if type(bar.SetProgress) == "function" then
        pcall(bar.SetProgress, bar, fill, 1)
        return
    end
    bar:SetValue(fill)
end

local function offerPress(button, offered)
    if type(button.SetUIEnabled) == "function" then
        pcall(button.SetUIEnabled, button, offered and true or false)
    elseif offered then
        if button.Enable then button:Enable() end
    elseif button.Disable then
        button:Disable()
    end
end

-- While a scan runs, the caption says that the reload ends it.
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

-- `pausing` is a pause that waits for the page in hand; the press still shows as Pause scan.
local function pauseShown(p)
    return p.running == true and (p.pausable == true or p.pausing == true)
        and type(BBB.PauseScanForVisit) == "function"
end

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
        local text, outcome = outcomeText()
        -- A sweep whose data was refused has a verdict but nothing to save, so it gets no hint.
        local hint = "idle"
        if text then hint = outcomeCaptured(outcome) and "settled" or nil end
        refreshHint(hint)
        refreshIdle(p, text == nil)
        pcall(placeHint)
        if not text then
            -- Hide the section so an old verdict never passes for a new one. Hide the bar as well:
            -- hiding a parent leaves the child's own shown flag set.
            if bar then
                fillBar(bar, 0)
                if bar.Hide then bar:Hide() end
            end
            if section.Hide then section:Hide() end
            return
        end
        if section.text and section.text.SetText then setTextIfChanged(section.text, text) end
        if bar then
            fillBar(bar, 0)
            if bar.Hide then bar:Hide() end
        end
        if section.Show then section:Show() end
        return
    end
    refreshIdle(p, false)
    refreshHint(nil)
    pcall(placeHint)
    if section.text and section.text.SetText then
        setTextIfChanged(section.text, progressLine(p, percent))
    end
    if bar then
        -- Not the line's percentage, which is withheld exactly when the bar most needs to move.
        local fill = barFill(p, percent)
        if fill then
            fillBar(bar, fill)
            if bar.Show then bar:Show() end
        else
            -- An empty house: an empty bar would read as "0% done". It is cleared too, in case it
            -- cannot be hidden.
            fillBar(bar, 0)
            if bar.Hide then bar:Hide() end
        end
    end
    if section.Show then section:Show() end
end

-- Shows the state `verdictLine` recorded, never a second ladder. The words are the sentence beside
-- it.
local function refreshBadge()
    local badge = panel and panel.stateBadge
    if type(badge) ~= "table" or type(badge.SetState) ~= "function" then return end
    pcall(badge.SetState, badge, verdictBadgeState, nil, nil)
end

-- ── The hand-over to the dock's first sub-tab ───────────────────────────────
--
-- The dock's first tab is this view, so the status container is re-parented into the dock's frame.
-- Where the dock later mounts as a companion window it hides that slot, so the view is handed back
-- to the panel. `statusHosted` is false where the cells refused a new parent.
local statusDocked = false
local statusHosted = false

-- The dock's well has its own ground, so this one is down while docked.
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

-- The progress line refreshes every second, the body once in this many ticks. Counted in ticks, so
-- a client without server time still refreshes.
local BODY_REFRESH_TICKS = 5
local bodyCooldown = 0

-- The body may use the band's rows while the band shows nothing.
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

-- Never moved while a scan runs, so the band does not jump under the player.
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

local function refreshPanel(p, percent, force)
    if not panel then return end
    -- First: the dock mounts after this file's handler, so its sub-tab does not exist yet on the
    -- visit that builds the panel.
    pcall(ensureStatusDocked)
    p = p or scanProgress()
    if force or bodyCooldown <= 0 then
        -- Less the tick that does this refresh.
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
        -- Counted last, once both columns were built: the one sign that tells a frozen panel from
        -- an unchanged one. Nothing in the addon reads it.
        refreshBadge()
        panel.bodyRenders = (tonumber(panel.bodyRenders) or 0) + 1
    else
        bodyCooldown = bodyCooldown - 1
    end
    refreshProgress(p, percent)
    pcall(fitBodyToBand)
    pcall(placeBand, p)
    if panel.scanButton then
        -- `StartScan` explains a refusal in chat, behind this window, so the press is greyed
        -- wherever it would refuse.
        local pause = pauseShown(p)
        captionScan(panel.scanButton, pause)
        offerPress(panel.scanButton, (pause and p.pausable == true)
            or not (p.running or scanLaneShut() or neutralHouse()))
    end
    if panel.syncButton then
        -- Not greyed during a scan: the player's save outranks a partial sweep, and the caption
        -- says that it ends the scan.
        offerPress(panel.syncButton, not syncBlocked())
        captionSync(panel.syncButton, p.running == true)
    end
end

-- A child of the auction frame, so it must be hidden before the next visit shows that frame again.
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

-- Blizzard's `AuctionFrame_OnShow` clicks tab 1 on every open, so a panel left flagged shown is
-- hidden before the player sees it.
local function panelIsShown()
    return (panel and panel.IsShown and panel:IsShown()) and true or false
end

-- The frame check fails open, so the scanner's `ahOpen` is the end-of-visit signal. Compare with
-- false: nil means that it has not been told yet.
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

local refreshTick

-- Re-arms itself each second, only while `tickWanted`: page counts, waiting clocks and ages have no
-- event.
local function scheduleRefresh(p)
    if refreshScheduled then return end
    if not tickWanted(p) then return end
    -- Set only when the timer was really armed: a refused arm would otherwise stop every later
    -- refresh.
    local armed = BBB.ClientAfter(1, refreshTick)
    if armed then refreshScheduled = true end
end

refreshTick = function()
    refreshScheduled = false
    -- Guarded, the re-arm included: a raise in a timer callback is swallowed and would silently
    -- stop the chain.
    local ticked = scanProgress()
    local share = sharePercent(ticked)
    if panelIsShown() then pcall(refreshPanel, ticked, share) end
    pcall(refreshIndicator, ticked, share)
    pcall(scheduleRefresh, ticked)
end

-- Named for `/framestack` and the tests. The inner frames stay unnamed, so no other addon can
-- collide with them.
local PANEL_NAME = "BootyBayBrokerAuctionPanel"
local INDICATOR_NAME = "BootyBayBrokerScanIndicator"

-- ── The panel's layout, as named quantities ─────────────────────────────────
--
-- The well inside Blizzard's 832 x 447 AuctionFrame is 736 x 332. Across: 12 + 496 + 24 + 192 + 12
-- = 736.
local PANEL_WIDTH = 736
local PANEL_INSET = 12
local COLUMN_GUTTER = 24
local COLUMN_WIDTH = 496
-- One text line of the body face.
local LINE_BOX = 15
local BODY_SPACING = 4
-- The column headings. The gaps here are the smallest step, which leaves the body seven rows above
-- the band.
local HEAD_BOX = 17
local HEADING_GAP = 4
local BODY_TOP = PANEL_INSET + HEAD_BOX + HEADING_GAP
local AUTOSCAN_ROW = 22
local AUTOSCAN_GAP = 4
local BUTTON_MIN_WIDTH = 120
local BUTTON_PADDING = 24
local BUTTON_HEIGHT = 22
local BUTTON_GUTTER = 8
local FOOTER_RULE_Y = PANEL_INSET + BUTTON_HEIGHT + 10
local RULE_INSET = 4
-- The well under the dock's tab row (8 + 22) is the shortest it gets, so every cap below holds
-- docked or not.
local PANEL_HEIGHT = 332
local SLOT_HEIGHT = PANEL_HEIGHT - 30
-- The longest idle sentence takes three rows; the fourth is margin for wider faces such as
-- Cyrillic.
local IDLE_MAX_LINES = 4
-- The band follows the body and never starts lower than `BAND_FLOOR`, so four idle lines still end
-- above the footer rule.
local BAND_GAP = 6
local BAND_HEIGHT = 30
local BAND_FLOOR = SLOT_HEIGHT - FOOTER_RULE_Y - RULE_INSET - IDLE_MAX_LINES * LINE_BOX
-- The most rows the body may take above the lowest band, with the check box under it. Past that,
-- the last row is cut.
local BODY_MAX_LINES = math.floor((BAND_FLOOR - BAND_GAP - AUTOSCAN_GAP - AUTOSCAN_ROW
    - BODY_TOP + BODY_SPACING) / (LINE_BOX + BODY_SPACING))
-- The cap while the band shows nothing: down to the footer rule.
local BODY_OPEN_MAX_LINES = math.floor((SLOT_HEIGHT - FOOTER_RULE_Y - RULE_INSET
    - AUTOSCAN_GAP - AUTOSCAN_ROW - BODY_TOP + BODY_SPACING) / (LINE_BOX + BODY_SPACING))
-- As tall as the bar in the dock's Scan tab.
local BAR_HEIGHT = 6
-- The title is centred on x=416 and the indicator starts at x=510; 180 keeps 4 px between them.
local TITLE_WIDTH = 180
-- This column folds rather than truncates: the end of a joined sentence holds the fix.
local HOLDINGS_MAX_LINES = math.floor(
    (SLOT_HEIGHT - FOOTER_RULE_Y - RULE_INSET - BODY_TOP + BODY_SPACING)
    / (LINE_BOX + BODY_SPACING))
-- As wide as `UI.CHECK_BOX_SIZE`, so the verdict and the check box's words start on one x.
local BADGE_BOX = 20
local BODY_INDENT = BADGE_BOX + 4

-- Centres the badge on the verdict's first line.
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

-- Always created on `owner`, even if re-parented later: the tests' price checks walk the panel's
-- own regions.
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
    -- What `UI.Label` would do, for a client without the widget kit.
    if region.SetJustifyH then pcall(region.SetJustifyH, region, opts.justify or "LEFT") end
    if type(opts.width) == "number" and region.SetWidth then
        pcall(region.SetWidth, region, opts.width)
    end
    if region.SetWordWrap then
        pcall(region.SetWordWrap, region, opts.wrap and true or false)
    end
    if opts.wrap and type(opts.maxLines) == "number" and region.SetMaxLines then
        pcall(region.SetMaxLines, region, opts.maxLines)
    end
    if type(opts.point) == "table" and region.SetPoint then
        pcall(region.SetPoint, region, opts.point[1], opts.point[2], opts.point[3],
            opts.point[4], opts.point[5])
    end
    return region
end

-- False where the client refuses `SetParent`. The view is then never docked: a view its tab cannot
-- hide would paint through the next one.
local function carry(region, host)
    if type(region) ~= "table" or type(host) ~= "table" or region == host then
        return false
    end
    if type(region.SetParent) ~= "function" then return false end
    return (pcall(region.SetParent, region, host))
end

-- The palette's colour for `token`, else the one given.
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
    -- A greyed press gives its reason in the refusal red. On a live press the line is only a
    -- warning.
    local why = reasonFn and reasonFn()
    if type(why) ~= "string" or why == "" then why = nil end
    local read, enabled = pcall(function() return owner:IsEnabled() end)
    local refused = read and enabled == false
    local line = BBB.UI and BBB.UI.TooltipLine
    if type(line) == "function" then
        line(tip, "title", caption)
        line(tip, "line", body)
        if why then line(tip, refused and "refusal" or "reason", why) end
    else
        -- The trailing `true` wraps the line.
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
        -- GameTooltip is shared: hide it only while it is ours.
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

-- The template does not bound its caption, so a longer translation would overflow the art. A modern
-- client answers `GetStringWidth` with the cut width of a bounded region, so the unbounded read
-- comes first.
local CAPTION_WIDTH_READS = { "GetUnboundedStringWidth", "GetStringWidth" }

local function captionInk(fs)
    local measure = BBB.UI and BBB.UI.TextWidth
    if type(measure) == "function" then
        local ok, ink = pcall(measure, fs, 0)
        -- `ink == ink` is false for NaN.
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
    if type(button.GetFontString) == "function" then
        local ok, fs = pcall(button.GetFontString, button)
        if ok and type(fs) == "table" then
            local ink = captionInk(fs)
            if ink then width = math.max(width, math.floor(ink) + BUTTON_PADDING) end
        end
    end
    if button.SetSize then button:SetSize(width, BUTTON_HEIGHT) end
end

-- Named so that macros and `/framestack` can reach it. If the kit's build raised after publishing
-- the name, that frame is hidden before the template takes the name.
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
    -- A frame we cannot find by its name could never be hidden, so stand down.
    if _G[PANEL_NAME] ~= frame then
        if frame and frame.Hide then pcall(frame.Hide, frame) end
        return
    end
    -- Blizzard's own content well, flush with its 758-wide panes.
    if frame.SetPoint then
        frame:SetPoint("TOPLEFT", af, "TOPLEFT", 22, -75)
        frame:SetPoint("BOTTOMRIGHT", af, "BOTTOMRIGHT", -74, 40)
    end
    if frame.Hide then frame:Hide() end

    -- ── The status view's own surface ───────────────────────────────────────
    --
    -- Created before the dock's region: with one parent and one level, creation order makes the
    -- dock draw over it.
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
    local host = status or frame
    frame.status = status
    statusHosted = status ~= nil
    statusDocked = false
    local indent = (status and shell and type(shell.Badge) == "function")
        and BODY_INDENT or 0
    local bandWidth = COLUMN_WIDTH - indent

    if frame.CreateFontString then
        -- In Blizzard's title band, where its own panes put theirs. One bounded line, so a long
        -- translation cannot reach the scan indicator.
        local title = cell(frame, {
            font = "head", color = "accent", layer = "ARTWORK",
            justify = "CENTER", width = TITLE_WIDTH, wrap = false,
            point = { "TOP", af, "TOP", 0, -18 },
        }, "GameFontNormal")
        if title and title.SetText then title:SetText(label("AH_TAB_TITLE", "BootyBayBroker")) end
        -- A transparent frame around the title, so that it sits inside its parent for the layout
        -- checks.
        local band = CreateFrame("Frame", nil, frame)
        if band and band.SetPoint then
            band:SetPoint("TOP", af, "TOP", 0, -18)
            if band.SetSize then band:SetSize(TITLE_WIDTH, BUTTON_HEIGHT) end
            carry(title, band)
        end
        frame.titleBand = band
        frame.title = title

        -- Two columns: what the addon does at this auction house, and what it holds for the
        -- account.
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

        local body = cell(frame, {
            font = "body", color = "text.hi", layer = "ARTWORK",
            justify = "LEFT", width = COLUMN_WIDTH - indent, wrap = true,
            maxLines = BODY_MAX_LINES,
            point = { "TOPLEFT", host, "TOPLEFT", PANEL_INSET + indent, -BODY_TOP },
        }, "GameFontHighlightSmall")
        if body then
            if body.SetJustifyV then body:SetJustifyV("TOP") end
            if body.SetSpacing then body:SetSpacing(BODY_SPACING) end
            if not carry(body, status) then statusHosted = false end
        end
        frame.body = body
        -- Passed on the frame because `fitBodyToBand` and `placeBand` are defined above these
        -- constants.
        frame._bodyCap, frame._bodyOpenCap = BODY_MAX_LINES, BODY_OPEN_MAX_LINES
        frame._column = {
            inset = PANEL_INSET, bandInset = PANEL_INSET + indent, bodyTop = BODY_TOP,
            lineBox = LINE_BOX, idleLines = IDLE_MAX_LINES,
            autoscanGap = AUTOSCAN_GAP, autoscanRow = AUTOSCAN_ROW,
            bandGap = BAND_GAP, bandFloor = BAND_FLOOR,
        }

        local holdings = cell(frame, {
            font = "body", color = "text.hi", layer = "ARTWORK",
            justify = "LEFT", wrap = true, maxLines = HOLDINGS_MAX_LINES,
            width = holdingsWidth,
            point = { "TOPLEFT", host, "TOPLEFT", holdingsX, -BODY_TOP },
        }, "GameFontHighlightSmall")
        if holdings then
            if holdings.SetJustifyV then holdings:SetJustifyV("TOP") end
            if holdings.SetSpacing then holdings:SetSpacing(BODY_SPACING) end
            if not carry(holdings, status) then statusHosted = false end
        end
        frame.holdings = holdings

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
    --
    -- Stands at its lowest place until the first body render measures where it belongs.
    local progress = CreateFrame("Frame", nil, host)
    if progress then
        if progress.SetPoint then
            progress:SetPoint("TOPLEFT", host, "TOPLEFT", PANEL_INSET + indent, -BAND_FLOOR)
        end
        if progress.SetSize then progress:SetSize(bandWidth, BAND_HEIGHT) end
        if progress.Hide then progress:Hide() end

        if progress.CreateFontString then
            local text = cell(progress, {
                font = "body", color = "text.hi", layer = "ARTWORK",
                justify = "LEFT",
                point = { "TOPLEFT", progress, "TOPLEFT", 0, 0 },
                -- Bounded and truncated: a FontString with one anchor grows with its text, and
                -- frames do not clip children. The bar or the hint always stands right below.
                width = bandWidth, wrap = false,
            }, "GameFontHighlightSmall")
            progress.text = text
        end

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
        -- `CreateFrame` raises on an unknown frame type. A bar we cannot drive is worse than none.
        local okBar = bar ~= nil
        if not bar then okBar, bar = pcall(_G.CreateFrame, "StatusBar", nil, progress) end
        if not (okBar and type(bar) == "table"
            and (type(bar.SetProgress) == "function"
                or (type(bar.SetMinMaxValues) == "function"
                    and type(bar.SetValue) == "function"))) then
            bar = nil
        end
        if bar and type(bar.SetProgress) ~= "function" then
            if bar.SetPoint then
                bar:SetPoint("TOPLEFT", progress, "TOPLEFT", 0, -(LINE_BOX + 4))
            end
            if bar.SetSize then bar:SetSize(bandWidth, BAR_HEIGHT) end
            if bar.SetStatusBarTexture then
                bar:SetStatusBarTexture("Interface\\TargetingFrame\\UI-StatusBar")
            end
            if bar.SetStatusBarColor then bar:SetStatusBarColor(1, 0.82, 0) end
            -- A fraction, so a total that moves mid-sweep needs no re-scale.
            bar:SetMinMaxValues(0, 1)
            bar:SetValue(0)
            if bar.Hide then bar:Hide() end
            if bar.CreateTexture then
                -- On the bar, so that hiding the bar takes its track along.
                local track = bar:CreateTexture(nil, "BACKGROUND")
                if track and track.SetAllPoints and track.SetColorTexture then
                    track:SetAllPoints(bar)
                    track:SetColorTexture(0, 0, 0, 0.45)
                end
                bar.track = track
            end
        end
        progress.bar = bar
    end
    frame.progress = progress

    -- These two are the panel's own lines, so they stay when the progress section hides. They wrap,
    -- because cutting the shut-lane sentence would drop the fix; that long sentence shows only
    -- while the hint is down.
    if frame.CreateFontString and progress then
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

    local scan = bandPress(host, shell, PANEL_NAME .. "Scan", "primary",
        "AH_TAB_SCAN", "Scan now")
    if scan then
        local caption = label("AH_TAB_SCAN", "Scan now")
        -- Created before Sync now, which anchors to it.
        if scan.SetPoint then
            scan:SetPoint("BOTTOMLEFT", host, "BOTTOMLEFT", PANEL_INSET, PANEL_INSET)
        end
        if scan.SetScript then
            scan:SetScript("OnClick", function()
                -- The kit plays its click sound only for a handler it bound itself.
                if type(scan.Sound) == "function" then pcall(scan.Sound, scan) end
                -- Read again at the click: the panel follows the scan only once a second.
                local live = scanProgress()
                if pauseShown(live) then
                    if live.pausable then pcall(BBB.PauseScanForVisit, BBB) end
                elseif BBB.StartScan then
                    -- Not gated on a readable scanner preference, unlike `/bbb scan`: this press is
                    -- the way out where that preference cannot be read.
                    pcall(BBB.StartScan, BBB, true)
                end
                local p = scanProgress()
                local share = sharePercent(p)
                pcall(refreshPanel, p, share, true)
                -- A manual start has no event of this file's behind it, so arm the refresh here.
                pcall(refreshIndicator, p, share)
                scheduleRefresh(p)
            end)
        end
        -- A disabled button gets no OnEnter unless asked, and a greyed button is the one whose
        -- reason the player wants.
        if scan.SetMotionScriptsWhileDisabled then
            pcall(scan.SetMotionScriptsWhileDisabled, scan, true)
        end
        -- Promise nothing about pages or kept data: the scanner may download the whole listing at
        -- once, and loses it if the window closes. "From the top down", because a scan can stop at
        -- its row limit.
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
                -- The states that grey the button, in the order `refreshPanel` checks them.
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

    -- Where scans never sync, the reload still saves them. Chosen once for the session.
    local saving = keptLocally()
    local sync = bandPress(host, shell, PANEL_NAME .. "Sync", "secondary",
        saving and "AH_TAB_SAVE" or "AH_TAB_SYNC", saving and "Save now" or "Sync now")
    if sync then
        sync._bbbSaving = saving
        local caption = saving and label("AH_TAB_SAVE", "Save now")
            or label("AH_TAB_SYNC", "Sync now")
        -- Anchored to Scan now, so either caption can grow.
        if sync.SetPoint then
            sync:SetPoint("BOTTOMLEFT", scan or host, scan and "BOTTOMRIGHT" or "BOTTOMLEFT",
                scan and BUTTON_GUTTER or (PANEL_INSET + BUTTON_MIN_WIDTH + BUTTON_GUTTER),
                scan and 0 or PANEL_INSET)
        end
        if sync.SetScript then
            sync:SetScript("OnClick", function()
        -- Check the fight again: `RequestSync` would refuse in chat, behind this window.
                if syncBlocked() then
                    local p = scanProgress()
                    pcall(refreshPanel, p, sharePercent(p), true)
                    return
                end
                if type(sync.Sound) == "function" then pcall(sync.Sound, sync) end
                -- Before the reload, which never returns.
                if BBB.ConsumeLiveSlot then pcall(BBB.ConsumeLiveSlot, BBB, "sync") end
                if BBB.RequestSync then pcall(BBB.RequestSync, BBB) end
            end)
        end
        if sync.SetMotionScriptsWhileDisabled then
            pcall(sync.SetMotionScriptsWhileDisabled, sync, true)
        end
        attachTooltip(sync, caption, "AH_TAB_SYNC_TIP",
            "Saves your collected data by reloading your interface.", function()
                -- Combat first, as in `RequestSync`.
                if syncBlocked() then
                    return label("AH_TAB_SYNC_TIP_COMBAT", "Not while you're in combat.")
                end
                -- `RequestSync` does not refuse during a scan, and rows not saved yet are lost to
                -- the reload.
                if scanProgress().running then
                    return label("AH_TAB_SYNC_TIP_RUNNING",
                        "A scan is running. Reloading now ends it.")
                end
                return nil
            end)
    end
    frame.syncButton = sync

    -- ── The footer rule and the state badge ─────────────────────────────────
    --
    -- The rule is pinned at both ends of a host frame, so the host decides where it sits.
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
        -- A horizontal divider lands on its host's vertical middle.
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

    -- Set by the body's refresh and not here, so it never shows an old state.
    if status and shell and type(shell.Badge) == "function" then
        local built, badge = pcall(shell.Badge, status, {
            width = BADGE_BOX, height = LINE_BOX + 2,
            point = { "TOPLEFT", status, "TOPLEFT", PANEL_INSET, -badgeTop(shell) },
        })
        if built and type(badge) == "table" then frame.stateBadge = badge end
    end

    -- Built on the status view, so the sub-tab hides it too.
    if status and shell and type(shell.CheckBox) == "function" then
        local built, box = pcall(shell.CheckBox, status, {
            row = true, width = COLUMN_WIDTH, font = "body", text = autoscanWords,
            checked = scannerEnabled() == true,
            point = { "TOPLEFT", status, "TOPLEFT", PANEL_INSET, -BODY_TOP },
            onToggle = function(on)
                setAutoscan(on)
                pcall(refreshPanel, nil, nil, true)
            end,
        })
        if built and type(box) == "table" then
            frame.autoscan = box
            pcall(box.Hide, box)
        end
    end

    -- The region UI/AHDock.lua mounts its tabs and surfaces into. It draws nothing itself.
    local region = CreateFrame("Frame", nil, frame)
    if region then
        if region.SetPoint then
            region:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, 0)
            region:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, 0)
        end
        -- Takes clicks, so a press between controls does not fall through to the auction frame.
        -- Only with the status view: without it this region would cover the panel's own buttons.
        if status and region.EnableMouse then pcall(region.EnableMouse, region, true) end
    end
    frame.dock = region

    panel = frame
end

-- nil before the first auction-house visit and wherever the panel did not build.
function BBB:AuctionPanelDock()
    if type(panel) ~= "table" then return nil end
    return panel.dock
end

-- ── The always-visible scan indicator ───────────────────────────────────────
--
-- It stands in the free band of Blizzard's 832 x 447 window between the pane title (centred on
-- x=379) and the search button (from x=703), with its right edge on x=690. Anchored to the close
-- button where there is one, so a frame of another size still works.
local function buildIndicator(af)
    if indicator or indicatorAttempted then return end
    if type(_G.CreateFrame) ~= "function" then return end
    local ok, frame = pcall(_G.CreateFrame, "Frame", INDICATOR_NAME, af)
    if not ok or type(frame) ~= "table" then return end
    -- Set before anything that could raise: a failed build must not leak another frame on every
    -- visit.
    indicatorAttempted = true
    -- Frames are born shown, and this one already sits in Blizzard's window, so hide it before
    -- standing down.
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
    -- Above whichever pane is up: the draw order of siblings at one level is not reliable.
    if frame.SetFrameLevel and af.GetFrameLevel then
        local base = tonumber(af:GetFrameLevel())
        if base then pcall(frame.SetFrameLevel, frame, base + 10) end
    end
    if frame.CreateFontString then
        local text = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        if text then
            -- Both sides, or a long translated line would grow past the box: frames do not clip
            -- children.
            if text.SetPoint then
                text:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, 0)
                text:SetPoint("TOPRIGHT", frame, "TOPRIGHT", 0, 0)
            end
            if text.SetJustifyH then text:SetJustifyH("RIGHT") end
            if text.SetWordWrap then pcall(text.SetWordWrap, text, false) end
        end
        frame.text = text
    end
    if frame.Hide then frame:Hide() end
    indicator = frame
end

-- A post-hook rather than a `SetScript`, so Blizzard keeps its tab state, click sound and panes.
local function onTabClicked(clicked)
    if not (panel and tabIndex) then return end
    if type(clicked) ~= "table" or type(clicked.GetID) ~= "function" then return end
    if clicked:GetID() ~= tabIndex then
        panel:Hide()
        return
    end
    -- Before the Show, so the view is already under the sub-tab that carries it.
    pcall(ensureStatusDocked)
    panel:Show()
    -- Blizzard's click handler skips this for an index of 4, so the client would keep requesting
    -- the owner list behind our panel.
    if type(_G.SetAuctionsTabShowing) == "function" then
        pcall(_G.SetAuctionsTabShowing, false)
    end
    local p = scanProgress()
    -- Guarded: a raise here would skip `scheduleRefresh` and freeze the panel for the visit.
    local share = sharePercent(p)
    pcall(refreshPanel, p, share, true)
    pcall(refreshIndicator, p, share)
    scheduleRefresh(p)
end

-- A raise must not reach Blizzard's click handler. It is reported once per session, on the budget
-- the shared event listeners use (`BBB._eventListenerFaults`).
local TAB_CLICK_HOOK = "AuctionFrameTab_OnClick"
local TAB_CLICK_HANDLER = "onTabClicked"
-- Used where Collectors.lua published no budget.
local tabClickFaults = {}

local function reportTabClickFault(err)
    local faults = type(BBB._eventListenerFaults) == "table" and BBB._eventListenerFaults
        or tabClickFaults
    local key = TAB_CLICK_HOOK .. "/" .. TAB_CLICK_HANDLER
    if type(BBB.NoteFault) == "function" then BBB.NoteFault("event", err, key) end
    if faults[key] then return end
    faults[key] = true
    if type(BBB.Print) ~= "function" or type(BBB.FormatLabel) ~= "function" then return end
    -- Guarded too: a report that raises would undo the containment.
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

-- Blizzard's legacy tabs overlap by 15 px. The gap is read off the two tabs before ours, and a
-- reading wider than a tab is refused.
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

-- `deferred` marks the one retry, so a missing AuctionFrame cannot start an endless chain.
local function ensureTab(deferred)
    if tabButton then return end
    -- Never attach to the modern AuctionHouseFrame: it is sensitive to taint.
    if not grants(BBB.IsAuctionHouseScannable, false) then return end

    -- Blizzard_AuctionUI loads on demand, on this same AUCTION_HOUSE_SHOW. Check for it before the
    -- capabilities, or a window that is not loaded yet looks like a client that cannot carry a tab.
    -- Retry once on a zero-delay timer rather than assume which handler ran first.
    local af = auctionFrame()
    if not af or type(_G.AuctionFrameTab_OnClick) ~= "function" then
        if deferred or retryScheduled then return end
        -- Only an armed retry counts as used.
        local armed = BBB.ClientAfter(0, function()
            retryScheduled = false
            pcall(ensureTab, true)
            -- A sweep may have started before this retry ran.
            local p = scanProgress()
            pcall(refreshIndicator, p, sharePercent(p))
            pcall(scheduleRefresh)
        end)
        if armed then retryScheduled = true end
        return
    end

    -- The indicator first: it needs no tab machinery, so whatever blocks the tab must not cost it.
    -- Guarded, so that a raise in it does not cost the tab.
    if not pcall(buildIndicator, af) then
        local orphan = _G[INDICATOR_NAME]
        if type(orphan) == "table" and orphan.Hide then pcall(orphan.Hide, orphan) end
    end

    -- A fourth tab without the post-hook would swallow the click.
    if not tabMachineryAvailable() then return end

    -- From the frame's own count, so ours lands after a tab another addon already added.
    local index = (tonumber(af.numTabs) or 3) + 1
    local name = "AuctionFrameTab" .. index
    -- Another addon owns that name: take no tab this session rather than break both.
    if _G[name] ~= nil then return end

    local ok, button = pcall(_G.CreateFrame, "Button", name, af, "AuctionTabTemplate")
    if not ok or type(button) ~= "table" then return end
    -- PanelTemplates finds tabs by global name, so a button not published under it would make
    -- Blizzard's next tab click index nil.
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
    -- Fits the button to its caption, which keeps a fourth tab inside the frame's art.
    if type(_G.PanelTemplates_TabResize) == "function" then
        pcall(_G.PanelTemplates_TabResize, button, 0)
    end
    attachTooltip(button, caption, "AH_TAB_TAB_TIP",
        "This addon's collection status and auction scan controls")

    -- The panel before the tab count: a counted tab without a panel blanks the auction house when
    -- it is clicked.
    if not pcall(buildPanel, af) or not panel then
        -- The button's global stays set, so later visits stop at the name check and only one frame
        -- leaks.
        if button.Hide then pcall(button.Hide, button) end
        local orphan = _G[PANEL_NAME]
        if type(orphan) == "table" and orphan.Hide then pcall(orphan.Hide, orphan) end
        return
    end

    if not clickHookInstalled then
        -- The hook before the count: a clickable fourth tab without it would blank the auction
        -- house.
        local hooked = pcall(_G.hooksecurefunc, "AuctionFrameTab_OnClick", runTabClick)
        if not hooked then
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
    -- Neither call above repaints, so the button would keep the template's default art until the
    -- next tab click.
    if type(_G.PanelTemplates_UpdateTabs) == "function" then
        pcall(_G.PanelTemplates_UpdateTabs, af)
    end

    -- Last, because `tabButton` marks a working tab.
    tabButton, tabIndex = button, index
end

function BBB:OnAuctionTabShow()
    ensureTab(false)
    -- The scanner handles this event first, so its sweep may already be running.
    local p = scanProgress()
    pcall(refreshIndicator, p, sharePercent(p))
    scheduleRefresh(p)
end

-- Called by the scanner, so a scan started by a retry or by `/bbb scan` also lights the indicator.
function BBB:OnScanStateChanged()
    local p = scanProgress()
    local share = sharePercent(p)
    pcall(refreshIndicator, p, share)
    if panelIsShown() then pcall(refreshPanel, p, share, true) end
    scheduleRefresh(p)
end

-- The fight's start and end. A hidden panel is repainted when it is next shown.
function BBB:OnAuctionTabCombat(event)
    if not panel then return end
    panel._fighting = event == "PLAYER_REGEN_DISABLED"
    if not panelIsShown() then return end
    local p = scanProgress()
    pcall(refreshPanel, p, sharePercent(p))
end

function BBB:InitAuctionTab()
    -- Through the shared listeners, because AceEvent keeps one callback per event. Priority 20 runs
    -- after the scanner (10), so building frames never delays its first query of the visit.
    self:AddEventListener("AUCTION_HOUSE_SHOW", "OnAuctionTabShow", 20)
    -- Guarded one by one: a client without one event keeps the other.
    pcall(self.AddEventListener, self, "PLAYER_REGEN_DISABLED", "OnAuctionTabCombat")
    pcall(self.AddEventListener, self, "PLAYER_REGEN_ENABLED", "OnAuctionTabCombat")
end
